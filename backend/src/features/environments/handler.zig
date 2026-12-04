const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const http_server = @import("../../core/http_server.zig");
const json_util = @import("../../core/json_util.zig");
const service = @import("service.zig");

pub fn handleGetEnvironment(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    course_id: []const u8,
    req: *std.http.Server.Request,
) !void {
    const json = service.checkCourseEnvironmentJsonAlloc(gpa, io, cfg, course_id) catch |err| switch (err) {
        error.InvalidId => {
            try http_server.sendError(gpa, req, .bad_request, "INVALID_COURSE_ID", "Invalid course ID", null);
            return;
        },
        error.CourseNotFound => {
            try http_server.sendError(gpa, req, .not_found, "COURSE_NOT_FOUND", "Course not found", course_id);
            return;
        },
        else => {
            try http_server.sendError(gpa, req, .internal_server_error, "ENV_CHECK_FAILED", @errorName(err), course_id);
            return;
        },
    };
    defer gpa.free(json);
    try http_server.sendJson(req, .ok, json);
}

pub fn handleSetupEnvironment(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    course_id: []const u8,
    req: *std.http.Server.Request,
) !void {
    const json = service.setupCourseEnvironmentJsonAlloc(gpa, io, cfg, course_id) catch |err| switch (err) {
        error.InvalidId => {
            try http_server.sendError(gpa, req, .bad_request, "INVALID_COURSE_ID", "Invalid course ID", null);
            return;
        },
        error.CourseNotFound => {
            try http_server.sendError(gpa, req, .not_found, "COURSE_NOT_FOUND", "Course not found", course_id);
            return;
        },
        else => {
            try http_server.sendError(gpa, req, .bad_gateway, "ENV_SETUP_FAILED", @errorName(err), course_id);
            return;
        },
    };
    defer gpa.free(json);
    try http_server.sendJson(req, .ok, json);
}

pub fn handleCleanupEnvironment(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    course_id: []const u8,
    req: *std.http.Server.Request,
) !void {
    const body = try http_server.readRequestBody(gpa, req, 64 * 1024);
    defer gpa.free(body);

    var include_workspaces = false;
    if (std.mem.trim(u8, body, " \r\n\t").len > 0) {
        var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
            try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
            return;
        };
        defer parsed.deinit();
        include_workspaces = json_util.getObjBool(parsed.value, "include_workspaces") orelse false;
    }

    const json = service.cleanupCourseEnvironmentJsonAlloc(gpa, io, cfg, course_id, include_workspaces) catch |err| switch (err) {
        error.InvalidId => {
            try http_server.sendError(gpa, req, .bad_request, "INVALID_COURSE_ID", "Invalid course ID", null);
            return;
        },
        else => {
            try http_server.sendError(gpa, req, .internal_server_error, "ENV_CLEANUP_FAILED", @errorName(err), course_id);
            return;
        },
    };
    defer gpa.free(json);
    try http_server.sendJson(req, .ok, json);
}
