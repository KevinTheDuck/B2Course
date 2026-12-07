const std = @import("std");
const deps_runtime = @import("../deps/runtime.zig");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");
const process_runner = @import("../../core/process_runner.zig");
const sqlite = @import("../../core/sqlite.zig");
const course_svc = @import("../courses/service.zig");
const plugin_reg = @import("../plugins/registry.zig");
const plugin_rpc = @import("../plugins/rpc_client.zig");
const ws_svc = @import("../workspaces/service.zig");

pub const RunRequest = struct {
    mode: []const u8, // "run" | "test"
    profile: ?[]const u8 = null,
    args: []const []const u8 = &.{},
    stdin: []const u8 = "",
};

/// Executes an exercise directory (workspace, starter, or solution) against its runner plugin.
/// Returns raw JSON matching RunnerExecutionResult schema (owned by caller).
pub fn executeDirectory(
    gpa: Allocator,
    io: std.Io,
    courses_dir: []const u8,
    plugins_dir: []const u8,
    data_dir: []const u8,
    parts: ws_svc.WorkspaceParts,
    target_dir: []const u8,
    req: RunRequest,
) ![]u8 {
    const is_sandbox = ws_svc.isSandboxId(parts.exercise_id);

    var manifest_opt: ?@import("../courses/model.zig").ExerciseManifest = null;
    defer if (manifest_opt) |*m| m.deinit(gpa);

    var tests_dir_alloc: ?[]u8 = null;
    defer if (tests_dir_alloc) |td| gpa.free(td);

    if (!is_sandbox) {
        const ex_dir = try ws_svc.getExerciseDir(gpa, courses_dir, parts);
        defer gpa.free(ex_dir);
        manifest_opt = try course_svc.loadExerciseManifest(gpa, io, ex_dir);
        tests_dir_alloc = try std.fs.path.join(gpa, &.{ ex_dir, "tests" });
    }

    // Exercises may name their runner explicitly; otherwise (and for the playground) use the course runner.
    var course_runner: ?[]u8 = null;
    defer if (course_runner) |r| gpa.free(r);
    const explicit_runner: []const u8 = if (manifest_opt) |m| m.runner else "";
    const runner_id: []const u8 = if (explicit_runner.len > 0) explicit_runner else blk: {
        course_runner = try course_svc.resolveCourseRunnerAlloc(gpa, io, courses_dir, plugins_dir, parts.course_id);
        break :blk course_runner orelse return formatRunnerError(gpa, req.profile orelse "default", "This course has no runner plugin configured.");
    };
    const tests_dir = if (tests_dir_alloc) |td| td else "/nonexistent_b2c_sandbox_tests";
    const effective_mode = if (is_sandbox) "run" else req.mode;

    var reg = try plugin_reg.PluginRegistry.load(gpa, io, plugins_dir);
    defer reg.deinit(gpa);

    const plug = reg.findById(runner_id) orelse return error.RunnerPluginNotFound;
    const plugin_default_profile: []const u8 = if (plug.runner) |r| r.default_profile else "default";
    const default_profile = if (manifest_opt) |m| m.default_profile else plugin_default_profile;
    const chosen_profile = req.profile orelse default_profile;

    var sandbox_manifest_aw: std.Io.Writer.Allocating = .init(gpa);
    defer sandbox_manifest_aw.deinit();
    if (manifest_opt == null) {
        const smw = &sandbox_manifest_aw.writer;
        try smw.writeAll("{\"id\":\"sandbox\",\"title\":\"Playground\",\"difficulty\":\"easy\",\"runner\":");
        try json_util.writeJsonString(smw, runner_id);
        try smw.writeAll(",\"default_profile\":");
        try json_util.writeJsonString(smw, plugin_default_profile);
        try smw.writeAll(",\"profiles\":[");
        if (plug.runner) |r| for (r.profiles, 0..) |pf, i| {
            if (i > 0) try smw.writeByte(',');
            try json_util.writeJsonString(smw, pf);
        };
        try smw.writeAll("]}");
    }
    const raw_manifest_json = if (manifest_opt) |m| m.raw_json else sandbox_manifest_aw.writer.buffered();

    if (plug.backend != null) {
        var params_aw: std.Io.Writer.Allocating = .init(gpa);
        defer params_aw.deinit();
        const w = &params_aw.writer;
        try w.writeAll("{\"workspace_dir\":");
        try json_util.writeJsonString(w, target_dir);
        try w.writeAll(",\"tests_dir\":");
        try json_util.writeJsonString(w, tests_dir);
        try w.writeAll(",\"cache_dir\":");
        const cache_dir = try std.fs.path.join(gpa, &.{ data_dir, "runner-cache" });
        defer gpa.free(cache_dir);
        try std.Io.Dir.cwd().createDirPath(io, cache_dir);
        try json_util.writeJsonString(w, cache_dir);
        try w.writeAll(",\"env_dir\":");
        const env_dir = try std.fs.path.join(gpa, &.{ data_dir, "envs", parts.course_id });
        defer gpa.free(env_dir);
        try std.Io.Dir.cwd().createDirPath(io, env_dir);
        try json_util.writeJsonString(w, env_dir);
        try w.writeAll(",\"exercise_manifest\":");
        try w.writeAll(raw_manifest_json);
        try w.writeAll(",\"profile\":");
        try json_util.writeJsonString(w, chosen_profile);
        try w.writeAll(",\"mode\":");
        try json_util.writeJsonString(w, effective_mode);
        try w.writeAll(",\"stdin\":");
        try json_util.writeJsonString(w, req.stdin);
        try w.writeAll(",\"args\":[");
        for (req.args, 0..) |arg, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, arg);
        }
        try w.writeAll("]}");

        const method = if (std.mem.eql(u8, effective_mode, "test")) "runner/test" else "runner/run";
        const resp_raw = try plugin_rpc.callRaw(gpa, io, plug, method, params_aw.writer.buffered());
        defer gpa.free(resp_raw);

        var parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp_raw, .{});
        defer parsed.deinit();

        if (parsed.value.object.get("result")) |res| {
            var out_aw: std.Io.Writer.Allocating = .init(gpa);
            errdefer out_aw.deinit();
            var jw: std.json.Stringify = .{ .writer = &out_aw.writer };
            try jw.write(res);
            return out_aw.toOwnedSlice();
        } else if (parsed.value.object.get("error")) |err_val| {
            const msg = json_util.getObjString(err_val, "message") orelse "Runner plugin error";
            return formatRunnerError(gpa, chosen_profile, msg);
        }
        return formatRunnerError(gpa, chosen_profile, "Runner plugin returned empty response");
    }

    // Declarative runner fallback
    if (plug.runner) |rspec| {
        if (rspec.declarative) |decl| {
            const cmd = if (std.mem.eql(u8, req.mode, "test") and decl.test_cmd.len > 0)
                decl.test_cmd
            else
                decl.run_cmd;
            if (cmd.len == 0) return formatRunnerError(gpa, chosen_profile, "Declarative runner has no command");

            var prep = try deps_runtime.prepare(gpa, io, cmd);
            defer prep.deinit(gpa);
            var out = try process_runner.runWithStdinEnv(
                gpa,
                io,
                prep.argv,
                target_dir,
                prep.env,
                req.stdin,
                decl.timeout_ms,
                1024 * 1024,
            );
            defer out.deinit(gpa);

            const status = if (out.timed_out) "timeout" else if (out.exit_code == 0) "passed" else "failed";
            var aw: std.Io.Writer.Allocating = .init(gpa);
            errdefer aw.deinit();
            const w = &aw.writer;
            try w.writeAll("{\"status\":");
            try json_util.writeJsonString(w, status);
            try w.print(",\"passed\":{s},\"profile\":", .{if (out.exit_code == 0 and !out.timed_out) "true" else "false"});
            try json_util.writeJsonString(w, chosen_profile);
            try w.print(",\"compile_exit_code\":0,\"run_exit_code\":{d},\"duration_ms\":0,\"stdout\":", .{out.exit_code});
            try json_util.writeJsonString(w, out.stdout);
            try w.writeAll(",\"stderr\":");
            try json_util.writeJsonString(w, out.stderr);
            try w.writeAll(",\"compile_diagnostics\":[],\"test_cases\":[]}");
            return aw.toOwnedSlice();
        }
    }

    return formatRunnerError(gpa, chosen_profile, "Runner plugin has neither backend nor declarative runner");
}

fn formatRunnerError(gpa: Allocator, profile: []const u8, msg: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"status\":\"runner_error\",\"passed\":false,\"profile\":");
    try json_util.writeJsonString(w, profile);
    try w.writeAll(",\"compile_exit_code\":-1,\"run_exit_code\":-1,\"duration_ms\":0,\"stdout\":\"\",\"stderr\":");
    try json_util.writeJsonString(w, msg);
    try w.writeAll(",\"compile_diagnostics\":[],\"test_cases\":[]}");
    return aw.toOwnedSlice();
}

pub fn recordRunInDb(
    gpa: Allocator,
    db: *sqlite.Db,
    parts: ws_svc.WorkspaceParts,
    result_json: []const u8,
) !void {
    var parsed = std.json.parseFromSlice(std.json.Value, gpa, result_json, .{}) catch return;
    defer parsed.deinit();
    const root = parsed.value;
    if (root != .object) return;

    const passed = json_util.getObjBool(root, "passed") orelse false;
    const status = json_util.getObjString(root, "status") orelse "runner_error";
    const profile = json_util.getObjString(root, "profile") orelse "default";
    const duration = json_util.getObjInt(root, "duration_ms") orelse 0;

    var stmt = try db.prepare(
        "INSERT INTO exercise_runs (course_id, chapter_id, exercise_id, profile, passed, status, duration_ms) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);",
    );
    defer stmt.deinit();
    try stmt.bindText(1, parts.course_id);
    try stmt.bindText(2, parts.chapter_id);
    try stmt.bindText(3, parts.exercise_id);
    try stmt.bindText(4, profile);
    try stmt.bindInt(5, if (passed) 1 else 0);
    try stmt.bindText(6, status);
    try stmt.bindInt(7, duration);
    _ = try stmt.step();
}
