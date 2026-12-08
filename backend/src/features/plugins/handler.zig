const std = @import("std");
const Allocator = std.mem.Allocator;
const http_server = @import("../../core/http_server.zig");
const json_util = @import("../../core/json_util.zig");
const sqlite = @import("../../core/sqlite.zig");
const progress_repo = @import("../progress/repository.zig");
const registry = @import("registry.zig");
const rpc_client = @import("rpc_client.zig");

pub fn handleListPlugins(
    gpa: Allocator,
    io: std.Io,
    plugins_dir: []const u8,
    req: *std.http.Server.Request,
) !void {
    var reg = try registry.PluginRegistry.load(gpa, io, plugins_dir);
    defer reg.deinit(gpa);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"plugins\":[");
    for (reg.plugins, 0..) |p, i| {
        if (i > 0) try w.writeByte(',');
        try p.writeSummaryJson(w);
    }
    try w.writeAll("]}");
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handlePluginAsset(
    gpa: Allocator,
    io: std.Io,
    plugins_dir: []const u8,
    plugin_id: []const u8,
    asset_path: []const u8,
    req: *std.http.Server.Request,
) !void {
    if (std.mem.indexOf(u8, asset_path, "..") != null or std.fs.path.isAbsolute(asset_path)) {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_PATH", "Unsafe asset path", null);
        return;
    }

    var reg = try registry.PluginRegistry.load(gpa, io, plugins_dir);
    defer reg.deinit(gpa);
    const p = reg.findById(plugin_id) orelse {
        try http_server.sendError(gpa, req, .not_found, "PLUGIN_NOT_FOUND", "Plugin not found", plugin_id);
        return;
    };

    const full_path = try std.fs.path.join(gpa, &.{ p.dir_path, asset_path });
    defer gpa.free(full_path);

    const data = std.Io.Dir.cwd().readFileAlloc(io, full_path, gpa, .limited(4 * 1024 * 1024)) catch {
        try http_server.sendError(gpa, req, .not_found, "ASSET_NOT_FOUND", "Plugin asset not found", asset_path);
        return;
    };
    defer gpa.free(data);

    try http_server.sendBytes(req, .ok, http_server.guessContentType(asset_path), data, null);
}

pub fn handlePluginRpc(
    gpa: Allocator,
    io: std.Io,
    plugins_dir: []const u8,
    plugin_id: []const u8,
    req: *std.http.Server.Request,
) !void {
    var reg = try registry.PluginRegistry.load(gpa, io, plugins_dir);
    defer reg.deinit(gpa);
    const p = reg.findById(plugin_id) orelse {
        try http_server.sendError(gpa, req, .not_found, "PLUGIN_NOT_FOUND", "Plugin not found", plugin_id);
        return;
    };

    const body = try http_server.readRequestBody(gpa, req, 1024 * 1024);
    defer gpa.free(body);

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Invalid JSON request body", null);
        return;
    };
    defer parsed.deinit();

    const method = json_util.getObjString(parsed.value, "method") orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_METHOD", "Missing JSON-RPC method", null);
        return;
    };

    var params_aw: std.Io.Writer.Allocating = .init(gpa);
    defer params_aw.deinit();
    if (parsed.value.object.get("params")) |pv| {
        var jw: std.json.Stringify = .{ .writer = &params_aw.writer };
        try jw.write(pv);
    } else {
        try params_aw.writer.writeAll("{}");
    }

    const raw_resp = rpc_client.callRaw(gpa, io, p, method, params_aw.writer.buffered()) catch |err| {
        try http_server.sendError(gpa, req, .bad_gateway, "PLUGIN_RPC_FAILED", @errorName(err), null);
        return;
    };
    defer gpa.free(raw_resp);

    var rpc_parsed = std.json.parseFromSlice(std.json.Value, gpa, raw_resp, .{}) catch {
        try http_server.sendError(gpa, req, .bad_gateway, "PLUGIN_RPC_INVALID", "The plugin gave a reply B2Course couldn't read.", null);
        return;
    };
    defer rpc_parsed.deinit();

    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    const w = &out_aw.writer;
    if (rpc_parsed.value.object.get("error")) |err_val| {
        try w.writeAll("{\"ok\":false,\"error\":");
        var jw: std.json.Stringify = .{ .writer = w };
        try jw.write(err_val);
        try w.writeByte('}');
    } else if (rpc_parsed.value.object.get("result")) |res_val| {
        try w.writeAll("{\"ok\":true,\"result\":");
        var jw: std.json.Stringify = .{ .writer = w };
        try jw.write(res_val);
        try w.writeByte('}');
    } else {
        try w.writeAll("{\"ok\":true,\"result\":{}}");
    }

    try http_server.sendJson(req, .ok, out_aw.writer.buffered());
}

pub fn handleGetPluginState(
    gpa: Allocator,
    db: *sqlite.Db,
    plugin_id: []const u8,
    state_key: []const u8,
    req: *std.http.Server.Request,
) !void {
    const val_opt = try progress_repo.getPluginStateJson(gpa, db, plugin_id, state_key);
    defer if (val_opt) |v| gpa.free(v);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"plugin_id\":");
    try json_util.writeJsonString(w, plugin_id);
    try w.writeAll(",\"key\":");
    try json_util.writeJsonString(w, state_key);
    try w.writeAll(",\"value\":");
    if (val_opt) |v| {
        if (v.len > 0) {
            try w.writeAll(v);
        } else {
            try w.writeAll("null");
        }
    } else {
        try w.writeAll("null");
    }
    try w.writeByte('}');
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handlePutPluginState(
    gpa: Allocator,
    io: std.Io,
    data_dir: []const u8,
    db: *sqlite.Db,
    plugin_id: []const u8,
    state_key: []const u8,
    req: *std.http.Server.Request,
) !void {
    const body = try http_server.readRequestBody(gpa, req, 1024 * 1024);
    defer gpa.free(body);

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return;
    };
    defer parsed.deinit();

    const value_val = if (parsed.value == .object) (parsed.value.object.get("value") orelse .null) else parsed.value;
    var val_aw: std.Io.Writer.Allocating = .init(gpa);
    defer val_aw.deinit();
    var jw: std.json.Stringify = .{ .writer = &val_aw.writer };
    try jw.write(value_val);

    try progress_repo.upsertPluginState(db, plugin_id, state_key, val_aw.writer.buffered());
    if (std.mem.eql(u8, plugin_id, "_host") and std.mem.eql(u8, state_key, "disabled_plugins")) {
        @import("enabled.zig").writeMirror(gpa, io, data_dir, val_aw.writer.buffered());
    }

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"plugin_id\":");
    try json_util.writeJsonString(w, plugin_id);
    try w.writeAll(",\"key\":");
    try json_util.writeJsonString(w, state_key);
    try w.writeAll(",\"value\":");
    try w.writeAll(val_aw.writer.buffered());
    try w.writeByte('}');
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}
