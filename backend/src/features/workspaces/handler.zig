const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const http_server = @import("../../core/http_server.zig");
const json_util = @import("../../core/json_util.zig");
const service = @import("service.zig");
const course_svc = @import("../courses/service.zig");
const plugin_registry = @import("../plugins/registry.zig");
const plugin_rpc = @import("../plugins/rpc_client.zig");

pub fn handleEnsureWorkspace(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, req: *std.http.Server.Request) !void {
    const body = try http_server.readRequestBody(gpa, req, 128 * 1024);
    defer gpa.free(body);

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Invalid JSON", null);
        return;
    };
    defer parsed.deinit();

    const course_id = json_util.getObjString(parsed.value, "course_id") orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_COURSE_ID", "Missing course_id", null);
        return;
    };
    const chapter_id = json_util.getObjString(parsed.value, "chapter_id") orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_CHAPTER_ID", "Missing chapter_id", null);
        return;
    };
    const exercise_id = json_util.getObjString(parsed.value, "exercise_id") orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_EXERCISE_ID", "Missing exercise_id", null);
        return;
    };

    const ws_id = service.encodeWorkspaceId(gpa, course_id, chapter_id, exercise_id) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_ID", "Invalid course/chapter/exercise ID", null);
        return;
    };
    defer gpa.free(ws_id);

    const parts: service.WorkspaceParts = .{
        .course_id = course_id,
        .chapter_id = chapter_id,
        .exercise_id = exercise_id,
    };

    const ws_dir = service.ensureWorkspace(gpa, io, cfg.courses_dir, cfg.plugins_dir, cfg.data_dir, parts) catch |err| {
        try http_server.sendError(gpa, req, .not_found, "WORKSPACE_INIT_FAILED", @errorName(err), null);
        return;
    };
    defer gpa.free(ws_dir);

    try sendWorkspaceResponse(gpa, io, req, ws_id, ws_dir, parts);
}

fn sendWorkspaceResponse(
    gpa: Allocator,
    io: std.Io,
    req: *std.http.Server.Request,
    ws_id: []const u8,
    ws_dir: []const u8,
    parts: service.WorkspaceParts,
) !void {
    const files = try service.listFiles(gpa, io, ws_dir);
    defer {
        for (files) |*f| f.deinit(gpa);
        gpa.free(files);
    }

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"workspace_id\":");
    try json_util.writeJsonString(w, ws_id);
    try w.writeAll(",\"disk_path\":");
    try json_util.writeJsonString(w, ws_dir);
    try w.writeAll(",\"course_id\":");
    try json_util.writeJsonString(w, parts.course_id);
    try w.writeAll(",\"chapter_id\":");
    try json_util.writeJsonString(w, parts.chapter_id);
    try w.writeAll(",\"exercise_id\":");
    try json_util.writeJsonString(w, parts.exercise_id);
    try w.writeAll(",\"files\":[");
    for (files, 0..) |f, i| {
        if (i > 0) try w.writeByte(',');
        try f.writeJson(w);
    }
    try w.writeAll("]}");

    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handleListFiles(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, ws_id: []const u8, req: *std.http.Server.Request) !void {
    const parts = service.decodeWorkspaceId(ws_id) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_WORKSPACE_ID", "Invalid workspace_id", null);
        return;
    };
    const ws_dir = try service.getWorkspaceDir(gpa, cfg.data_dir, parts);
    defer gpa.free(ws_dir);

    const files = service.listFiles(gpa, io, ws_dir) catch {
        try http_server.sendError(gpa, req, .not_found, "WORKSPACE_NOT_FOUND", "This lab couldn't be found. Reload the page.", ws_id);
        return;
    };
    defer {
        for (files) |*f| f.deinit(gpa);
        gpa.free(files);
    }

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"workspace_id\":");
    try json_util.writeJsonString(w, ws_id);
    try w.writeAll(",\"files\":[");
    for (files, 0..) |f, i| {
        if (i > 0) try w.writeByte(',');
        try f.writeJson(w);
    }
    try w.writeAll("]}");
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handleReadFile(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, ws_id: []const u8, query: []const u8, req: *std.http.Server.Request) !void {
    const parts = service.decodeWorkspaceId(ws_id) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_WORKSPACE_ID", "Invalid workspace_id", null);
        return;
    };
    const rel_path = (try http_server.getQueryParam(gpa, query, "path")) orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_PATH", "Missing query param 'path'", null);
        return;
    };
    defer gpa.free(rel_path);

    service.sanitizeRelPath(rel_path) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_PATH", "Unsafe relative path", rel_path);
        return;
    };

    const ws_dir = try service.getWorkspaceDir(gpa, cfg.data_dir, parts);
    defer gpa.free(ws_dir);
    const full_path = try std.fs.path.join(gpa, &.{ ws_dir, rel_path });
    defer gpa.free(full_path);

    const content = std.Io.Dir.cwd().readFileAlloc(io, full_path, gpa, .limited(8 * 1024 * 1024)) catch {
        try http_server.sendError(gpa, req, .not_found, "FILE_NOT_FOUND", "File not found", rel_path);
        return;
    };
    defer gpa.free(content);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"path\":");
    try json_util.writeJsonString(w, rel_path);
    try w.writeAll(",\"content\":");
    try json_util.writeJsonString(w, content);
    try w.print(",\"size\":{d}}}", .{content.len});
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handleWriteFile(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, ws_id: []const u8, req: *std.http.Server.Request) !void {
    const parts = service.decodeWorkspaceId(ws_id) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_WORKSPACE_ID", "Invalid workspace_id", null);
        return;
    };
    const body = try http_server.readRequestBody(gpa, req, 8 * 1024 * 1024);
    defer gpa.free(body);

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return;
    };
    defer parsed.deinit();

    const rel_path = json_util.getObjString(parsed.value, "path") orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_PATH", "Missing path", null);
        return;
    };
    const content = json_util.getObjString(parsed.value, "content") orelse "";

    service.sanitizeRelPath(rel_path) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_PATH", "Unsafe relative path", rel_path);
        return;
    };

    const ws_dir = try service.getWorkspaceDir(gpa, cfg.data_dir, parts);
    defer gpa.free(ws_dir);
    const full_path = try std.fs.path.join(gpa, &.{ ws_dir, rel_path });
    defer gpa.free(full_path);

    if (std.fs.path.dirname(full_path)) |parent| {
        try std.Io.Dir.cwd().createDirPath(io, parent);
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = full_path, .data = content });

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"path\":");
    try json_util.writeJsonString(w, rel_path);
    try w.writeAll(",\"content\":");
    try json_util.writeJsonString(w, content);
    try w.print(",\"size\":{d}}}", .{content.len});
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handleDeleteFile(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, ws_id: []const u8, query: []const u8, req: *std.http.Server.Request) !void {
    const parts = service.decodeWorkspaceId(ws_id) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_WORKSPACE_ID", "Invalid workspace_id", null);
        return;
    };
    const rel_path = (try http_server.getQueryParam(gpa, query, "path")) orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_PATH", "Missing path", null);
        return;
    };
    defer gpa.free(rel_path);

    service.sanitizeRelPath(rel_path) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_PATH", "Unsafe path", rel_path);
        return;
    };

    const ws_dir = try service.getWorkspaceDir(gpa, cfg.data_dir, parts);
    defer gpa.free(ws_dir);
    const full_path = try std.fs.path.join(gpa, &.{ ws_dir, rel_path });
    defer gpa.free(full_path);

    std.Io.Dir.cwd().deleteFile(io, full_path) catch {
        std.Io.Dir.cwd().deleteTree(io, full_path) catch {
            try http_server.sendError(gpa, req, .not_found, "DELETE_FAILED", "That file doesn't exist anymore.", rel_path);
            return;
        };
    };

    try http_server.sendJson(req, .ok, "{\"ok\":true}");
}

pub fn handleMkdir(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, ws_id: []const u8, req: *std.http.Server.Request) !void {
    const parts = service.decodeWorkspaceId(ws_id) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_WORKSPACE_ID", "Invalid workspace_id", null);
        return;
    };
    const body = try http_server.readRequestBody(gpa, req, 64 * 1024);
    defer gpa.free(body);

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return;
    };
    defer parsed.deinit();

    const rel_path = json_util.getObjString(parsed.value, "path") orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_PATH", "Missing path", null);
        return;
    };
    service.sanitizeRelPath(rel_path) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_PATH", "Unsafe path", rel_path);
        return;
    };

    const ws_dir = try service.getWorkspaceDir(gpa, cfg.data_dir, parts);
    defer gpa.free(ws_dir);
    const full_path = try std.fs.path.join(gpa, &.{ ws_dir, rel_path });
    defer gpa.free(full_path);

    try std.Io.Dir.cwd().createDirPath(io, full_path);
    try http_server.sendJson(req, .ok, "{\"ok\":true}");
}

pub fn handleRename(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, ws_id: []const u8, req: *std.http.Server.Request) !void {
    const parts = service.decodeWorkspaceId(ws_id) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_WORKSPACE_ID", "Invalid workspace_id", null);
        return;
    };
    const body = try http_server.readRequestBody(gpa, req, 64 * 1024);
    defer gpa.free(body);

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return;
    };
    defer parsed.deinit();

    const from_path = json_util.getObjString(parsed.value, "from_path") orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_FROM_PATH", "Missing from_path", null);
        return;
    };
    const to_path = json_util.getObjString(parsed.value, "to_path") orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_TO_PATH", "Missing to_path", null);
        return;
    };

    service.sanitizeRelPath(from_path) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_PATH", "Unsafe from_path", from_path);
        return;
    };
    service.sanitizeRelPath(to_path) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_PATH", "Unsafe to_path", to_path);
        return;
    };

    const ws_dir = try service.getWorkspaceDir(gpa, cfg.data_dir, parts);
    defer gpa.free(ws_dir);
    const full_from = try std.fs.path.join(gpa, &.{ ws_dir, from_path });
    defer gpa.free(full_from);
    const full_to = try std.fs.path.join(gpa, &.{ ws_dir, to_path });
    defer gpa.free(full_to);

    if (std.fs.path.dirname(full_to)) |parent| {
        try std.Io.Dir.cwd().createDirPath(io, parent);
    }
    std.Io.Dir.rename(std.Io.Dir.cwd(), full_from, std.Io.Dir.cwd(), full_to, io) catch |err| {
        try http_server.sendError(gpa, req, .bad_request, "RENAME_FAILED", @errorName(err), null);
        return;
    };

    try http_server.sendJson(req, .ok, "{\"ok\":true}");
}

pub fn handleReset(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, ws_id: []const u8, req: *std.http.Server.Request) !void {
    const parts = service.decodeWorkspaceId(ws_id) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_WORKSPACE_ID", "Invalid workspace_id", null);
        return;
    };
    const ws_dir = service.resetWorkspace(gpa, io, cfg.courses_dir, cfg.plugins_dir, cfg.data_dir, parts) catch |err| {
        try http_server.sendError(gpa, req, .bad_request, "RESET_FAILED", @errorName(err), null);
        return;
    };
    defer gpa.free(ws_dir);
    try sendWorkspaceResponse(gpa, io, req, ws_id, ws_dir, parts);
}

pub fn writeSnapshotEvent(w: *std.Io.Writer, ws_id: []const u8, ws_dir: []const u8) !void {
    try w.writeAll("event: snapshot\ndata: {\"workspace_id\":");
    try json_util.writeJsonString(w, ws_id);
    try w.writeAll(",\"disk_path\":");
    try json_util.writeJsonString(w, ws_dir);
    try w.writeAll("}\n\n");
}

pub fn handleEvents(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, ws_id: []const u8, req: *std.http.Server.Request) !void {
    const parts = service.decodeWorkspaceId(ws_id) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_WORKSPACE_ID", "Invalid workspace_id", null);
        return;
    };
    const ws_dir = try service.getWorkspaceDir(gpa, cfg.data_dir, parts);
    defer gpa.free(ws_dir);

    var sbuf: [4096]u8 = undefined;
    const headers = [_]std.http.Header{
        .{ .name = "content-type", .value = "text/event-stream" },
        .{ .name = "cache-control", .value = "no-cache" },
        .{ .name = "access-control-allow-origin", .value = "*" },
    };
    var bw = try req.respondStreaming(&sbuf, .{
        .respond_options = .{ .status = .ok, .extra_headers = &headers },
    });
    try writeSnapshotEvent(&bw.writer, ws_id, ws_dir);
    try http_server.flushStream(&bw);

    var prev_sig: u64 = computeWorkspaceSig(gpa, io, ws_dir) catch 0;
    var ticks: usize = 0;
    while (ticks < 30) : (ticks += 1) {
        try io.sleep(std.Io.Duration.fromMilliseconds(1000), .awake);
        const cur_sig = computeWorkspaceSig(gpa, io, ws_dir) catch 0;
        if (cur_sig != prev_sig) {
            prev_sig = cur_sig;
            bw.writer.writeAll("event: changed\ndata: {\"workspace_id\":") catch break;
            json_util.writeJsonString(&bw.writer, ws_id) catch break;
            bw.writer.writeAll("}\n\n") catch break;
            http_server.flushStream(&bw) catch break;
        } else {
            bw.writer.writeAll(": keepalive\n\n") catch break;
            http_server.flushStream(&bw) catch break;
        }
    }
    bw.end() catch {};
}

fn computeWorkspaceSig(gpa: Allocator, io: std.Io, ws_dir: []const u8) !u64 {
    const files = try service.listFiles(gpa, io, ws_dir);
    defer {
        for (files) |*f| f.deinit(gpa);
        gpa.free(files);
    }
    var h = std.hash.Wyhash.init(0);
    for (files) |f| {
        h.update(f.path);
        h.update(std.mem.asBytes(&f.size));
    }
    return h.final();
}

/// POST /workspaces/{id}/snippet {code, language} — asks the course runner plugin (`runner/snippet`)
/// to turn a lesson snippet into runnable playground files. Falls back to a plain `snippet.<lang>` file.
pub fn handleSnippet(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, ws_id: []const u8, req: *std.http.Server.Request) !void {
    const parts = service.decodeWorkspaceId(ws_id) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_WORKSPACE_ID", "Invalid workspace_id", null);
        return;
    };
    const body = try http_server.readRequestBody(gpa, req, 1024 * 1024);
    defer gpa.free(body);
    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return;
    };
    defer parsed.deinit();
    const code = json_util.getObjString(parsed.value, "code") orelse "";
    const language = json_util.getObjString(parsed.value, "language") orelse "";

    const ws_dir = try service.getWorkspaceDir(gpa, cfg.data_dir, parts);
    defer gpa.free(ws_dir);

    var rpc_result: ?std.json.Parsed(std.json.Value) = null;
    defer if (rpc_result) |*r| r.deinit();
    var raw_resp: ?[]u8 = null;
    defer if (raw_resp) |r| gpa.free(r);

    if (try course_svc.resolveCourseRunnerAlloc(gpa, io, cfg.courses_dir, cfg.plugins_dir, parts.course_id)) |runner_id| {
        defer gpa.free(runner_id);
        var reg = try plugin_registry.PluginRegistry.load(gpa, io, cfg.plugins_dir);
        defer reg.deinit(gpa);
        if (reg.findById(runner_id)) |plug| if (plug.backend != null) {
            var pa: std.Io.Writer.Allocating = .init(gpa);
            defer pa.deinit();
            try pa.writer.writeAll("{\"code\":");
            try json_util.writeJsonString(&pa.writer, code);
            try pa.writer.writeAll(",\"language\":");
            try json_util.writeJsonString(&pa.writer, language);
            try pa.writer.writeByte('}');
            raw_resp = plugin_rpc.callRaw(gpa, io, plug, "runner/snippet", pa.writer.buffered()) catch null;
            if (raw_resp) |rr| rpc_result = std.json.parseFromSlice(std.json.Value, gpa, rr, .{}) catch null;
        };
    }

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"files\":[");
    var open_path: []const u8 = "";
    var wrote_any = false;

    if (rpc_result) |r| if (r.value == .object) if (r.value.object.get("result")) |res| {
        open_path = json_util.getObjString(res, "open") orelse "";
        for (json_util.getObjArray(res, "files") orelse &.{}) |f| {
            const rel = json_util.getObjString(f, "path") orelse continue;
            const content = json_util.getObjString(f, "content") orelse "";
            service.sanitizeRelPath(rel) catch continue;
            try writeWsFile(gpa, io, ws_dir, rel, content);
            if (wrote_any) try w.writeByte(',');
            wrote_any = true;
            try writeFileJson(w, rel, content);
            if (open_path.len == 0) open_path = rel;
        }
    };

    var fallback_name: [64]u8 = undefined;
    if (!wrote_any) {
        const ext = if (language.len > 0 and language.len < 16 and course_svc.isSafeId(language)) language else "txt";
        const rel = std.fmt.bufPrint(&fallback_name, "snippet.{s}", .{ext}) catch "snippet.txt";
        try writeWsFile(gpa, io, ws_dir, rel, code);
        try writeFileJson(w, rel, code);
        open_path = rel;
    }
    try w.writeAll("],\"open\":");
    try json_util.writeJsonString(w, open_path);
    try w.writeByte('}');
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

fn writeWsFile(gpa: Allocator, io: std.Io, ws_dir: []const u8, rel: []const u8, content: []const u8) !void {
    const full = try std.fs.path.join(gpa, &.{ ws_dir, rel });
    defer gpa.free(full);
    if (std.fs.path.dirname(full)) |parent| try std.Io.Dir.cwd().createDirPath(io, parent);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = full, .data = content });
}

fn writeFileJson(w: *std.Io.Writer, rel: []const u8, content: []const u8) !void {
    try w.writeAll("{\"path\":");
    try json_util.writeJsonString(w, rel);
    try w.writeAll(",\"content\":");
    try json_util.writeJsonString(w, content);
    try w.print(",\"size\":{d}}}", .{content.len});
}
