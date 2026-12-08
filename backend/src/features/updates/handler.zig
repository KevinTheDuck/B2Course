//! HTTP API for updates.
//!
//!   GET  /api/v1/updates/app[?refresh=1]      newest release vs this build, and what can be done
//!   POST /api/v1/updates/app/install          portable copies: download and install it → {job_id}
//!   GET  /api/v1/updates/app/jobs/{job}       that job's progress
//!   POST /api/v1/updates/app/restart          restart into the installed update (same port)
//!   GET  /api/v1/updates/courses[?refresh=1]  every Git course: up to date, or what's new
//!   POST /api/v1/courses/{id}/update          {access_token?} (in courses/handler.zig)
const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const http_server = @import("../../core/http_server.zig");
const json_util = @import("../../core/json_util.zig");
const install = @import("../deps/install.zig");
const app = @import("app.zig");
const course_updates = @import("courses.zig");

/// Handles the update routes. Returns false when `path` is not one of them.
pub fn route(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, req: *std.http.Server.Request, path: []const u8, query: []const u8, version: []const u8) !bool {
    if (!std.mem.startsWith(u8, path, "/api/v1/updates/")) return false;
    const rest = path["/api/v1/updates/".len..];
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const method = req.head.method;
    const refresh = blk: {
        const v = (try http_server.getQueryParam(a, query, "refresh")) orelse break :blk false;
        break :blk std.mem.eql(u8, v, "1") or std.mem.eql(u8, v, "true");
    };

    if (std.mem.eql(u8, rest, "app") and method == .GET) {
        try http_server.sendJson(req, .ok, try app.statusJson(a, io, version, refresh));
        return true;
    }
    if (std.mem.eql(u8, rest, "app/install") and method == .POST) {
        const id = app.startInstall(gpa, io, version) catch |e| {
            const err: anyerror = e;
            const msg: []const u8 = switch (err) {
                error.NotPortable => "Download the new version to update.",
                error.NotWritable => "B2Course can't update itself in this folder. Download the new version instead.",
                error.UnsupportedPlatform => "There's no download for this computer.",
                error.NoUpdate => "You already have the newest version.",
                error.AlreadyInstalled => "The update is ready. Restart B2Course to finish.",
                else => @errorName(err),
            };
            try http_server.sendError(gpa, req, .conflict, "UPDATE_UNAVAILABLE", msg, null);
            return true;
        };
        try http_server.sendJson(req, .accepted, try std.fmt.allocPrint(a, "{{\"job_id\":{d}}}", .{id}));
        return true;
    }
    if (std.mem.startsWith(u8, rest, "app/jobs/") and method == .GET) {
        const id = std.fmt.parseInt(u32, rest["app/jobs/".len..], 10) catch 0;
        const job = install.getJob(io, id) orelse {
            try http_server.sendError(gpa, req, .not_found, "JOB_NOT_FOUND", "No such update job", null);
            return true;
        };
        var aw: std.Io.Writer.Allocating = .init(a);
        const w = &aw.writer;
        try w.print("{{\"job_id\":{d},\"state\":\"{s}\",\"phase\":\"{s}\",\"received\":{d},\"total\":{d},\"message\":", .{ job.id, @tagName(job.state), @tagName(job.phase), job.received, job.total });
        try json_util.writeJsonString(w, job.message());
        try w.writeByte('}');
        try http_server.sendJson(req, .ok, aw.writer.buffered());
        return true;
    }
    if (std.mem.eql(u8, rest, "app/restart") and method == .POST) {
        if (!app.pendingRestart(io)) {
            try http_server.sendError(gpa, req, .conflict, "NOTHING_TO_RESTART", "There's no update to finish.", null);
            return true;
        }
        try app.restartSoon(gpa, io, cfg.port);
        try http_server.sendJson(req, .accepted, "{\"ok\":true}");
        return true;
    }
    if (std.mem.eql(u8, rest, "courses") and method == .GET) {
        try http_server.sendJson(req, .ok, try course_updates.checkAllJson(gpa, a, io, cfg.courses_dir, refresh));
        return true;
    }
    return false;
}
