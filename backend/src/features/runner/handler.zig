const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const http_server = @import("../../core/http_server.zig");
const json_util = @import("../../core/json_util.zig");
const sqlite = @import("../../core/sqlite.zig");
const ws_svc = @import("../workspaces/service.zig");
const service = @import("service.zig");

pub fn handleInvoke(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    db: *sqlite.Db,
    db_mutex: *std.Io.Mutex,
    ws_id: []const u8,
    mode: []const u8,
    req: *std.http.Server.Request,
) !void {
    const parts = ws_svc.decodeWorkspaceId(ws_id) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_WORKSPACE_ID", "Invalid workspace_id", null);
        return;
    };

    const ws_dir = ws_svc.ensureWorkspace(gpa, io, cfg.courses_dir, cfg.plugins_dir, cfg.data_dir, parts) catch {
        try http_server.sendError(gpa, req, .not_found, "WORKSPACE_NOT_FOUND", "This lab couldn't be found. Reload the page.", ws_id);
        return;
    };
    defer gpa.free(ws_dir);

    const body = try http_server.readRequestBody(gpa, req, 256 * 1024);
    defer gpa.free(body);

    var profile_opt: ?[]const u8 = null;
    var stdin_str: []const u8 = "";
    var args_slice: []const []const u8 = &.{};

    var parsed_opt: ?std.json.Parsed(std.json.Value) = null;
    defer if (parsed_opt) |*p| p.deinit();
    defer gpa.free(args_slice);

    if (std.mem.trim(u8, body, " \r\n\t").len > 0) {
        parsed_opt = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
            try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
            return;
        };
        const val = parsed_opt.?.value;
        profile_opt = json_util.getObjString(val, "profile");
        stdin_str = json_util.getObjString(val, "stdin") orelse "";
        args_slice = try json_util.cloneStringArray(gpa, val, "args");
    }
    defer for (args_slice) |a| gpa.free(a);

    const result_json = service.executeDirectory(gpa, io, cfg.courses_dir, cfg.plugins_dir, cfg.data_dir, parts, ws_dir, .{
        .mode = mode,
        .profile = profile_opt,
        .args = args_slice,
        .stdin = stdin_str,
    }) catch |err| {
        try http_server.sendError(gpa, req, .bad_gateway, "RUNNER_FAILED", @errorName(err), null);
        return;
    };
    defer gpa.free(result_json);

    if (std.mem.eql(u8, mode, "test")) {
        db_mutex.lockUncancelable(io);
        defer db_mutex.unlock(io);
        service.recordRunInDb(gpa, db, parts, result_json) catch {};
    }

    try http_server.sendJson(req, .ok, result_json);
}
