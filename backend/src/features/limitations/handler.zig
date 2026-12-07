//! GET  /api/v1/limitations[?all=1]           reported limitations, newest first
//! POST /api/v1/limitations/{id}/dismiss      hide one until it is reported again
const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const http_server = @import("../../core/http_server.zig");
const store = @import("store.zig");

pub fn route(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, req: *std.http.Server.Request, path: []const u8, query: []const u8) !bool {
    const prefix = "/api/v1/limitations";
    if (!std.mem.startsWith(u8, path, prefix)) return false;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const rest = path[prefix.len..];

    if (rest.len == 0 and req.head.method == .GET) {
        const all = (try http_server.getQueryParam(a, query, "all")) != null;
        try http_server.sendJson(req, .ok, try store.listJson(a, io, cfg.data_dir, all));
        return true;
    }
    if (req.head.method == .POST and std.mem.startsWith(u8, rest, "/") and std.mem.endsWith(u8, rest, "/dismiss")) {
        const id = rest[1 .. rest.len - "/dismiss".len];
        if (id.len == 0 or id.len > 64) {
            try http_server.sendError(gpa, req, .bad_request, "INVALID_ID", "Invalid id", null);
            return true;
        }
        const ok = try store.dismiss(a, io, cfg.data_dir, id);
        if (!ok) {
            try http_server.sendError(gpa, req, .not_found, "NOT_FOUND", "No such limitation", id);
            return true;
        }
        try http_server.sendJson(req, .ok, "{\"ok\":true}");
        return true;
    }
    return false;
}
