//! HTTP API for dependencies.
//!
//!   GET    /api/v1/courses/{id}/deps   effective list with status and install options
//!   GET    /api/v1/deps                managed installs and the resolved Python
//!   POST   /api/v1/deps/install        {course_id, id, type?: "archive"|"plugin"} → {job_id} | {ok, message}
//!   GET    /api/v1/deps/jobs/{job}     install progress
//!   DELETE /api/v1/deps/{id}           remove a managed install
//!
//! Install requests name a dependency of a course; the recipe is always looked up on the server
//! from the course and plugin manifests, never taken from the request.
const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const http_server = @import("../../core/http_server.zig");
const json_util = @import("../../core/json_util.zig");
const manifest = @import("../plugins/manifest.zig");
const plugin_rpc = @import("../plugins/rpc_client.zig");
const env_svc = @import("../environments/service.zig");
const spec = @import("spec.zig");
const service = @import("service.zig");
const install = @import("install.zig");
const runtime = @import("runtime.zig");

/// Handles the deps routes. Returns false when `path` is not one of them.
pub fn route(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, req: *std.http.Server.Request, path: []const u8) !bool {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const method = req.head.method;

    if (std.mem.startsWith(u8, path, "/api/v1/courses/") and std.mem.endsWith(u8, path, "/deps") and method == .GET) {
        const course_id = path["/api/v1/courses/".len .. path.len - "/deps".len];
        const body = service.courseDepsJson(a, io, cfg, course_id) catch |err| switch (err) {
            error.InvalidId => {
                try http_server.sendError(gpa, req, .bad_request, "INVALID_COURSE_ID", "Invalid course ID", null);
                return true;
            },
            error.CourseNotFound => {
                try http_server.sendError(gpa, req, .not_found, "COURSE_NOT_FOUND", "Course not found", course_id);
                return true;
            },
            else => {
                try http_server.sendError(gpa, req, .internal_server_error, "DEPS_CHECK_FAILED", @errorName(err), course_id);
                return true;
            },
        };
        try http_server.sendJson(req, .ok, body);
        return true;
    }

    if (!std.mem.startsWith(u8, path, "/api/v1/deps")) return false;
    const rest = path["/api/v1/deps".len..];

    if (rest.len == 0 and method == .GET) {
        try http_server.sendJson(req, .ok, try service.installedJson(a, io));
        return true;
    }
    if (std.mem.eql(u8, rest, "/install") and method == .POST) {
        try handleInstall(gpa, a, io, cfg, req);
        return true;
    }
    if (std.mem.startsWith(u8, rest, "/jobs/") and method == .GET) {
        const id = std.fmt.parseInt(u32, rest["/jobs/".len..], 10) catch 0;
        const job = install.getJob(io, id) orelse {
            try http_server.sendError(gpa, req, .not_found, "JOB_NOT_FOUND", "No such install job", null);
            return true;
        };
        var aw: std.Io.Writer.Allocating = .init(a);
        const w = &aw.writer;
        try w.print("{{\"job_id\":{d},\"id\":", .{job.id});
        try json_util.writeJsonString(w, job.depId());
        try w.print(",\"state\":\"{s}\",\"phase\":\"{s}\",\"received\":{d},\"total\":{d},\"message\":", .{ @tagName(job.state), @tagName(job.phase), job.received, job.total });
        try json_util.writeJsonString(w, job.message());
        try w.writeByte('}');
        try http_server.sendJson(req, .ok, aw.writer.buffered());
        return true;
    }
    if (rest.len > 1 and rest[0] == '/' and method == .DELETE) {
        const dep_id = rest[1..];
        if (!spec.isSafeDepId(dep_id)) {
            try http_server.sendError(gpa, req, .bad_request, "INVALID_DEP_ID", "Invalid dependency id", null);
            return true;
        }
        const removed = try install.remove(a, io, dep_id);
        try http_server.sendJson(req, .ok, if (removed) "{\"ok\":true,\"removed\":true}" else "{\"ok\":true,\"removed\":false}");
        return true;
    }
    return false;
}

fn handleInstall(gpa: Allocator, a: Allocator, io: std.Io, cfg: config_mod.AppConfig, req: *std.http.Server.Request) !void {
    const body = http_server.readRequestBody(a, req, 64 * 1024) catch {
        try http_server.sendError(gpa, req, .bad_request, "BAD_BODY", "Could not read request body", null);
        return;
    };
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, a, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "BAD_JSON", "Body must be JSON", null);
        return;
    };
    const course_id = json_util.getObjString(parsed, "course_id") orelse "";
    const dep_id = json_util.getObjString(parsed, "id") orelse "";
    const kind = json_util.getObjString(parsed, "type") orelse "archive";

    const cr = service.courseRequirements(a, io, cfg, course_id) catch |err| {
        try http_server.sendError(gpa, req, .bad_request, "COURSE_NOT_FOUND", @errorName(err), course_id);
        return;
    };
    const reqs = cr.items;
    var found: ?spec.Requirement = null;
    for (reqs) |r| if (std.mem.eql(u8, r.id, dep_id)) {
        found = r;
    };
    const dep = found orelse {
        try http_server.sendError(gpa, req, .not_found, "DEP_NOT_FOUND", "This course does not need that dependency", dep_id);
        return;
    };

    if (std.mem.eql(u8, kind, "archive")) {
        const recipe = dep.archive() orelse {
            try http_server.sendError(gpa, req, .bad_request, "NO_DOWNLOAD", "No download is available for this platform", spec.platform_key);
            return;
        };
        const job_id = install.start(gpa, io, dep.id, recipe.archive.version, recipe.archive.target.?, &.{}) catch |err| {
            try http_server.sendError(gpa, req, .internal_server_error, "INSTALL_FAILED", @errorName(err), dep_id);
            return;
        };
        const out = try std.fmt.allocPrint(a, "{{\"job_id\":{d}}}", .{job_id});
        try http_server.sendJson(req, .accepted, out);
        return;
    }

    if (std.mem.eql(u8, kind, "plugin")) {
        var plugin_id: ?[]const u8 = null;
        for (dep.install) |r| if (r == .plugin) {
            plugin_id = r.plugin.plugin;
            break;
        };
        const pid = plugin_id orelse {
            try http_server.sendError(gpa, req, .bad_request, "NO_PLUGIN_RECIPE", "No plugin installer for this dependency", dep_id);
            return;
        };
        if (!env_svc.isSafeId(pid)) {
            try http_server.sendError(gpa, req, .bad_request, "INVALID_PLUGIN", "Invalid plugin id", pid);
            return;
        }
        const dir = try std.fs.path.join(a, &.{ cfg.plugins_dir, pid });
        const plug = manifest.PluginManifest.loadFromFile(a, io, dir) catch {
            try http_server.sendError(gpa, req, .not_found, "PLUGIN_NOT_FOUND", "The plugin that installs this is not installed", pid);
            return;
        };
        // The plugin installs into its own folder under <data>/deps; whatever bin folders and
        // environment variables it reports are then applied to every plugin process.
        const deps_dir = try runtime.depsDirAlloc(a);
        const dir_name = try std.fmt.allocPrint(a, "{s}-plugin", .{dep.id});
        const install_dir = try std.fs.path.join(a, &.{ deps_dir, dir_name });
        try std.Io.Dir.cwd().createDirPath(io, install_dir);

        var params: std.Io.Writer.Allocating = .init(a);
        try params.writer.writeAll("{\"id\":");
        try json_util.writeJsonString(&params.writer, dep.id);
        try params.writer.print(",\"platform\":\"{s}\",\"min_version\":", .{spec.platform_key});
        try json_util.writeJsonString(&params.writer, dep.min_version);
        try params.writer.writeAll(",\"install_dir\":");
        try json_util.writeJsonString(&params.writer, install_dir);
        try params.writer.writeByte('}');
        const raw = plugin_rpc.callRaw(a, io, plug, "deps/install", params.writer.buffered()) catch |err| {
            try http_server.sendError(gpa, req, .bad_gateway, "PLUGIN_INSTALL_FAILED", @errorName(err), pid);
            return;
        };
        const resp = std.json.parseFromSliceLeaky(std.json.Value, a, raw, .{}) catch .null;
        const result = if (resp == .object) resp.object.get("result") orelse .null else .null;
        const ok = json_util.getObjBool(result, "ok") orelse false;
        const msg = json_util.getObjString(result, "message") orelse if (ok) "Installed" else "The plugin could not install it";

        var bins: std.ArrayList([]const u8) = .empty;
        if (result == .object) if (json_util.getObjArray(result, "bin")) |arr| for (arr) |b| {
            if (b == .string and spec.isSafeRelPath(b.string)) try bins.append(a, b.string);
        };
        const env_vars = try runtime.parseEnvObject(a, if (result == .object) result.object.get("env") else null);
        {
            runtime.lock(io);
            defer runtime.unlock(io);
            const list = try runtime.loadInstalled(a, io);
            var next: std.ArrayList(runtime.Installed) = .empty;
            for (list) |d| if (!std.mem.eql(u8, d.id, dep.id)) try next.append(a, d);
            if (ok and (bins.items.len > 0 or env_vars.len > 0)) {
                const version = json_util.getObjString(result, "version") orelse "plugin";
                try next.append(a, .{ .id = dep.id, .version = version, .dir = dir_name, .bin = bins.items, .env = env_vars });
            } else {
                // Failed: drop partial files. Succeeded elsewhere: remove the folder if unused.
                if (!ok) std.Io.Dir.cwd().deleteTree(io, install_dir) catch {} else std.Io.Dir.cwd().deleteDir(io, install_dir) catch {};
            }
            try runtime.saveInstalled(a, io, next.items);
            runtime.invalidate();
        }

        var aw: std.Io.Writer.Allocating = .init(a);
        try aw.writer.print("{{\"ok\":{},\"message\":", .{ok});
        try json_util.writeJsonString(&aw.writer, msg);
        try aw.writer.writeByte('}');
        try http_server.sendJson(req, if (ok) .ok else .bad_gateway, aw.writer.buffered());
        return;
    }

    try http_server.sendError(gpa, req, .bad_request, "MANUAL_INSTALL", "Package-manager and manual installs are done by you; run the command shown, then check again", dep_id);
}
