const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const http_server = @import("../../core/http_server.zig");
const json_util = @import("../../core/json_util.zig");
const manager_mod = @import("manager.zig");
const providers = @import("providers.zig");

const Manager = manager_mod.Manager;

fn parseBody(gpa: Allocator, req: *std.http.Server.Request, max: usize) !?std.json.Parsed(std.json.Value) {
    const body = try http_server.readRequestBody(gpa, req, max);
    defer gpa.free(body);
    if (std.mem.trim(u8, body, " \r\n\t").len == 0) return try std.json.parseFromSlice(std.json.Value, gpa, "{}", .{});
    return std.json.parseFromSlice(std.json.Value, gpa, body, .{ .allocate = .alloc_always }) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return null;
    };
}

fn friendlyError(err: anyerror) []const u8 {
    return switch (err) {
        error.SessionBusy => "The agent is still working on the previous message. Wait for it to finish or press Stop.",
        error.SessionNotFound => "That conversation no longer exists.",
        error.GeminiApiKeyRequired => "Gemini needs an API key from Google AI Studio. Add it in Agent settings.",
        error.NothingToUndo => "There is nothing to undo for this course.",
        error.InvalidId => "Invalid course id.",
        error.GitInitFailed => "Couldn't set up git for this course. Is git installed?",
        else => @errorName(err),
    };
}

/// Routes everything under /api/v1/agents/. Returns false when the path isn't an agents route.
pub fn route(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    mgr: *Manager,
    req: *std.http.Server.Request,
    path: []const u8,
    query: []const u8,
) !bool {
    const prefix = "/api/v1/agents/";
    if (!std.mem.startsWith(u8, path, prefix)) return false;
    var segs: [5][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, path[prefix.len..], '/');
    while (it.next()) |seg| {
        if (seg.len == 0) continue;
        if (n >= segs.len) return false;
        segs[n] = seg;
        n += 1;
    }
    if (n == 0) return false;
    const m = req.head.method;
    _ = cfg;

    // /providers
    if (n == 1 and m == .GET and std.mem.eql(u8, segs[0], "providers")) {
        const refresh = try http_server.getQueryParam(gpa, query, "refresh");
        defer if (refresh) |r| gpa.free(r);
        const json = try mgr.providersJsonAlloc(refresh != null);
        defer gpa.free(json);
        try http_server.sendJson(req, .ok, json);
        return true;
    }

    // /settings
    if (n == 1 and std.mem.eql(u8, segs[0], "settings")) {
        if (m == .GET) {
            var s = try providers.Settings.load(gpa, io, mgr.cfg.data_dir);
            defer s.deinit(gpa);
            var aw: std.Io.Writer.Allocating = .init(gpa);
            defer aw.deinit();
            try s.writePublicJson(&aw.writer);
            try http_server.sendJson(req, .ok, aw.writer.buffered());
            return true;
        }
        if (m == .PUT) {
            var parsed = (try parseBody(gpa, req, 64 * 1024)) orelse return true;
            defer parsed.deinit();
            const v = parsed.value;
            var s = try providers.Settings.load(gpa, io, mgr.cfg.data_dir);
            defer s.deinit(gpa);
            const fields = .{ "claude_auth", "codex_auth", "default_provider", "tutor_model", "author_model", "gemini_api_key" };
            inline for (fields) |f| {
                if (json_util.getObjString(v, f)) |val| {
                    const dup = try gpa.dupe(u8, val);
                    gpa.free(@field(s, f));
                    @field(s, f) = dup;
                }
            }
            try s.save(gpa, io, mgr.cfg.data_dir);
            mgr.invalidateDetection();
            var aw: std.Io.Writer.Allocating = .init(gpa);
            defer aw.deinit();
            try s.writePublicJson(&aw.writer);
            try http_server.sendJson(req, .ok, aw.writer.buffered());
            return true;
        }
    }

    // /sessions
    if (std.mem.eql(u8, segs[0], "sessions")) {
        if (n == 1 and m == .GET) {
            const course = try http_server.getQueryParam(gpa, query, "course_id");
            defer if (course) |c| gpa.free(c);
            const kind = try http_server.getQueryParam(gpa, query, "kind");
            defer if (kind) |k| gpa.free(k);
            const json = try mgr.listJsonAlloc(course orelse "", kind orelse "");
            defer gpa.free(json);
            try http_server.sendJson(req, .ok, json);
            return true;
        }
        if (n == 1 and m == .POST) {
            var parsed = (try parseBody(gpa, req, 64 * 1024)) orelse return true;
            defer parsed.deinit();
            const v = parsed.value;
            const course_id = json_util.getObjString(v, "course_id") orelse "";
            const kind = providers.Kind.parse(json_util.getObjString(v, "kind") orelse "tutor") orelse {
                try http_server.sendError(gpa, req, .bad_request, "INVALID_KIND", "kind must be tutor or author", null);
                return true;
            };
            const provider = providers.Provider.parse(json_util.getObjString(v, "provider") orelse "") orelse {
                try http_server.sendError(gpa, req, .bad_request, "INVALID_PROVIDER", "provider must be claude, codex, or gemini", null);
                return true;
            };
            const model = json_util.getObjString(v, "model") orelse "";
            const force_new = json_util.getObjBool(v, "new") orelse false;
            const effort = json_util.getObjString(v, "effort") orelse "";
            const valid_effort = effort.len == 0 or std.mem.eql(u8, effort, "low") or std.mem.eql(u8, effort, "medium") or
                std.mem.eql(u8, effort, "high") or std.mem.eql(u8, effort, "xhigh") or std.mem.eql(u8, effort, "max");
            if (!valid_effort) {
                try http_server.sendError(gpa, req, .bad_request, "INVALID_EFFORT", "effort must be low, medium, high, xhigh, or max", null);
                return true;
            }
            const s = mgr.openSession(course_id, kind, provider, model, effort, force_new) catch |err| {
                try http_server.sendError(gpa, req, .bad_request, "SESSION_OPEN_FAILED", friendlyError(err), null);
                return true;
            };
            const json = (try mgr.sessionJsonAlloc(s.id, 0)) orelse "{}";
            defer gpa.free(json);
            try http_server.sendJson(req, .ok, json);
            return true;
        }
        if (n < 2) return false;
        const id = segs[1];

        if (n == 2 and m == .GET) {
            const since_s = try http_server.getQueryParam(gpa, query, "since");
            defer if (since_s) |x| gpa.free(x);
            const since = if (since_s) |x| std.fmt.parseInt(u64, x, 10) catch 0 else 0;
            const json = (try mgr.sessionJsonAlloc(id, since)) orelse {
                try http_server.sendError(gpa, req, .not_found, "SESSION_NOT_FOUND", "Session not found", id);
                return true;
            };
            defer gpa.free(json);
            try http_server.sendJson(req, .ok, json);
            return true;
        }
        if (n == 2 and m == .DELETE) {
            const ok = mgr.deleteSession(id) catch |err| {
                try http_server.sendError(gpa, req, .conflict, "SESSION_BUSY", friendlyError(err), id);
                return true;
            };
            try http_server.sendJson(req, if (ok) .ok else .not_found, if (ok) "{\"ok\":true}" else "{\"ok\":false}");
            return true;
        }
        if (n != 3) return false;
        const action = segs[2];

        if (m == .POST and std.mem.eql(u8, action, "messages")) {
            var parsed = (try parseBody(gpa, req, 512 * 1024)) orelse return true;
            defer parsed.deinit();
            const v = parsed.value;
            const text = std.mem.trim(u8, json_util.getObjString(v, "text") orelse "", " \r\n\t");
            if (text.len == 0) {
                try http_server.sendError(gpa, req, .bad_request, "EMPTY_MESSAGE", "Message is empty", null);
                return true;
            }
            var tctx: Manager.TurnContext = .{};
            if (v.object.get("context")) |c| {
                tctx.chapter_id = json_util.getObjString(c, "chapter_id") orelse "";
                tctx.step_id = json_util.getObjString(c, "step_id") orelse "";
                tctx.step_title = json_util.getObjString(c, "step_title") orelse "";
                tctx.selection = json_util.getObjString(c, "selection") orelse "";
            }
            mgr.startTurn(id, text, tctx) catch |err| {
                const status: std.http.Status = switch (err) {
                    error.SessionBusy => .conflict,
                    error.SessionNotFound => .not_found,
                    else => .bad_request,
                };
                try http_server.sendError(gpa, req, status, "TURN_FAILED", friendlyError(err), id);
                return true;
            };
            const json = (try mgr.sessionJsonAlloc(id, 0)) orelse "{}";
            defer gpa.free(json);
            try http_server.sendJson(req, .ok, json);
            return true;
        }
        if (m == .POST and std.mem.eql(u8, action, "cancel")) {
            _ = mgr.cancel(id);
            try http_server.sendJson(req, .ok, "{\"ok\":true}");
            return true;
        }
        if (m == .GET and std.mem.eql(u8, action, "stream")) {
            const since_s = try http_server.getQueryParam(gpa, query, "since");
            defer if (since_s) |x| gpa.free(x);
            const since = if (since_s) |x| std.fmt.parseInt(u64, x, 10) catch 0 else 0;
            try streamSession(gpa, io, mgr, id, since, req);
            return true;
        }
        if (m == .GET and std.mem.eql(u8, action, "changes")) {
            var course_id: []u8 = undefined;
            var running = false;
            mgr.sessionCourse(id, &course_id, &running) catch |err| {
                try http_server.sendError(gpa, req, .not_found, "SESSION_NOT_FOUND", friendlyError(err), id);
                return true;
            };
            defer gpa.free(course_id);
            var changes: std.ArrayList(Manager.Change) = .empty;
            defer {
                for (changes.items) |c| gpa.free(c.path);
                changes.deinit(gpa);
            }
            if (mgr.draftExists(id)) try mgr.listAllChanges(id, course_id, &changes);
            var aw: std.Io.Writer.Allocating = .init(gpa);
            defer aw.deinit();
            const w = &aw.writer;
            try w.print("{{\"running\":{s},\"has_draft\":{s},\"changes\":[", .{ if (running) "true" else "false", if (mgr.draftExists(id)) "true" else "false" });
            for (changes.items, 0..) |c, i| {
                if (i > 0) try w.writeByte(',');
                try w.writeAll("{\"path\":");
                try json_util.writeJsonString(w, c.path);
                try w.writeAll(",\"status\":");
                try json_util.writeJsonString(w, @tagName(c.status));
                try w.writeByte('}');
            }
            try w.writeAll("]}");
            try http_server.sendJson(req, .ok, aw.writer.buffered());
            return true;
        }
        if (m == .GET and std.mem.eql(u8, action, "diff")) {
            const rel = (try http_server.getQueryParam(gpa, query, "path")) orelse {
                try http_server.sendError(gpa, req, .bad_request, "MISSING_PATH", "Missing path", null);
                return true;
            };
            defer gpa.free(rel);
            var course_id: []u8 = undefined;
            var running = false;
            mgr.sessionCourse(id, &course_id, &running) catch |err| {
                try http_server.sendError(gpa, req, .not_found, "SESSION_NOT_FOUND", friendlyError(err), id);
                return true;
            };
            defer gpa.free(course_id);
            const before = mgr.readSide(id, course_id, rel, false) catch {
                try http_server.sendError(gpa, req, .bad_request, "INVALID_PATH", "Unsafe path", rel);
                return true;
            };
            defer if (before) |b| gpa.free(b);
            const after = mgr.readSide(id, course_id, rel, true) catch null;
            defer if (after) |a| gpa.free(a);
            var aw: std.Io.Writer.Allocating = .init(gpa);
            defer aw.deinit();
            const w = &aw.writer;
            try w.writeAll("{\"path\":");
            try json_util.writeJsonString(w, rel);
            try w.writeAll(",\"before\":");
            if (before) |b| try json_util.writeJsonString(w, b) else try w.writeAll("null");
            try w.writeAll(",\"after\":");
            if (after) |a| try json_util.writeJsonString(w, a) else try w.writeAll("null");
            try w.writeByte('}');
            try http_server.sendJson(req, .ok, aw.writer.buffered());
            return true;
        }
        if (m == .POST and std.mem.eql(u8, action, "accept")) {
            var parsed = (try parseBody(gpa, req, 256 * 1024)) orelse return true;
            defer parsed.deinit();
            const paths = try json_util.cloneStringArray(gpa, parsed.value, "paths");
            defer {
                for (paths) |p| gpa.free(p);
                gpa.free(paths);
            }
            const message = json_util.getObjString(parsed.value, "message") orelse "Accept agent changes";
            const res = mgr.accept(id, paths, message) catch |err| {
                try http_server.sendError(gpa, req, .conflict, "ACCEPT_FAILED", friendlyError(err), id);
                return true;
            };
            const out = try std.fmt.allocPrint(gpa, "{{\"applied\":{d},\"plugins_applied\":{d},\"checkpoint_ms\":{d},\"git_committed\":{s}}}", .{
                res.applied,
                res.plugins_applied,
                res.checkpoint_ms,
                if (res.git_committed) "true" else "false",
            });
            defer gpa.free(out);
            try http_server.sendJson(req, .ok, out);
            return true;
        }
        if (m == .POST and std.mem.eql(u8, action, "discard")) {
            mgr.discard(id) catch |err| {
                try http_server.sendError(gpa, req, .conflict, "DISCARD_FAILED", friendlyError(err), id);
                return true;
            };
            try http_server.sendJson(req, .ok, "{\"ok\":true}");
            return true;
        }
        return false;
    }

    // /courses/{id}/(checkpoints|undo|git-init)
    if (std.mem.eql(u8, segs[0], "courses") and n == 3) {
        const course_id = segs[1];
        const action = segs[2];
        if (m == .GET and std.mem.eql(u8, action, "checkpoints")) {
            const json = mgr.checkpointsJsonAlloc(course_id) catch |err| {
                try http_server.sendError(gpa, req, .bad_request, "CHECKPOINTS_FAILED", friendlyError(err), course_id);
                return true;
            };
            defer gpa.free(json);
            try http_server.sendJson(req, .ok, json);
            return true;
        }
        if (m == .POST and std.mem.eql(u8, action, "undo")) {
            const restored = mgr.undoLast(course_id) catch |err| {
                try http_server.sendError(gpa, req, .bad_request, "UNDO_FAILED", friendlyError(err), course_id);
                return true;
            };
            const out = try std.fmt.allocPrint(gpa, "{{\"restored\":{d}}}", .{restored});
            defer gpa.free(out);
            try http_server.sendJson(req, .ok, out);
            return true;
        }
        if (m == .POST and std.mem.eql(u8, action, "git-init")) {
            const committed = mgr.gitInit(course_id) catch |err| {
                try http_server.sendError(gpa, req, .bad_request, "GIT_INIT_FAILED", friendlyError(err), course_id);
                return true;
            };
            try http_server.sendJson(req, .ok, if (committed) "{\"ok\":true,\"committed\":true}" else "{\"ok\":true,\"committed\":false}");
            return true;
        }
    }
    return false;
}

/// Server-sent events: pushes new session events until the current turn ends.
fn streamSession(gpa: Allocator, io: std.Io, mgr: *Manager, id: []const u8, since_start: u64, req: *std.http.Server.Request) !void {
    var sbuf: [8192]u8 = undefined;
    const headers = [_]std.http.Header{
        .{ .name = "content-type", .value = "text/event-stream" },
        .{ .name = "cache-control", .value = "no-cache" },
        .{ .name = "access-control-allow-origin", .value = "*" },
    };
    var bw = try req.respondStreaming(&sbuf, .{ .respond_options = .{ .status = .ok, .extra_headers = &headers } });
    var since = since_start;
    var idle_ticks: usize = 0;
    var saw_running = false;
    while (true) {
        var batch: std.Io.Writer.Allocating = .init(gpa);
        defer batch.deinit();
        var running = false;
        var found = false;
        {
            mgr.mutex.lockUncancelable(io);
            defer mgr.mutex.unlock(io);
            if (mgr.findLocked(id)) |s| {
                found = true;
                running = s.running;
                for (s.events.items) |e| {
                    const seq = seqOf(e);
                    if (seq <= since) continue;
                    batch.writer.print("id: {d}\nevent: agent\ndata: {s}\n\n", .{ seq, e }) catch {};
                    since = seq;
                }
            }
        }
        if (!found) {
            bw.writer.writeAll("event: end\ndata: {}\n\n") catch {};
            http_server.flushStream(&bw) catch {};
            break;
        }
        if (running) saw_running = true;
        if (batch.writer.buffered().len > 0) {
            bw.writer.writeAll(batch.writer.buffered()) catch break;
            http_server.flushStream(&bw) catch break;
            idle_ticks = 0;
        } else {
            idle_ticks += 1;
            if (idle_ticks % 60 == 0) {
                bw.writer.writeAll(": keep-alive\n\n") catch break;
                http_server.flushStream(&bw) catch break;
            }
        }
        // End once the turn is over (or nothing was running to begin with, after a short grace).
        if (!running and (saw_running or idle_ticks > 8)) {
            bw.writer.writeAll("event: end\ndata: {}\n\n") catch {};
            http_server.flushStream(&bw) catch {};
            break;
        }
        try io.sleep(std.Io.Duration.fromMilliseconds(250), .awake);
    }
    bw.end() catch {};
}

fn seqOf(e: []const u8) u64 {
    const prefix = "{\"seq\":";
    if (!std.mem.startsWith(u8, e, prefix)) return 0;
    var end: usize = prefix.len;
    while (end < e.len and e[end] >= '0' and e[end] <= '9') end += 1;
    return std.fmt.parseInt(u64, e[prefix.len..end], 10) catch 0;
}
