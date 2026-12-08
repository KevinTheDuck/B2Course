const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const json_util = @import("../../core/json_util.zig");
const plugin_registry = @import("../plugins/registry.zig");
const plugin_rpc = @import("../plugins/rpc_client.zig");

pub fn isSafeId(id: []const u8) bool {
    if (id.len == 0 or id.len > 128) return false;
    if (std.mem.indexOf(u8, id, "..") != null) return false;
    for (id) |c| {
        const ok = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '-' or c == '_';
        if (!ok) return false;
    }
    return true;
}

pub fn getCourseEnvDir(gpa: Allocator, data_dir: []const u8, course_id: []const u8) ![]u8 {
    return std.fs.path.join(gpa, &.{ data_dir, "envs", course_id });
}

pub fn getCourseWorkspacesDir(gpa: Allocator, data_dir: []const u8, course_id: []const u8) ![]u8 {
    return std.fs.path.join(gpa, &.{ data_dir, "workspaces", course_id });
}

pub fn computeDirSizeBytes(gpa: Allocator, io: std.Io, dir_path: []const u8) u64 {
    const cwd = std.Io.Dir.cwd();
    var dir = cwd.openDir(io, dir_path, .{ .iterate = true }) catch return 0;
    defer dir.close(io);

    var walker = dir.walk(gpa) catch return 0;
    defer walker.deinit();

    var total: u64 = 0;
    while (walker.next(io) catch null) |entry| {
        if (entry.kind == .file) {
            if (dir.statFile(io, entry.path, .{})) |st| {
                total += st.size;
            } else |_| {}
        }
    }
    return total;
}

const CourseEnvContext = struct {
    course_dir: []u8,
    env_dir: []u8,
    ws_dir: []u8,
    raw_manifest: []u8,
    parsed: std.json.Parsed(std.json.Value),
    runner_plugin_id: []const u8,
    sandbox_pref: []const u8,
    notes: []const u8,
    plugins: []const []const u8,
    profiles: []const []const u8,
    missing_plugins: []const []const u8,
    environment_json: []u8,

    fn deinit(self: *CourseEnvContext, gpa: Allocator) void {
        gpa.free(self.course_dir);
        gpa.free(self.env_dir);
        gpa.free(self.ws_dir);
        gpa.free(self.environment_json);
        for (self.plugins) |p| gpa.free(p);
        gpa.free(self.plugins);
        for (self.profiles) |rp| gpa.free(rp);
        gpa.free(self.profiles);
        for (self.missing_plugins) |mp| gpa.free(mp);
        gpa.free(self.missing_plugins);
        self.parsed.deinit();
        gpa.free(self.raw_manifest);
    }
};

fn loadCourseEnvContext(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    reg: *const plugin_registry.PluginRegistry,
    course_id: []const u8,
) !CourseEnvContext {
    if (!isSafeId(course_id)) return error.InvalidId;

    const course_dir = try std.fs.path.join(gpa, &.{ cfg.courses_dir, course_id });
    errdefer gpa.free(course_dir);
    const manifest_path = try std.fs.path.join(gpa, &.{ course_dir, "course.json" });
    defer gpa.free(manifest_path);

    const raw = std.Io.Dir.cwd().readFileAlloc(io, manifest_path, gpa, .limited(2 * 1024 * 1024)) catch return error.CourseNotFound;
    errdefer gpa.free(raw);

    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
    errdefer parsed.deinit();
    const root = parsed.value;
    if (root != .object) return error.InvalidCourseManifest;

    const plugins = try json_util.cloneStringArray(gpa, root, "plugins");
    errdefer {
        for (plugins) |p| gpa.free(p);
        gpa.free(plugins);
    }
    const profiles = try json_util.cloneStringArray(gpa, root, "runner_profiles");
    errdefer {
        for (profiles) |rp| gpa.free(rp);
        gpa.free(profiles);
    }

    var missing: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (missing.items) |m| gpa.free(m);
        missing.deinit(gpa);
    }
    var runner_plugin_id: []const u8 = "";
    for (plugins) |pid| {
        if (reg.findById(pid)) |plug| {
            var is_runner = false;
            for (plug.capabilities) |cap| {
                if (std.mem.eql(u8, cap, "runner")) {
                    is_runner = true;
                    break;
                }
            }
            if (runner_plugin_id.len == 0 and is_runner) {
                runner_plugin_id = pid;
            }
        } else {
            try missing.append(gpa, try gpa.dupe(u8, pid));
        }
    }

    var sandbox_pref: []const u8 = "auto";
    var notes: []const u8 = "";
    var env_aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer env_aw.deinit();
    if (root.object.get("environment")) |env_val| {
        if (env_val == .object) {
            if (json_util.getObjString(env_val, "runner")) |er| {
                if (er.len > 0) runner_plugin_id = er;
            }
            if (json_util.getObjString(env_val, "sandbox")) |sb| {
                sandbox_pref = sb;
            }
            if (json_util.getObjString(env_val, "notes")) |nt| {
                notes = nt;
            }
            var jw: std.json.Stringify = .{ .writer = &env_aw.writer };
            try jw.write(env_val);
        } else {
            try env_aw.writer.writeAll("{}");
        }
    } else {
        try env_aw.writer.writeAll("{}");
    }

    const env_dir = try getCourseEnvDir(gpa, cfg.data_dir, course_id);
    errdefer gpa.free(env_dir);
    const ws_dir = try getCourseWorkspacesDir(gpa, cfg.data_dir, course_id);
    errdefer gpa.free(ws_dir);

    return .{
        .course_dir = course_dir,
        .env_dir = env_dir,
        .ws_dir = ws_dir,
        .raw_manifest = raw,
        .parsed = parsed,
        .runner_plugin_id = runner_plugin_id,
        .sandbox_pref = sandbox_pref,
        .notes = notes,
        .plugins = plugins,
        .profiles = profiles,
        .missing_plugins = try missing.toOwnedSlice(gpa),
        .environment_json = try env_aw.toOwnedSlice(),
    };
}

fn callRunnerEnvRpc(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    course_id: []const u8,
    method: []const u8,
) ![]u8 {
    var reg = try plugin_registry.PluginRegistry.load(gpa, io, cfg.plugins_dir);
    defer reg.deinit(gpa);

    var ctx = try loadCourseEnvContext(gpa, io, cfg, &reg, course_id);
    defer ctx.deinit(gpa);

    const env_bytes = computeDirSizeBytes(gpa, io, ctx.env_dir);
    const ws_bytes = computeDirSizeBytes(gpa, io, ctx.ws_dir);

    var rpc_res_opt: ?std.json.Parsed(std.json.Value) = null;
    defer if (rpc_res_opt) |*p| p.deinit();
    // Why the runner could not be asked (it runs on private tools that may not be installed yet).
    var rpc_failure: ?[]const u8 = null;

    if (ctx.runner_plugin_id.len > 0) {
        if (reg.findById(ctx.runner_plugin_id)) |plug| {
            if (plug.backend != null) {
                var paw: std.Io.Writer.Allocating = .init(gpa);
                defer paw.deinit();
                const pw = &paw.writer;
                try pw.writeAll("{\"course_id\":");
                try json_util.writeJsonString(pw, course_id);
                try pw.writeAll(",\"course_dir\":");
                try json_util.writeJsonString(pw, ctx.course_dir);
                try pw.writeAll(",\"env_dir\":");
                try json_util.writeJsonString(pw, ctx.env_dir);
                try pw.writeAll(",\"environment\":");
                try pw.writeAll(ctx.environment_json);
                try pw.writeAll(",\"profiles\":[");
                for (ctx.profiles, 0..) |rp, i| {
                    if (i > 0) try pw.writeByte(',');
                    try json_util.writeJsonString(pw, rp);
                }
                try pw.writeAll("]}");

                if (plugin_rpc.callRaw(gpa, io, plug, method, paw.writer.buffered())) |raw_resp| {
                    defer gpa.free(raw_resp);
                    rpc_res_opt = std.json.parseFromSlice(std.json.Value, gpa, raw_resp, .{}) catch null;
                    if (rpc_res_opt == null) rpc_failure = "The course runner sent an unreadable answer";
                } else |err| rpc_failure = switch (err) {
                    error.PythonNotInstalled, error.ToolNotInstalled => "Set up the course first: the tools its runner needs are not installed yet",
                    else => "The course runner did not start",
                };
            }
        }
    }

    const result_val_opt = if (rpc_res_opt) |p|
        if (p.value == .object) p.value.object.get("result") else null
    else
        null;

    const final_env_bytes = if (std.mem.eql(u8, method, "env/setup"))
        computeDirSizeBytes(gpa, io, ctx.env_dir)
    else
        env_bytes;

    const plugin_ready = if (rpc_failure != null) false else if (result_val_opt) |rv| (json_util.getObjBool(rv, "ready") orelse true) else (ctx.missing_plugins.len == 0);
    const ready = plugin_ready and (ctx.missing_plugins.len == 0);
    const sb_mode = if (result_val_opt) |rv| (json_util.getObjString(rv, "sandbox_mode") orelse ctx.sandbox_pref) else ctx.sandbox_pref;

    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("{\"course_id\":");
    try json_util.writeJsonString(w, course_id);
    try w.print(",\"ready\":{s}", .{if (ready) "true" else "false"});
    try w.writeAll(",\"runner_plugin\":");
    try json_util.writeJsonString(w, ctx.runner_plugin_id);
    try w.writeAll(",\"sandbox_mode\":");
    try json_util.writeJsonString(w, sb_mode);
    try w.writeAll(",\"env_dir\":");
    try json_util.writeJsonString(w, ctx.env_dir);
    try w.print(",\"env_disk_bytes\":{d},\"workspace_disk_bytes\":{d}", .{ final_env_bytes, ws_bytes });
    try w.writeAll(",\"notes\":");
    try json_util.writeJsonString(w, ctx.notes);

    try w.writeAll(",\"missing_plugins\":[");
    for (ctx.missing_plugins, 0..) |mp, i| {
        if (i > 0) try w.writeByte(',');
        try json_util.writeJsonString(w, mp);
    }

    try w.writeAll("],\"items\":");
    if (result_val_opt) |rv| {
        if (rv.object.get("items")) |items_val| {
            var jw: std.json.Stringify = .{ .writer = w };
            try jw.write(items_val);
        } else {
            try w.writeAll("[]");
        }
    } else {
        try w.writeAll("[]");
    }

    try w.writeAll(",\"actions_needed\":");
    if (rpc_failure) |why| {
        try w.writeByte('[');
        try json_util.writeJsonString(w, why);
        try w.writeByte(']');
    } else if (result_val_opt) |rv| {
        if (rv.object.get("actions_needed")) |act_val| {
            var jw: std.json.Stringify = .{ .writer = w };
            try jw.write(act_val);
        } else {
            try w.writeAll("[]");
        }
    } else {
        try w.writeAll("[]");
    }

    if (std.mem.eql(u8, method, "env/setup")) {
        try w.writeAll(",\"logs\":");
        if (result_val_opt) |rv| {
            if (rv.object.get("logs")) |logs_val| {
                var jw: std.json.Stringify = .{ .writer = w };
                try jw.write(logs_val);
            } else {
                try w.writeAll("[]");
            }
        } else {
            try w.writeAll("[]");
        }
    }

    try w.writeByte('}');
    return out.toOwnedSlice();
}

/// The plugin that runs this course's code, or "" when it has none.
pub fn runnerPluginIdAlloc(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, course_id: []const u8) ![]u8 {
    var reg = try plugin_registry.PluginRegistry.load(gpa, io, cfg.plugins_dir);
    defer reg.deinit(gpa);
    var ctx = try loadCourseEnvContext(gpa, io, cfg, &reg, course_id);
    defer ctx.deinit(gpa);
    return gpa.dupe(u8, ctx.runner_plugin_id);
}

pub fn checkCourseEnvironmentJsonAlloc(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    course_id: []const u8,
) ![]u8 {
    return callRunnerEnvRpc(gpa, io, cfg, course_id, "env/check");
}

pub fn setupCourseEnvironmentJsonAlloc(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    course_id: []const u8,
) ![]u8 {
    return callRunnerEnvRpc(gpa, io, cfg, course_id, "env/setup");
}

pub fn cleanupCourseEnvironmentJsonAlloc(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    course_id: []const u8,
    include_workspaces: bool,
) ![]u8 {
    if (!isSafeId(course_id)) return error.InvalidId;

    const env_dir = try getCourseEnvDir(gpa, cfg.data_dir, course_id);
    defer gpa.free(env_dir);
    const ws_dir = try getCourseWorkspacesDir(gpa, cfg.data_dir, course_id);
    defer gpa.free(ws_dir);

    var freed: u64 = 0;
    var removed: std.ArrayList([]const u8) = .empty;
    defer {
        for (removed.items) |r| gpa.free(r);
        removed.deinit(gpa);
    }

    const env_bytes = computeDirSizeBytes(gpa, io, env_dir);
    const env_exists = blk: {
        var d = std.Io.Dir.cwd().openDir(io, env_dir, .{}) catch break :blk false;
        d.close(io);
        break :blk true;
    };
    if (env_exists) {
        std.Io.Dir.cwd().deleteTree(io, env_dir) catch {};
        freed += env_bytes;
        try removed.append(gpa, try gpa.dupe(u8, env_dir));
    }

    if (include_workspaces) {
        const ws_bytes = computeDirSizeBytes(gpa, io, ws_dir);
        const ws_exists = blk: {
            var d = std.Io.Dir.cwd().openDir(io, ws_dir, .{}) catch break :blk false;
            d.close(io);
            break :blk true;
        };
        if (ws_exists) {
            std.Io.Dir.cwd().deleteTree(io, ws_dir) catch {};
            freed += ws_bytes;
            try removed.append(gpa, try gpa.dupe(u8, ws_dir));
        }
    }

    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("{\"ok\":true,\"course_id\":");
    try json_util.writeJsonString(w, course_id);
    try w.print(",\"freed_bytes\":{d},\"removed_paths\":[", .{freed});
    for (removed.items, 0..) |rp, i| {
        if (i > 0) try w.writeByte(',');
        try json_util.writeJsonString(w, rp);
    }
    try w.writeAll("]}");
    return out.toOwnedSlice();
}

pub fn cleanupOrphanedEnvsAndWorkspaces(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
) !u64 {
    const cwd = std.Io.Dir.cwd();
    const envs_root = try std.fs.path.join(gpa, &.{ cfg.data_dir, "envs" });
    defer gpa.free(envs_root);
    const ws_root = try std.fs.path.join(gpa, &.{ cfg.data_dir, "workspaces" });
    defer gpa.free(ws_root);

    var freed: u64 = 0;
    for ([_][]const u8{ envs_root, ws_root }) |parent_dir| {
        var dir = cwd.openDir(io, parent_dir, .{ .iterate = true }) catch continue;
        defer dir.close(io);

        var stale_ids: std.ArrayList([]const u8) = .empty;
        defer {
            for (stale_ids.items) |sid| gpa.free(sid);
            stale_ids.deinit(gpa);
        }

        var it = dir.iterate();
        while (try it.next(io)) |entry| {
            if (entry.kind != .directory) continue;
            if (!isSafeId(entry.name)) continue;
            const cdir = try std.fs.path.join(gpa, &.{ cfg.courses_dir, entry.name });
            defer gpa.free(cdir);
            const exists = blk: {
                var cd = cwd.openDir(io, cdir, .{}) catch break :blk false;
                cd.close(io);
                break :blk true;
            };
            if (!exists) {
                try stale_ids.append(gpa, try gpa.dupe(u8, entry.name));
            }
        }

        for (stale_ids.items) |sid| {
            const sub = try std.fs.path.join(gpa, &.{ parent_dir, sid });
            defer gpa.free(sub);
            freed += computeDirSizeBytes(gpa, io, sub);
            cwd.deleteTree(io, sub) catch {};
        }
    }

    return freed;
}
