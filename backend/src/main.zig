const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const config_mod = @import("core/config.zig");
const core_environ = @import("core/environ.zig");
const http_server = @import("core/http_server.zig");
const json_util = @import("core/json_util.zig");
const sqlite = @import("core/sqlite.zig");
const zip_util = @import("core/zip_util.zig");

const courses_handler = @import("features/courses/handler.zig");
const courses_svc = @import("features/courses/service.zig");
const env_handler = @import("features/environments/handler.zig");
const env_svc = @import("features/environments/service.zig");
const ws_handler = @import("features/workspaces/handler.zig");
const ws_svc = @import("features/workspaces/service.zig");
const runner_handler = @import("features/runner/handler.zig");
const runner_svc = @import("features/runner/service.zig");
const plugins_handler = @import("features/plugins/handler.zig");
const progress_handler = @import("features/progress/handler.zig");
const book_ingest = @import("features/pipeline/book_ingest.zig");
const agent_runner = @import("features/pipeline/agent_runner.zig");
const pipeline_handler = @import("features/pipeline/handler.zig");
const agents_manager = @import("features/agents/manager.zig");
const agents_handler = @import("features/agents/handler.zig");
const authoring_handler = @import("features/authoring/handler.zig");
const progress_repo_main = @import("features/progress/repository.zig");
const activity = @import("features/progress/activity.zig");
const plugins_enabled = @import("features/plugins/enabled.zig");
const mcp_server = @import("features/mcp/server.zig");
const deps_handler = @import("features/deps/handler.zig");
const deps_runtime = @import("features/deps/runtime.zig");
const deps_cli = @import("features/deps/cli.zig");
const ci_cli = @import("features/ci/cli.zig");
const limitations_handler = @import("features/limitations/handler.zig");
const updates_handler = @import("features/updates/handler.zig");
const updates_app = @import("features/updates/app.zig");

/// This build's version; raised by each release commit.
pub const app_version = "0.3.6";

const ServerContext = struct {
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    db: *sqlite.Db,
    db_mutex: std.Io.Mutex = .init,
    job_mgr: *agent_runner.JobManager,
    agents: *agents_manager.Manager,
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    var clean_env = try core_environ.initSanitized(gpa, init.environ_map);
    defer clean_env.deinit();
    agents_manager.setParentEnviron(&clean_env);
    var cfg = try config_mod.AppConfig.initDefaults(gpa, io, &clean_env);
    defer cfg.deinit(gpa);

    var args_list: std.ArrayList([]const u8) = .empty;
    defer {
        for (args_list.items) |a| gpa.free(a);
        args_list.deinit(gpa);
    }
    var arg_it = try init.minimal.args.iterateAllocator(gpa);
    defer arg_it.deinit();
    while (arg_it.next()) |arg| {
        try args_list.append(gpa, try gpa.dupe(u8, arg));
    }

    const args = args_list.items;
    if (args.len >= 2 and (std.mem.eql(u8, args[1], "--help") or std.mem.eql(u8, args[1], "-h"))) {
        try printUsage(io);
        return;
    }

    // Parse shared path overrides
    var pos_args: std.ArrayList([]const u8) = .empty;
    defer pos_args.deinit(gpa);

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--port") and i + 1 < args.len) {
            i += 1;
            cfg.port = std.fmt.parseInt(u16, args[i], 10) catch 7420;
            cfg.port_explicit = true;
        } else if (std.mem.eql(u8, a, "--host") and i + 1 < args.len) {
            i += 1;
            cfg.host = args[i];
        } else if (std.mem.eql(u8, a, "--open")) {
            cfg.open_browser = true;
        } else if (std.mem.eql(u8, a, "--no-open")) {
            cfg.open_browser = false;
        } else if (std.mem.eql(u8, a, "--restarted")) {
            // Started by an update's restart: the old process may still hold the port briefly.
            cfg.port_wait = true;
        } else if (std.mem.eql(u8, a, "--courses-dir") and i + 1 < args.len) {
            i += 1;
            gpa.free(cfg.courses_dir);
            cfg.courses_dir = try gpa.dupe(u8, args[i]);
        } else if (std.mem.eql(u8, a, "--plugins-dir") and i + 1 < args.len) {
            i += 1;
            gpa.free(cfg.plugins_dir);
            cfg.plugins_dir = try gpa.dupe(u8, args[i]);
        } else if (std.mem.eql(u8, a, "--sources-dir") and i + 1 < args.len) {
            i += 1;
            gpa.free(cfg.sources_dir);
            cfg.sources_dir = try gpa.dupe(u8, args[i]);
        } else if (std.mem.eql(u8, a, "--data-dir") and i + 1 < args.len) {
            i += 1;
            gpa.free(cfg.data_dir);
            cfg.data_dir = try gpa.dupe(u8, args[i]);
        } else if (std.mem.eql(u8, a, "--frontend-dir") and i + 1 < args.len) {
            i += 1;
            gpa.free(cfg.frontend_dist_dir);
            cfg.frontend_dist_dir = try gpa.dupe(u8, args[i]);
        } else {
            try pos_args.append(gpa, a);
        }
    }

    try cfg.ensureDirectories(gpa, io);
    // Plugin processes run in other folders, so folders given relative to here are made absolute.
    inline for (.{ "courses_dir", "plugins_dir", "sources_dir", "data_dir" }) |field| {
        if (!std.fs.path.isAbsolute(@field(cfg, field))) {
            if (std.Io.Dir.cwd().realPathFileAlloc(io, @field(cfg, field), gpa)) |abs_z| {
                defer gpa.free(abs_z);
                const abs = try gpa.dupe(u8, abs_z);
                gpa.free(@field(cfg, field));
                @field(cfg, field) = abs;
            } else |_| {}
        }
    }
    deps_runtime.setDataDir(cfg.data_dir);
    updates_app.rememberArgs(args);
    updates_app.init(io);

    // Double-click / zero-argument launch: start local server and open default browser
    if (pos_args.items.len == 0) {
        cfg.open_browser = true;
        try runServe(gpa, io, cfg);
        return;
    }

    const cmd = pos_args.items[0];
    if (std.mem.eql(u8, cmd, "serve")) {
        try runServe(gpa, io, cfg);
    } else if (std.mem.eql(u8, cmd, "mcp")) {
        try mcp_server.runStdioServer(gpa, io, cfg);
    } else if (std.mem.eql(u8, cmd, "ingest")) {
        try runCliIngest(gpa, io, cfg, pos_args.items[1..]);
    } else if (std.mem.eql(u8, cmd, "validate")) {
        try runCliValidate(gpa, io, cfg, pos_args.items[1..]);
    } else if (std.mem.eql(u8, cmd, "test-exercise")) {
        try runCliTestExercise(gpa, io, cfg, pos_args.items[1..]);
    } else if (std.mem.eql(u8, cmd, "export")) {
        try runCliExport(gpa, io, cfg, pos_args.items[1..]);
    } else if (std.mem.eql(u8, cmd, "import")) {
        try runCliImport(gpa, io, cfg, pos_args.items[1..]);
    } else if (std.mem.eql(u8, cmd, "env")) {
        try runCliEnv(gpa, io, cfg, pos_args.items[1..]);
    } else if (std.mem.eql(u8, cmd, "deps")) {
        const code = try deps_cli.run(gpa, io, pos_args.items[1..]);
        if (code != 0) std.process.exit(code);
    } else if (std.mem.eql(u8, cmd, "plugin-test")) {
        const code = try ci_cli.testPlugins(gpa, io, cfg, pos_args.items[1..]);
        if (code != 0) std.process.exit(code);
    } else if (std.mem.eql(u8, cmd, "ci")) {
        const code = try ci_cli.checkCourse(gpa, io, cfg, pos_args.items[1..]);
        if (code != 0) std.process.exit(code);
    } else if (std.mem.eql(u8, cmd, "delete-course")) {
        try runCliDeleteCourse(gpa, io, cfg, pos_args.items[1..]);
    } else if (std.mem.eql(u8, cmd, "clean-orphans")) {
        const freed = try env_svc.cleanupOrphanedEnvsAndWorkspaces(gpa, io, cfg);
        const msg = try std.fmt.allocPrint(gpa, "{{\"ok\":true,\"freed_bytes\":{d}}}\n", .{freed});
        defer gpa.free(msg);
        try std.Io.File.stdout().writeStreamingAll(io, msg);
    } else {
        try printUsage(io);
        std.process.exit(1);
    }
}

fn printUsage(io: std.Io) !void {
    const out = std.Io.File.stdout();
    try out.writeStreamingAll(io,
        \\b2course — Modular Agent-First Interactive Learning Platform
        \\
        \\Usage:
        \\  b2course                     (zero args: start local app & open browser)
        \\  b2course serve [--port 7420] [--host 127.0.0.1] [--open|--no-open] [--courses-dir ...] [--plugins-dir ...] [--data-dir ...]
        \\  b2course mcp [--courses-dir ...] [--plugins-dir ...] [--sources-dir ...]
        \\  b2course ingest <book-path> --book-id <id> [--max-pages <N>]
        \\  b2course validate <course-id> [--chapter <chapter-id>]
        \\  b2course test-exercise <course-id> <chapter-id> <exercise-id> [--profile modules|headers|all] [--target solution|starter]
        \\  b2course export <course-id> <output.b2c>
        \\  b2course import <input.b2c>
        \\  b2course env <check|setup|clean> <course-id> [--include-workspaces]
        \\  b2course deps <list|install|check|verify> [<tool[@version]>... | --all] [--platform P | --all-platforms] [--markdown]
        \\  b2course deps verify --from <course.json|plugin.json> --all-platforms   (check the tools a course or plugin defines)
        \\  b2course deps run -- <command> [args...]   (with the private tools on PATH)
        \\  b2course plugin-test (<plugin-id>... | --all) [--markdown]   (install a plugin's tools, run its self_test)
        \\  b2course ci <course-folder> [--markdown]   (set a course up, check every chapter and exercise)
        \\  b2course delete-course <course-id>
        \\  b2course clean-orphans
        \\
    );
}

fn runCliIngest(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, rest: []const []const u8) !void {
    if (rest.len < 1) return error.MissingBookPath;
    const source_path = rest[0];
    var book_id: []const u8 = "book";
    var max_pages: usize = 10;

    var i: usize = 1;
    while (i < rest.len) : (i += 1) {
        if (std.mem.eql(u8, rest[i], "--book-id") and i + 1 < rest.len) {
            i += 1;
            book_id = rest[i];
        } else if (std.mem.eql(u8, rest[i], "--max-pages") and i + 1 < rest.len) {
            i += 1;
            max_pages = std.fmt.parseInt(usize, rest[i], 10) catch 10;
        }
    }

    var idx = try book_ingest.ingestBook(gpa, io, cfg.sources_dir, source_path, book_id, max_pages);
    defer idx.deinit(gpa);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try idx.writeJson(&aw.writer);
    try std.Io.File.stdout().writeStreamingAll(io, aw.writer.buffered());
    try std.Io.File.stdout().writeStreamingAll(io, "\n");
}

fn runCliValidate(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, rest: []const []const u8) !void {
    if (rest.len < 1) return error.MissingCourseId;
    const course_id = rest[0];
    var chapter_opt: ?[]const u8 = null;
    var i: usize = 1;
    while (i < rest.len) : (i += 1) {
        if (std.mem.eql(u8, rest[i], "--chapter") and i + 1 < rest.len) {
            i += 1;
            chapter_opt = rest[i];
        }
    }

    if (chapter_opt) |ch| {
        const res = try mcp_server.runValidationAndTestsAlloc(gpa, io, cfg, course_id, ch);
        defer gpa.free(res);
        try std.Io.File.stdout().writeStreamingAll(io, res);
        try std.Io.File.stdout().writeStreamingAll(io, "\n");
        if (std.mem.indexOf(u8, res, "\"ok\":true") == null) std.process.exit(1);
    } else {
        var detail = try courses_svc.getCourseDetail(gpa, io, cfg.courses_dir, course_id);
        defer detail.deinit(gpa);
        var all_ok = true;
        for (detail.chapters) |ch| {
            const res = try mcp_server.runValidationAndTestsAlloc(gpa, io, cfg, course_id, ch.id);
            defer gpa.free(res);
            try std.Io.File.stdout().writeStreamingAll(io, res);
            try std.Io.File.stdout().writeStreamingAll(io, "\n");
            if (std.mem.indexOf(u8, res, "\"ok\":true") == null) all_ok = false;
        }
        if (!all_ok) std.process.exit(1);
    }
}

fn runCliTestExercise(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, rest: []const []const u8) !void {
    if (rest.len < 3) return error.MissingArguments;
    const course_id = rest[0];
    const chapter_id = rest[1];
    const exercise_id = rest[2];
    var profile: []const u8 = "all";
    var target: []const u8 = "solution";

    var i: usize = 3;
    while (i < rest.len) : (i += 1) {
        if (std.mem.eql(u8, rest[i], "--profile") and i + 1 < rest.len) {
            i += 1;
            profile = rest[i];
        } else if (std.mem.eql(u8, rest[i], "--target") and i + 1 < rest.len) {
            i += 1;
            target = rest[i];
        }
    }

    const parts: ws_svc.WorkspaceParts = .{
        .course_id = course_id,
        .chapter_id = chapter_id,
        .exercise_id = exercise_id,
    };
    const ex_dir = try ws_svc.getExerciseDir(gpa, cfg.courses_dir, parts);
    defer gpa.free(ex_dir);
    var manifest = try courses_svc.loadExerciseManifest(gpa, io, ex_dir);
    defer manifest.deinit(gpa);

    const target_dir = try std.fs.path.join(gpa, &.{ ex_dir, target });
    defer gpa.free(target_dir);

    const profiles: []const []const u8 = if (std.mem.eql(u8, profile, "all"))
        (if (manifest.profiles.len > 0) manifest.profiles else &.{manifest.default_profile})
    else
        &.{profile};

    var all_passed = true;
    for (profiles) |prof| {
        const res = try runner_svc.executeDirectory(gpa, io, cfg.courses_dir, cfg.plugins_dir, cfg.data_dir, parts, target_dir, .{
            .mode = "test",
            .profile = prof,
        });
        defer gpa.free(res);
        try std.Io.File.stdout().writeStreamingAll(io, res);
        try std.Io.File.stdout().writeStreamingAll(io, "\n");
        var parsed_res = std.json.parseFromSlice(std.json.Value, gpa, res, .{}) catch null;
        defer if (parsed_res) |*pr| pr.deinit();
        const passed = if (parsed_res) |pr| (json_util.getObjBool(pr.value, "passed") orelse false) else false;
        if (!passed) {
            all_passed = false;
        }
    }
    if (!all_passed and std.mem.eql(u8, target, "solution")) {
        std.process.exit(1);
    }
}

fn runCliExport(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, rest: []const []const u8) !void {
    if (rest.len < 2) return error.MissingArguments;
    const course_id = rest[0];
    const out_path = rest[1];
    const course_dir = try std.fs.path.join(gpa, &.{ cfg.courses_dir, course_id });
    defer gpa.free(course_dir);
    _ = @import("features/plugins/carry.zig").vendorIntoCourse(gpa, io, cfg.plugins_dir, course_dir) catch 0;
    try zip_util.packDirectoryToZip(gpa, io, course_dir, out_path);
    const msg = try std.fmt.allocPrint(gpa, "Exported {s} to {s}\n", .{ course_id, out_path });
    defer gpa.free(msg);
    try std.Io.File.stdout().writeStreamingAll(io, msg);
}

fn runCliImport(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, rest: []const []const u8) !void {
    if (rest.len < 1) return error.MissingBundlePath;
    var report: @import("features/plugins/carry.zig").InstallReport = .{};
    defer report.deinit(gpa);
    var summary = try courses_svc.importCourseBundle(gpa, io, cfg.courses_dir, cfg.plugins_dir, cfg.data_dir, rest[0], &report);
    defer summary.deinit(gpa);
    for (report.installed) |id| {
        const line = try std.fmt.allocPrint(gpa, "Installed plugin {s}\n", .{id});
        defer gpa.free(line);
        try std.Io.File.stdout().writeStreamingAll(io, line);
    }
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try summary.writeJson(&aw.writer);
    try std.Io.File.stdout().writeStreamingAll(io, aw.writer.buffered());
    try std.Io.File.stdout().writeStreamingAll(io, "\n");
}

fn runCliEnv(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, rest: []const []const u8) !void {
    if (rest.len < 2) return error.MissingArguments;
    const action = rest[0];
    const course_id = rest[1];
    var include_ws = false;
    for (rest[2..]) |arg| {
        if (std.mem.eql(u8, arg, "--include-workspaces")) include_ws = true;
    }

    const json = if (std.mem.eql(u8, action, "check"))
        try env_svc.checkCourseEnvironmentJsonAlloc(gpa, io, cfg, course_id)
    else if (std.mem.eql(u8, action, "setup"))
        try env_svc.setupCourseEnvironmentJsonAlloc(gpa, io, cfg, course_id)
    else if (std.mem.eql(u8, action, "clean"))
        try env_svc.cleanupCourseEnvironmentJsonAlloc(gpa, io, cfg, course_id, include_ws)
    else
        return error.InvalidEnvAction;
    defer gpa.free(json);
    try std.Io.File.stdout().writeStreamingAll(io, json);
    try std.Io.File.stdout().writeStreamingAll(io, "\n");
}

fn runCliDeleteCourse(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, rest: []const []const u8) !void {
    if (rest.len < 1) return error.MissingCourseId;
    const course_id = rest[0];
    const db_path = try cfg.sqlitePath(gpa);
    defer gpa.free(db_path);
    var db = try sqlite.Db.open(db_path);
    defer db.close();

    const json = try courses_svc.deleteCourseCompletelyJsonAlloc(gpa, io, cfg, &db, course_id);
    defer gpa.free(json);
    try std.Io.File.stdout().writeStreamingAll(io, json);
    try std.Io.File.stdout().writeStreamingAll(io, "\n");
}

fn runServe(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig) !void {
    {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        updates_app.cleanUp(arena.allocator(), io);
    }
    const db_path = try cfg.sqlitePath(gpa);
    defer gpa.free(db_path);
    var db = try sqlite.Db.open(db_path);
    defer db.close();

    var job_mgr = agent_runner.JobManager.init(gpa, io, cfg);
    defer job_mgr.deinit();

    var agents = agents_manager.Manager.init(gpa, io, cfg);
    defer agents.deinit();

    // Mirror the user's disabled-plugin list for processes that can't read the database (MCP).
    if (progress_repo_main.getPluginStateJson(gpa, &db, "_host", "disabled_plugins") catch null) |v| {
        defer gpa.free(v);
        if (v.len > 0) plugins_enabled.writeMirror(gpa, io, cfg.data_dir, v);
    }

    var ctx: ServerContext = .{
        .gpa = gpa,
        .io = io,
        .cfg = cfg,
        .db = &db,
        .job_mgr = &job_mgr,
        .agents = &agents,
    };

    var bound_port: u16 = cfg.port;
    var tcp_server: std.Io.net.Server = blk: {
        if (cfg.port_explicit) {
            const addr = try std.Io.net.IpAddress.parseIp4(cfg.host, cfg.port);
            var tries: usize = 0;
            while (true) : (tries += 1) {
                break :blk addr.listen(io, .{ .reuse_address = true }) catch |err| {
                    if (err != error.AddressInUse or !cfg.port_wait or tries >= 50) return err;
                    try io.sleep(std.Io.Duration.fromMilliseconds(200), .awake);
                    continue;
                };
            }
        }
        var offset: u16 = 0;
        while (offset < 20) : (offset += 1) {
            const candidate: u16 = cfg.port +| offset;
            const addr = try std.Io.net.IpAddress.parseIp4(cfg.host, candidate);
            if (addr.listen(io, .{ .reuse_address = true })) |srv| {
                bound_port = candidate;
                break :blk srv;
            } else |err| switch (err) {
                error.AddressInUse => continue,
                else => return err,
            }
        }
        const fallback_addr = try std.Io.net.IpAddress.parseIp4(cfg.host, cfg.port);
        break :blk try fallback_addr.listen(io, .{ .reuse_address = true });
    };
    defer tcp_server.deinit(io);
    ctx.cfg.port = bound_port;

    const url = try std.fmt.allocPrint(gpa, "http://{s}:{d}", .{ cfg.host, bound_port });
    defer gpa.free(url);
    const startup_msg = try std.fmt.allocPrint(
        gpa,
        "B2Course is running! Open {s} in your browser (press Ctrl+C to stop).\n",
        .{url},
    );
    defer gpa.free(startup_msg);
    try std.Io.File.stdout().writeStreamingAll(io, startup_msg);

    if (cfg.open_browser) {
        launchBrowserDetached(gpa, io, url);
    }

    while (true) {
        const stream = tcp_server.accept(io) catch continue;
        const conn_ctx = gpa.create(ConnArgs) catch {
            stream.close(io);
            continue;
        };
        conn_ctx.* = .{ .ctx = &ctx, .stream = stream };
        const t = std.Thread.spawn(.{}, handleConnectionThread, .{conn_ctx}) catch {
            gpa.destroy(conn_ctx);
            stream.close(io);
            continue;
        };
        t.detach();
    }
}

const ConnArgs = struct {
    ctx: *ServerContext,
    stream: std.Io.net.Stream,
};

const BrowserLaunchArgs = struct {
    gpa: Allocator,
    io: std.Io,
    url: []u8,
};

fn browserThreadMain(args: *BrowserLaunchArgs) void {
    defer {
        args.gpa.free(args.url);
        args.gpa.destroy(args);
    }
    const argv: []const []const u8 = switch (builtin.os.tag) {
        .windows => &.{ "cmd", "/c", "start", "", args.url },
        .macos => &.{ "open", args.url },
        else => &.{ "xdg-open", args.url },
    };
    var child = std.process.spawn(args.io, .{
        .argv = argv,
        .environ_map = core_environ.get(),
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
        .create_no_window = true,
    }) catch return;
    _ = child.wait(args.io) catch {};
}

fn launchBrowserDetached(gpa: Allocator, io: std.Io, url: []const u8) void {
    const owned_url = gpa.dupe(u8, url) catch return;
    const bargs = gpa.create(BrowserLaunchArgs) catch {
        gpa.free(owned_url);
        return;
    };
    bargs.* = .{ .gpa = gpa, .io = io, .url = owned_url };
    const t = std.Thread.spawn(.{}, browserThreadMain, .{bargs}) catch {
        gpa.free(owned_url);
        gpa.destroy(bargs);
        return;
    };
    t.detach();
}

fn handleConnectionThread(args: *ConnArgs) void {
    const ctx = args.ctx;
    const stream = args.stream;
    ctx.gpa.destroy(args);
    defer stream.close(ctx.io);

    var rbuf: [16384]u8 = undefined;
    var wbuf: [16384]u8 = undefined;
    var reader = stream.reader(ctx.io, &rbuf);
    var writer = stream.writer(ctx.io, &wbuf);
    var server = std.http.Server.init(&reader.interface, &writer.interface);

    while (true) {
        var req = server.receiveHead() catch break;
        const keep_alive = req.head.keep_alive;
        routeRequest(ctx, &req) catch |err| {
            std.log.err("request {s} {s} failed: {s}", .{ @tagName(req.head.method), req.head.target, @errorName(err) });
            http_server.sendError(ctx.gpa, &req, .internal_server_error, "INTERNAL_ERROR", @errorName(err), null) catch break;
        };
        if (!keep_alive) break;
    }
}

fn routeRequest(ctx: *ServerContext, req: *std.http.Server.Request) !void {
    const gpa = ctx.gpa;
    const io = ctx.io;
    const cfg = ctx.cfg;

    if (req.head.method == .OPTIONS) {
        try req.respond("", .{
            .status = .no_content,
            .extra_headers = &http_server.CorsHeaders,
        });
        return;
    }

    // Copy the target: handlers read the body later, which can reuse the buffer that
    // `req.head` slices point into (large uploads), leaving path segments dangling.
    const target_copy = try gpa.dupe(u8, req.head.target);
    defer gpa.free(target_copy);
    const parts = http_server.splitTarget(target_copy);
    const path = parts.path;
    const query = parts.query;

    // Agents (tutor + authoring sessions)
    if (try agents_handler.route(gpa, io, cfg, ctx.agents, req, path, query)) return;
    if (try authoring_handler.route(gpa, io, cfg, req, path, query)) return;
    if (try deps_handler.route(gpa, io, cfg, req, path)) return;
    if (try limitations_handler.route(gpa, io, cfg, req, path, query)) return;
    if (try updates_handler.route(gpa, io, cfg, req, path, query, app_version)) return;

    // Health & Config
    if (req.head.method == .GET and std.mem.eql(u8, path, "/api/v1/health")) {
        const body = try std.fmt.allocPrint(gpa, "{{\"status\":\"ok\",\"version\":\"{s}\",\"os\":\"{s}\"}}", .{ app_version, @tagName(builtin.os.tag) });
        defer gpa.free(body);
        try http_server.sendJson(req, .ok, body);
        return;
    }
    if (req.head.method == .GET and std.mem.eql(u8, path, "/api/v1/config")) {
        const exe_raw: [:0]u8 = std.process.executablePathAlloc(io, gpa) catch try gpa.dupeSentinel(u8, "b2course", 0);
        defer gpa.free(exe_raw);
        const exe = if (std.mem.endsWith(u8, exe_raw, " (deleted)"))
            exe_raw[0 .. exe_raw.len - " (deleted)".len]
        else
            exe_raw;
        const in_appimage = if (core_environ.get()) |env|
            if (env.get("B2COURSE_APPIMAGE")) |v| v.len > 0 else false
        else
            false;
        const install_kind: []const u8 = if (in_appimage)
            "appimage"
        else if (updates_app.detect(gpa, io)) |inst| blk: {
            const k = @tagName(inst.kind);
            gpa.free(inst.dir);
            break :blk k;
        } else |_| "desktop";

        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();
        const w = &aw.writer;
        try w.writeAll("{\"courses_dir\":");
        try json_util.writeJsonString(w, cfg.courses_dir);
        try w.writeAll(",\"plugins_dir\":");
        try json_util.writeJsonString(w, cfg.plugins_dir);
        try w.writeAll(",\"sources_dir\":");
        try json_util.writeJsonString(w, cfg.sources_dir);
        try w.writeAll(",\"data_dir\":");
        try json_util.writeJsonString(w, cfg.data_dir);
        try w.writeAll(",\"host\":");
        try json_util.writeJsonString(w, cfg.host);
        try w.print(",\"port\":{d},\"executable_path\":", .{cfg.port});
        try json_util.writeJsonString(w, exe);
        try w.writeAll(",\"install_kind\":");
        try json_util.writeJsonString(w, install_kind);
        try w.writeByte('}');
        try http_server.sendJson(req, .ok, aw.writer.buffered());
        return;
    }

    // Courses
    if (req.head.method == .GET and std.mem.eql(u8, path, "/api/v1/courses")) {
        try courses_handler.handleListCourses(gpa, io, cfg, req);
        return;
    }
    if (req.head.method == .POST and std.mem.eql(u8, path, "/api/v1/courses/import/git")) {
        try courses_handler.handleImportGit(gpa, io, cfg, req);
        return;
    }
    if (req.head.method == .POST and std.mem.eql(u8, path, "/api/v1/courses/import/bundle")) {
        try courses_handler.handleImportBundle(gpa, io, cfg, req);
        return;
    }
    if (std.mem.startsWith(u8, path, "/api/v1/courses/")) {
        const rest = path["/api/v1/courses/".len..];
        var segs: [6][]const u8 = undefined;
        const n = splitSegs(rest, &segs);
        if (n == 1 and req.head.method == .GET) {
            try courses_handler.handleGetCourse(gpa, io, cfg, segs[0], req);
            return;
        } else if (n == 1 and req.head.method == .DELETE) {
            try courses_handler.handleDeleteCourse(gpa, io, cfg, ctx.db, &ctx.db_mutex, segs[0], req);
            return;
        } else if (n == 2 and req.head.method == .POST and std.mem.eql(u8, segs[1], "update")) {
            try courses_handler.handleUpdateCourse(gpa, io, cfg, segs[0], req);
            return;
        } else if (n == 2 and req.head.method == .GET and std.mem.eql(u8, segs[1], "ledger")) {
            try courses_handler.handleGetLedger(gpa, io, cfg, segs[0], req);
            return;
        } else if (n == 2 and req.head.method == .GET and std.mem.eql(u8, segs[1], "export")) {
            try courses_handler.handleExportCourse(gpa, io, cfg, segs[0], req);
            return;
        } else if (n == 2 and req.head.method == .GET and std.mem.eql(u8, segs[1], "environment")) {
            try env_handler.handleGetEnvironment(gpa, io, cfg, segs[0], req);
            return;
        } else if (n == 3 and req.head.method == .POST and std.mem.eql(u8, segs[1], "environment") and std.mem.eql(u8, segs[2], "setup")) {
            try env_handler.handleSetupEnvironment(gpa, io, cfg, segs[0], req);
            return;
        } else if (n == 3 and req.head.method == .POST and std.mem.eql(u8, segs[1], "environment") and std.mem.eql(u8, segs[2], "cleanup")) {
            try env_handler.handleCleanupEnvironment(gpa, io, cfg, segs[0], req);
            return;
        } else if (n == 3 and req.head.method == .GET and std.mem.eql(u8, segs[1], "chapters")) {
            try courses_handler.handleGetChapter(gpa, io, cfg, segs[0], segs[2], req);
            return;
        }
    }

    // Workspaces & Runner
    if (req.head.method == .POST and std.mem.eql(u8, path, "/api/v1/workspaces")) {
        try ws_handler.handleEnsureWorkspace(gpa, io, cfg, req);
        return;
    }
    if (std.mem.startsWith(u8, path, "/api/v1/workspaces/")) {
        const rest = path["/api/v1/workspaces/".len..];
        var segs: [4][]const u8 = undefined;
        const n = splitSegs(rest, &segs);
        if (n == 2) {
            const ws_id = segs[0];
            const action = segs[1];
            if (req.head.method == .GET and std.mem.eql(u8, action, "files")) {
                try ws_handler.handleListFiles(gpa, io, cfg, ws_id, req);
                return;
            } else if (req.head.method == .GET and std.mem.eql(u8, action, "file")) {
                try ws_handler.handleReadFile(gpa, io, cfg, ws_id, query, req);
                return;
            } else if (req.head.method == .PUT and std.mem.eql(u8, action, "file")) {
                try ws_handler.handleWriteFile(gpa, io, cfg, ws_id, req);
                return;
            } else if (req.head.method == .DELETE and std.mem.eql(u8, action, "file")) {
                try ws_handler.handleDeleteFile(gpa, io, cfg, ws_id, query, req);
                return;
            } else if (req.head.method == .POST and std.mem.eql(u8, action, "mkdir")) {
                try ws_handler.handleMkdir(gpa, io, cfg, ws_id, req);
                return;
            } else if (req.head.method == .POST and std.mem.eql(u8, action, "rename")) {
                try ws_handler.handleRename(gpa, io, cfg, ws_id, req);
                return;
            } else if (req.head.method == .POST and std.mem.eql(u8, action, "reset")) {
                try ws_handler.handleReset(gpa, io, cfg, ws_id, req);
                return;
            } else if (req.head.method == .POST and std.mem.eql(u8, action, "snippet")) {
                try ws_handler.handleSnippet(gpa, io, cfg, ws_id, req);
                return;
            } else if (req.head.method == .GET and std.mem.eql(u8, action, "events")) {
                try ws_handler.handleEvents(gpa, io, cfg, ws_id, req);
                return;
            } else if (req.head.method == .POST and std.mem.eql(u8, action, "run")) {
                try runner_handler.handleInvoke(gpa, io, cfg, ctx.db, &ctx.db_mutex, ws_id, "run", req);
                return;
            } else if (req.head.method == .POST and std.mem.eql(u8, action, "test")) {
                try runner_handler.handleInvoke(gpa, io, cfg, ctx.db, &ctx.db_mutex, ws_id, "test", req);
                return;
            }
        }
    }

    // Activity (Library stats)
    if (req.head.method == .GET and std.mem.eql(u8, path, "/api/v1/activity")) {
        try activity.handleGetActivity(gpa, io, cfg, ctx.db, &ctx.db_mutex, req);
        return;
    }
    if (req.head.method == .POST and std.mem.eql(u8, path, "/api/v1/activity/heartbeat")) {
        try activity.handleHeartbeat(gpa, io, cfg, ctx.db, &ctx.db_mutex, req);
        return;
    }

    // Progress
    if (std.mem.startsWith(u8, path, "/api/v1/progress/")) {
        const rest = path["/api/v1/progress/".len..];
        var segs: [6][]const u8 = undefined;
        const n = splitSegs(rest, &segs);
        if (n == 0 or !courses_svc.isSafeId(segs[0])) {
            try http_server.sendError(gpa, req, .bad_request, "INVALID_COURSE_ID", "Invalid course ID", null);
            return;
        }

        if (n == 1 and req.head.method == .GET) {
            ctx.db_mutex.lockUncancelable(io);
            defer ctx.db_mutex.unlock(io);
            try progress_handler.handleGetProgress(gpa, ctx.db, segs[0], req);
            return;
        } else if (n == 3 and req.head.method == .PUT and std.mem.eql(u8, segs[1], "steps")) {
            ctx.db_mutex.lockUncancelable(io);
            defer ctx.db_mutex.unlock(io);
            try progress_handler.handleUpdateStep(gpa, ctx.db, segs[0], segs[2], req);
            return;
        } else if (n == 3 and req.head.method == .POST and std.mem.eql(u8, segs[1], "checks")) {
            try progress_handler.handleSubmitCheck(gpa, io, cfg, ctx.db, &ctx.db_mutex, segs[0], segs[2], req);
            return;
        } else if (n == 4 and req.head.method == .POST and std.mem.eql(u8, segs[1], "exercises") and std.mem.eql(u8, segs[3], "hint")) {
            try progress_handler.handleUnlockHint(gpa, io, cfg, ctx.db, &ctx.db_mutex, segs[0], segs[2], req);
            return;
        } else if (n == 3 and req.head.method == .POST and std.mem.eql(u8, segs[1], "interviews")) {
            ctx.db_mutex.lockUncancelable(io);
            defer ctx.db_mutex.unlock(io);
            try progress_handler.handleSubmitInterview(gpa, ctx.db, segs[0], segs[2], req);
            return;
        } else if (n == 3 and req.head.method == .PUT and std.mem.eql(u8, segs[1], "notes")) {
            ctx.db_mutex.lockUncancelable(io);
            defer ctx.db_mutex.unlock(io);
            try progress_handler.handleSaveNote(gpa, ctx.db, segs[0], segs[2], req);
            return;
        }
    }

    // Plugins
    if (req.head.method == .GET and std.mem.eql(u8, path, "/api/v1/plugins")) {
        try plugins_handler.handleListPlugins(gpa, io, cfg.plugins_dir, req);
        return;
    }
    if (std.mem.startsWith(u8, path, "/api/v1/plugins/")) {
        const rest = path["/api/v1/plugins/".len..];
        if (std.mem.indexOfScalar(u8, rest, '/')) |slash| {
            const plugin_id = rest[0..slash];
            const tail = rest[slash + 1 ..];
            if ((req.head.method == .GET or req.head.method == .HEAD) and std.mem.startsWith(u8, tail, "assets/")) {
                const asset_path = tail["assets/".len..];
                try plugins_handler.handlePluginAsset(gpa, io, cfg.plugins_dir, plugin_id, asset_path, req);
                return;
            } else if (req.head.method == .POST and std.mem.eql(u8, tail, "rpc")) {
                try plugins_handler.handlePluginRpc(gpa, io, cfg.plugins_dir, plugin_id, req);
                return;
            } else if (std.mem.startsWith(u8, tail, "state/")) {
                const state_key = tail["state/".len..];
                if (state_key.len > 0) {
                    ctx.db_mutex.lockUncancelable(io);
                    defer ctx.db_mutex.unlock(io);
                    if (req.head.method == .GET) {
                        try plugins_handler.handleGetPluginState(gpa, ctx.db, plugin_id, state_key, req);
                        return;
                    } else if (req.head.method == .PUT) {
                        try plugins_handler.handlePutPluginState(gpa, io, cfg.data_dir, ctx.db, plugin_id, state_key, req);
                        return;
                    }
                }
            }
        }
    }

    // Pipeline
    if (req.head.method == .GET and std.mem.eql(u8, path, "/api/v1/pipeline/providers")) {
        try pipeline_handler.handleListProviders(gpa, io, cfg, req);
        return;
    }
    if (req.head.method == .POST and std.mem.eql(u8, path, "/api/v1/pipeline/validate")) {
        try pipeline_handler.handleValidateChapter(gpa, io, cfg, req);
        return;
    }
    if (req.head.method == .POST and std.mem.eql(u8, path, "/api/v1/pipeline/ingest")) {
        try pipeline_handler.handleIngest(gpa, io, cfg, req);
        return;
    }
    if (req.head.method == .GET and std.mem.eql(u8, path, "/api/v1/pipeline/books")) {
        try pipeline_handler.handleListBooks(gpa, io, cfg, req);
        return;
    }
    if (std.mem.startsWith(u8, path, "/api/v1/pipeline/books/") and req.head.method == .GET) {
        const book_id = path["/api/v1/pipeline/books/".len..];
        try pipeline_handler.handleGetBook(gpa, io, cfg, book_id, req);
        return;
    }
    if (req.head.method == .GET and std.mem.eql(u8, path, "/api/v1/pipeline/jobs")) {
        try pipeline_handler.handleListJobs(gpa, ctx.job_mgr, req);
        return;
    }
    if (req.head.method == .POST and std.mem.eql(u8, path, "/api/v1/pipeline/jobs")) {
        try pipeline_handler.handleStartJob(gpa, ctx.job_mgr, req);
        return;
    }
    if (std.mem.startsWith(u8, path, "/api/v1/pipeline/jobs/")) {
        const rest = path["/api/v1/pipeline/jobs/".len..];
        var segs: [3][]const u8 = undefined;
        const n = splitSegs(rest, &segs);
        if (n == 1 and req.head.method == .GET) {
            try pipeline_handler.handleGetJob(gpa, ctx.job_mgr, segs[0], req);
            return;
        } else if (n == 2 and req.head.method == .POST and std.mem.eql(u8, segs[1], "cancel")) {
            try pipeline_handler.handleCancelJob(gpa, ctx.job_mgr, segs[0], req);
            return;
        } else if (n == 2 and req.head.method == .GET and std.mem.eql(u8, segs[1], "events")) {
            try pipeline_handler.handleStreamJobEvents(gpa, io, ctx.job_mgr, segs[0], req);
            return;
        }
    }

    if (!std.mem.startsWith(u8, path, "/api/") and (req.head.method == .GET or req.head.method == .HEAD)) {
        if (try serveStaticSpa(gpa, io, cfg.frontend_dist_dir, path, req)) return;
    }

    try http_server.sendError(gpa, req, .not_found, "NOT_FOUND", "Endpoint not found", path);
}

fn serveStaticSpa(
    gpa: Allocator,
    io: std.Io,
    dist_dir: []const u8,
    req_path: []const u8,
    req: *std.http.Server.Request,
) !bool {
    if (std.mem.indexOf(u8, req_path, "..") != null) {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_PATH", "Unsafe asset path", null);
        return true;
    }

    const trimmed = std.mem.trimStart(u8, req_path, "/");
    const rel_path = if (trimmed.len == 0) "index.html" else trimmed;

    const full_path = try std.fs.path.join(gpa, &.{ dist_dir, rel_path });
    defer gpa.free(full_path);

    if (std.Io.Dir.cwd().readFileAlloc(io, full_path, gpa, .limited(32 * 1024 * 1024))) |data| {
        defer gpa.free(data);
        const body = if (req.head.method == .HEAD) "" else data;
        try http_server.sendBytesCached(req, .ok, http_server.guessContentType(rel_path), body, http_server.staticCacheControl(rel_path));
        return true;
    } else |_| {}

    // Client-side SPA route fallback for extensionless paths
    const last_slash = std.mem.lastIndexOfScalar(u8, rel_path, '/');
    const basename = if (last_slash) |idx| rel_path[idx + 1 ..] else rel_path;
    if (std.mem.indexOfScalar(u8, basename, '.') == null) {
        const index_path = try std.fs.path.join(gpa, &.{ dist_dir, "index.html" });
        defer gpa.free(index_path);
        if (std.Io.Dir.cwd().readFileAlloc(io, index_path, gpa, .limited(8 * 1024 * 1024))) |html| {
            defer gpa.free(html);
            const body = if (req.head.method == .HEAD) "" else html;
            try http_server.sendBytesCached(req, .ok, "text/html; charset=utf-8", body, http_server.staticCacheControl("index.html"));
            return true;
        } else |_| {}
    }

    return false;
}

fn splitSegs(s: []const u8, out: [][]const u8) usize {
    var count: usize = 0;
    var it = std.mem.splitScalar(u8, s, '/');
    while (it.next()) |seg| {
        if (seg.len == 0) continue;
        if (count >= out.len) return out.len + 1;
        out[count] = seg;
        count += 1;
    }
    return count;
}
