//! Verification from the command line, the same generic loops on every OS. No tool- or
//! plugin-specific code: what to run comes from the plugin or the course.
//!
//!   plugin-test (<plugin-id>… | --all) [--markdown]
//!       For each plugin: install the tools it requires (and Python for a Python backend), then
//!       run its declared self-test with only the private tools, in the plugin's folder:
//!         "self_test": { "command": ["python3", "tests/test_my_plugin.py"] }
//!       The program is resolved like a plugin backend's: python → the private Python, any other
//!       bare name → a private tool. B2COURSE_TOOL_PATH lists the tools' bin folders.
//!
//!   ci <course-folder> [--markdown]
//!       What a course author's CI runs: install the plugins the course carries, set the course up
//!       exactly like the app's Set up button does, then check every chapter: the course
//!       validates, every exercise's solution/ passes its tests/ and its starter/ does not.
//!       course.json `requires` and `setup` are checked first, for every platform.
//!
//! Progress goes to stderr; results (JSON, or a Markdown table with --markdown) to stdout. The
//! exit code is 1 when anything failed.
const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const json_util = @import("../../core/json_util.zig");
const spec = @import("../deps/spec.zig");
const service = @import("../deps/service.zig");
const install = @import("../deps/install.zig");
const runtime = @import("../deps/runtime.zig");
const setup = @import("../deps/setup.zig");
const deps_lint = @import("../deps/lint.zig");
const registry = @import("../plugins/registry.zig");
const carry = @import("../plugins/carry.zig");
const courses_svc = @import("../courses/service.zig");
const env_svc = @import("../environments/service.zig");
const mcp_server = @import("../mcp/server.zig");

fn say(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt, args) catch return;
    std.Io.File.stderr().writeStreamingAll(io, s) catch {};
}

fn out(io: std.Io, s: []const u8) !void {
    try std.Io.File.stdout().writeStreamingAll(io, s);
}

fn secondsSince(io: std.Io, start: std.Io.Timestamp) f64 {
    const now = std.Io.Timestamp.now(io, .awake);
    const ms: f64 = @floatFromInt(now.toMilliseconds() - start.toMilliseconds());
    return ms / 1000.0;
}

/// Markdown table cell: no pipes or line breaks.
fn cell(a: Allocator, s: []const u8) ![]const u8 {
    const c = try a.dupe(u8, s);
    for (c) |*ch| switch (ch.*) {
        '|' => ch.* = '/',
        '\n', '\r' => ch.* = ' ',
        else => {},
    };
    return c;
}

// ---- plugin-test ----

const PluginResult = struct {
    id: []const u8,
    /// "pass", "fail", "no-self-test", "setup-failed"
    status: []const u8,
    command: []const u8 = "",
    seconds: f64 = 0,
    message: []const u8 = "",
};

/// Installs every catalog tool in `reqs` that is not installed yet. Returns a message for the
/// first requirement that cannot be met, or null when all are in place.
fn ensureTools(a: Allocator, io: std.Io, reqs: []const spec.Requirement) !?[]const u8 {
    for (reqs) |r| {
        if (r.optional) continue;
        const installed = try runtime.loadInstalled(a, io);
        const res = try service.checkRequirement(a, io, installed, r);
        if (res.status == .ready) continue;
        if (r.isManual()) {
            if (res.status == .unknown) continue;
            return try std.fmt.allocPrint(a, "{s} is manual software and is not installed on this computer", .{r.id});
        }
        if (res.status != .missing) return if (res.detail.len > 0) res.detail else try std.fmt.allocPrint(a, "{s}: {s}", .{ r.id, @tagName(res.status) });
        const t = r.tool orelse return try std.fmt.allocPrint(a, "{s} is not in the tool catalog", .{r.id});
        const target = t.file orelse return try std.fmt.allocPrint(a, "no portable build of {s} for {s}", .{ t.id, spec.platform_key });
        say(io, "  installing {s} {s} …\n", .{ t.id, t.version });
        install.installArchive(a, io, 0, t.id, t.version, target, t.env) catch |e|
            return try std.fmt.allocPrint(a, "installing {s} {s} failed: {s}", .{ t.id, t.version, @errorName(e) });
    }
    return null;
}

fn testOnePlugin(a: Allocator, io: std.Io, plugins_dir: []const u8, dir: []const u8, id: []const u8) !PluginResult {
    const path = try std.fs.path.join(a, &.{ dir, "plugin.json" });
    const raw = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(2 * 1024 * 1024));
    const root = try std.json.parseFromSliceLeaky(std.json.Value, a, raw, .{});
    const st = if (root == .object) root.object.get("self_test") else null;
    const argv: []const []const u8 = if (st) |v| try json_util.cloneStringArray(a, v, "command") else &.{};
    if (argv.len == 0) return .{ .id = id, .status = "no-self-test", .message = "plugin.json declares no self_test command" };
    const command = try std.mem.join(a, " ", argv);

    var reqs: std.ArrayList(spec.Requirement) = .empty;
    try service.collectPlugin(a, io, plugins_dir, id, &reqs, null);
    // The self-test may be Python even when the backend is not.
    if (std.mem.eql(u8, argv[0], "python3") or std.mem.eql(u8, argv[0], "python")) {
        try spec.merge(a, &reqs, .{ .id = "python", .min_version = runtime.min_python });
    }
    try spec.fillFromCatalog(a, reqs.items);
    if (try ensureTools(a, io, reqs.items)) |msg| return .{ .id = id, .status = "setup-failed", .command = command, .message = msg };

    var p = runtime.prepare(a, io, argv) catch |e| return .{ .id = id, .status = "setup-failed", .command = command, .message = @errorName(e) };
    defer p.deinit(a);
    say(io, "  running {s}\n", .{command});
    const start = std.Io.Timestamp.now(io, .awake);
    var child = std.process.spawn(io, .{ .argv = p.argv, .environ_map = p.env, .cwd = .{ .path = dir } }) catch |e|
        return .{ .id = id, .status = "fail", .command = command, .message = @errorName(e) };
    const term = try child.wait(io);
    const secs = secondsSince(io, start);
    return switch (term) {
        .exited => |c| if (c == 0)
            .{ .id = id, .status = "pass", .command = command, .seconds = secs }
        else
            .{ .id = id, .status = "fail", .command = command, .seconds = secs, .message = try std.fmt.allocPrint(a, "exit code {d}", .{c}) },
        else => .{ .id = id, .status = "fail", .command = command, .seconds = secs, .message = "terminated by a signal" },
    };
}

pub fn testPlugins(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, rest: []const []const u8) !u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var all = false;
    var markdown = false;
    var ids: std.ArrayList([]const u8) = .empty;
    for (rest) |s| {
        if (std.mem.eql(u8, s, "--all")) all = true else if (std.mem.eql(u8, s, "--markdown")) markdown = true else try ids.append(a, s);
    }
    if (!all and ids.items.len == 0) return error.NoPluginsGiven;

    var reg = try registry.PluginRegistry.load(gpa, io, cfg.plugins_dir);
    defer reg.deinit(gpa);
    if (all) for (reg.plugins) |pl| try ids.append(a, try a.dupe(u8, pl.id));

    var results: std.ArrayList(PluginResult) = .empty;
    var failed = false;
    for (ids.items) |id| {
        say(io, "- {s}\n", .{id});
        const pl = reg.findById(id) orelse {
            try results.append(a, .{ .id = id, .status = "fail", .message = "no such plugin in the plugins folder" });
            failed = true;
            continue;
        };
        var r = testOnePlugin(a, io, cfg.plugins_dir, pl.dir_path, id) catch |e| PluginResult{ .id = id, .status = "fail", .message = @errorName(e) };
        // With --all, a plugin without a self-test is listed but is not a failure.
        if (std.mem.eql(u8, r.status, "no-self-test") and !all) r.status = "fail";
        if (std.mem.eql(u8, r.status, "fail") or std.mem.eql(u8, r.status, "setup-failed")) failed = true;
        say(io, "  {s}{s}{s}\n", .{ r.status, if (r.message.len > 0) ": " else "", r.message });
        try results.append(a, r);
    }

    if (markdown) {
        var aw: std.Io.Writer.Allocating = .init(a);
        const w = &aw.writer;
        try w.writeAll("| Plugin | Self-test | Result | Time |\n|---|---|---|---|\n");
        for (results.items) |r| try w.print("| {s} | `{s}` | {s}{s} | {d:.1} s |\n", .{
            r.id, try cell(a, r.command), r.status, if (r.message.len > 0) try std.fmt.allocPrint(a, " ({s})", .{try cell(a, r.message)}) else "", r.seconds,
        });
        try out(io, aw.writer.buffered());
    } else {
        try out(io, try json_util.stringifyAlloc(a, results.items));
        try out(io, "\n");
    }
    return @intFromBool(failed);
}

// ---- ci (course) ----

/// Copies a course checkout, without its `.git` folder. Files are streamed (no size limit) and keep
/// their permissions.
fn copyCourse(a: Allocator, io: std.Io, src: []const u8, dst: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, dst);
    var sdir = try cwd.openDir(io, src, .{ .iterate = true });
    defer sdir.close(io);
    var ddir = try cwd.openDir(io, dst, .{});
    defer ddir.close(io);
    var it = sdir.iterate();
    while (try it.next(io)) |e| {
        if (std.mem.eql(u8, e.name, ".git")) continue;
        switch (e.kind) {
            .directory => try copyCourse(a, io, try std.fs.path.join(a, &.{ src, e.name }), try std.fs.path.join(a, &.{ dst, e.name })),
            .file => try sdir.copyFile(e.name, ddir, e.name, io, .{}),
            else => {},
        }
    }
}

fn reportStep(io: std.Io, s: *const setup.Step) void {
    const msg = s.message();
    say(io, "  [{s}] {s}{s}{s}\n", .{ @tagName(s.state), s.label, if (msg.len > 0) " — " else "", msg });
}

const ChapterResult = struct {
    id: []const u8,
    ok: bool,
    exercises: usize = 0,
    issues: []const []const u8 = &.{},
};

pub fn checkCourse(gpa: Allocator, io: std.Io, cfg_in: config_mod.AppConfig, rest: []const []const u8) !u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var folder: ?[]const u8 = null;
    var markdown = false;
    for (rest) |s| {
        if (std.mem.eql(u8, s, "--markdown")) markdown = true else folder = s;
    }
    const given = folder orelse return error.MissingCourseFolder;
    const cwd = std.Io.Dir.cwd();
    const src = cwd.realPathFileAlloc(io, given, a) catch {
        say(io, "{s}: no such folder\n", .{given});
        return 1;
    };
    const manifest_raw = cwd.readFileAlloc(io, try std.fs.path.join(a, &.{ src, "course.json" }), a, .limited(4 * 1024 * 1024)) catch {
        say(io, "{s} has no course.json\n", .{src});
        return 1;
    };
    const manifest = try std.json.parseFromSliceLeaky(std.json.Value, a, manifest_raw, .{});
    const course_id = json_util.getObjString(manifest, "id") orelse {
        say(io, "course.json has no id\n", .{});
        return 1;
    };
    if (!env_svc.isSafeId(course_id)) {
        say(io, "course.json id \"{s}\" is not a valid id\n", .{course_id});
        return 1;
    }

    // Dependency declarations, on every platform (nothing downloaded): stop early on errors.
    const lint = try deps_lint.check(a, manifest, "course", true);
    if (lint.len > 0) say(io, "Dependencies\n", .{});
    for (lint) |i| say(io, "  {s}: {s}\n", .{ @tagName(i.severity), i.text });
    if (deps_lint.hasErrors(lint)) {
        if (markdown) {
            var aw: std.Io.Writer.Allocating = .init(a);
            try aw.writer.print("### Dependencies of {s}\n\n| Severity | Problem |\n|---|---|\n", .{course_id});
            for (lint) |i| try aw.writer.print("| {s} | {s} |\n", .{ @tagName(i.severity), try cell(a, i.text) });
            try out(io, aw.writer.buffered());
        } else {
            var aw: std.Io.Writer.Allocating = .init(a);
            try aw.writer.writeAll("{\"ok\":false,\"dependency_issues\":");
            try deps_lint.writeJson(&aw.writer, lint);
            try aw.writer.writeAll("}\n");
            try out(io, aw.writer.buffered());
        }
        say(io, "course.json requires/setup has errors; fix them first.\n", .{});
        return 1;
    }

    // The app finds a course as <courses folder>/<id>. A checkout under another name is copied.
    var cfg = cfg_in;
    if (std.mem.eql(u8, std.fs.path.basename(src), course_id)) {
        cfg.courses_dir = std.fs.path.dirname(src) orelse ".";
    } else {
        cfg.courses_dir = try std.fs.path.join(a, &.{ cfg.data_dir, "ci-courses" });
        const dst = try std.fs.path.join(a, &.{ cfg.courses_dir, course_id });
        cwd.deleteTree(io, dst) catch {};
        say(io, "Copying the course to {s}\n", .{dst});
        try copyCourse(a, io, src, dst);
    }
    const course_dir = try std.fs.path.join(a, &.{ cfg.courses_dir, course_id });

    say(io, "Plugins\n", .{});
    var report = try carry.installFromCourse(gpa, io, cfg.plugins_dir, course_dir);
    defer report.deinit(gpa);
    for (report.installed) |id| say(io, "  installed {s} (carried by the course)\n", .{id});
    for (report.missing) |id| say(io, "  MISSING {s}: neither installed nor carried in plugins/{s}/\n", .{ id, id });

    say(io, "Set up\n", .{});
    const outcome = try setup.runAndWait(a, gpa, io, cfg, course_id, io, reportStep);
    var setup_ok = outcome.state == .done and report.missing.len == 0;
    for (outcome.steps) |s| if (!s.optional and s.state != .done) {
        setup_ok = false;
    };

    var chapters: std.ArrayList(ChapterResult) = .empty;
    if (setup_ok) {
        say(io, "Chapters\n", .{});
        var detail = try courses_svc.getCourseDetail(gpa, io, cfg.courses_dir, course_id);
        defer detail.deinit(gpa);
        for (detail.chapters) |ch| {
            const res = try mcp_server.runValidationAndTestsAlloc(a, io, cfg, course_id, ch.id);
            const v = std.json.parseFromSliceLeaky(std.json.Value, a, res, .{}) catch std.json.Value{ .null = {} };
            var issues: std.ArrayList([]const u8) = .empty;
            for (json_util.getObjArray(v, "issues") orelse &[_]std.json.Value{}) |iss| {
                if (!std.mem.eql(u8, json_util.getObjString(iss, "severity") orelse "", "error")) continue;
                try issues.append(a, json_util.getObjString(iss, "message") orelse "");
            }
            const r: ChapterResult = .{
                .id = try a.dupe(u8, ch.id),
                .ok = json_util.getObjBool(v, "ok") orelse false,
                .exercises = if (json_util.getObjArray(v, "exercise_checks")) |arr| arr.len else 0,
                .issues = issues.items,
            };
            say(io, "  {s} {s} ({d} exercise checks)\n", .{ if (r.ok) "pass" else "FAIL", r.id, r.exercises });
            for (r.issues) |m| say(io, "    {s}\n", .{m});
            try chapters.append(a, r);
        }
    }
    var ok = setup_ok and chapters.items.len > 0;
    for (chapters.items) |c| if (!c.ok) {
        ok = false;
    };

    if (markdown) {
        var aw: std.Io.Writer.Allocating = .init(a);
        const w = &aw.writer;
        if (lint.len > 0) {
            try w.print("### Dependency warnings\n\n", .{});
            for (lint) |i| try w.print("- {s}\n", .{try cell(a, i.text)});
            try w.writeByte('\n');
        }
        try w.print("### Set up {s} ({s})\n\n| Step | Result | Detail |\n|---|---|---|\n", .{ course_id, spec.platform_key });
        for (report.missing) |id| try w.print("| plugin {s} | missing | neither installed nor carried by the course |\n", .{id});
        for (outcome.steps) |s| try w.print("| {s} | {s} | {s} |\n", .{ try cell(a, s.label), @tagName(s.state), try cell(a, s.message()) });
        if (chapters.items.len > 0) {
            try w.writeAll("\n### Chapters\n\n| Chapter | Result | Exercise checks | Errors |\n|---|---|---|---|\n");
            for (chapters.items) |c| {
                const errs = try std.mem.join(a, "; ", c.issues);
                try w.print("| {s} | {s} | {d} | {s} |\n", .{ c.id, if (c.ok) "pass" else "fail", c.exercises, try cell(a, errs) });
            }
        }
        try out(io, aw.writer.buffered());
    } else {
        var aw: std.Io.Writer.Allocating = .init(a);
        const w = &aw.writer;
        try w.print("{{\"course_id\":", .{});
        try json_util.writeJsonString(w, course_id);
        try w.print(",\"platform\":\"{s}\",\"ok\":{},\"setup_ok\":{},", .{ spec.platform_key, ok, setup_ok });
        try report.writeJsonFields(w);
        try w.writeAll(",\"steps\":[");
        for (outcome.steps, 0..) |s, i| {
            if (i > 0) try w.writeByte(',');
            try w.print("{{\"label\":", .{});
            try json_util.writeJsonString(w, s.label);
            try w.print(",\"state\":\"{s}\",\"message\":", .{@tagName(s.state)});
            try json_util.writeJsonString(w, s.message());
            try w.writeByte('}');
        }
        try w.writeAll("],\"dependency_issues\":");
        try deps_lint.writeJson(w, lint);
        try w.writeAll(",\"chapters\":");
        try w.writeAll(try json_util.stringifyAlloc(a, chapters.items));
        try w.writeAll("}\n");
        try out(io, aw.writer.buffered());
    }
    if (!setup_ok) say(io, "Set up did not finish; chapters were not checked.\n", .{});
    return @intFromBool(!ok);
}
