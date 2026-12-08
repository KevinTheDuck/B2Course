//! HTTP API for dependencies.
//!
//!   GET    /api/v1/courses/{id}/deps   effective list with status and install options
//!   GET    /api/v1/deps                managed installs and the resolved Python
//!   POST   /api/v1/deps/install        {course_id, id} → {job_id}
//!   GET    /api/v1/deps/jobs/{job}     install progress
//!   DELETE /api/v1/deps/{id}           remove a managed install
//!   GET    /api/v1/courses/{id}/setup  what setting up would do (steps, download size)
//!   POST   /api/v1/courses/{id}/setup  set up everything the course needs → {job_id}
//!   GET    /api/v1/setup/jobs/{job}    that job's steps and combined progress
//!
//! Install requests name a dependency of a course; what gets downloaded is always looked up on the
//! server from the catalog and the course and plugin manifests, never taken from the request.
const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const http_server = @import("../../core/http_server.zig");
const json_util = @import("../../core/json_util.zig");
const spec = @import("spec.zig");
const service = @import("service.zig");
const install = @import("install.zig");
const setup = @import("setup.zig");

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

    if (std.mem.startsWith(u8, path, "/api/v1/courses/") and std.mem.endsWith(u8, path, "/setup") and method == .POST) {
        const course_id = path["/api/v1/courses/".len .. path.len - "/setup".len];
        const job_id = setup.start(gpa, io, cfg, course_id) catch |err| {
            switch (err) {
                error.InvalidId => try http_server.sendError(gpa, req, .bad_request, "INVALID_COURSE_ID", "Invalid course ID", null),
                error.CourseNotFound, error.FileNotFound => try http_server.sendError(gpa, req, .not_found, "COURSE_NOT_FOUND", "Course not found", course_id),
                else => try http_server.sendError(gpa, req, .internal_server_error, "SETUP_FAILED", @errorName(err), course_id),
            }
            return true;
        };
        try http_server.sendJson(req, .accepted, try std.fmt.allocPrint(a, "{{\"job_id\":{d}}}", .{job_id}));
        return true;
    }
    if (std.mem.startsWith(u8, path, "/api/v1/courses/") and std.mem.endsWith(u8, path, "/setup") and method == .GET) {
        const course_id = path["/api/v1/courses/".len .. path.len - "/setup".len];
        const body = setup.planJson(a, io, cfg, course_id) catch |err| {
            switch (err) {
                error.InvalidId => try http_server.sendError(gpa, req, .bad_request, "INVALID_COURSE_ID", "Invalid course ID", null),
                error.CourseNotFound => try http_server.sendError(gpa, req, .not_found, "COURSE_NOT_FOUND", "Course not found", course_id),
                else => try http_server.sendError(gpa, req, .internal_server_error, "SETUP_PLAN_FAILED", @errorName(err), course_id),
            }
            return true;
        };
        try http_server.sendJson(req, .ok, body);
        return true;
    }
    if (std.mem.startsWith(u8, path, "/api/v1/setup/jobs/") and method == .GET) {
        const id = std.fmt.parseInt(u32, path["/api/v1/setup/jobs/".len..], 10) catch 0;
        const body = (try setup.jobJson(a, io, id)) orelse {
            try http_server.sendError(gpa, req, .not_found, "JOB_NOT_FOUND", "No such setup job", null);
            return true;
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

    if (!std.mem.eql(u8, kind, "archive")) {
        try http_server.sendError(gpa, req, .bad_request, "MANUAL_INSTALL", "This one is installed by you from its download page; check again afterwards", dep_id);
        return;
    }
    const tool = dep.tool orelse {
        try http_server.sendError(gpa, req, .bad_request, "NO_DOWNLOAD", "This dependency is not in the B2Course tool catalog", dep_id);
        return;
    };
    const file = tool.file orelse {
        try http_server.sendError(gpa, req, .bad_request, "NO_DOWNLOAD", "No download is available for this platform", spec.platform_key);
        return;
    };
    const job_id = install.start(gpa, io, tool.id, tool.version, file, tool.env) catch |err| {
        try http_server.sendError(gpa, req, .internal_server_error, "INSTALL_FAILED", @errorName(err), dep_id);
        return;
    };
    const out = try std.fmt.allocPrint(a, "{{\"job_id\":{d}}}", .{job_id});
    try http_server.sendJson(req, .accepted, out);
}
