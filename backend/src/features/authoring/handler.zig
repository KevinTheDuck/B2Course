const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const http_server = @import("../../core/http_server.zig");
const json_util = @import("../../core/json_util.zig");
const course_svc = @import("../courses/service.zig");
const plugin_registry = @import("../plugins/registry.zig");
const courses = @import("courses.zig");
const state_mod = @import("state.zig");
const style_mod = @import("style.zig");

var state_mutex: std.Io.Mutex = .init;

fn nowMs(io: std.Io) i64 {
    return @intCast(std.Io.Timestamp.now(io, .real).toMilliseconds());
}

fn body(gpa: Allocator, req: *std.http.Server.Request) !?std.json.Parsed(std.json.Value) {
    const raw = try http_server.readRequestBody(gpa, req, 256 * 1024);
    defer gpa.free(raw);
    const t = std.mem.trim(u8, raw, " \r\n\t");
    return std.json.parseFromSlice(std.json.Value, gpa, if (t.len == 0) "{}" else t, .{ .allocate = .alloc_always }) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return null;
    };
}

fn friendly(err: anyerror) []const u8 {
    return switch (err) {
        error.CourseExists => "A course with that id already exists.",
        error.KitNotFound => "That course kit isn't installed.",
        error.NotAStylePlugin => "That plugin isn't a writing-style plugin.",
        error.InvalidId => "Use lowercase letters, numbers and dashes for the id.",
        error.FileNotFound => "Not found.",
        else => @errorName(err),
    };
}

pub fn route(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    req: *std.http.Server.Request,
    path: []const u8,
    query: []const u8,
) !bool {
    const prefix = "/api/v1/authoring/";
    if (!std.mem.startsWith(u8, path, prefix)) return false;
    var segs: [6][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, path[prefix.len..], '/');
    while (it.next()) |s| {
        if (s.len == 0) continue;
        if (n >= segs.len) return false;
        segs[n] = s;
        n += 1;
    }
    if (n == 0) return false;
    const m = req.head.method;

    if (n == 1 and m == .GET and std.mem.eql(u8, segs[0], "kits")) {
        const json = try courses.listKitsJsonAlloc(gpa, io, cfg.plugins_dir, cfg.data_dir);
        defer gpa.free(json);
        try http_server.sendJson(req, .ok, json);
        return true;
    }

    if (n == 1 and m == .GET and std.mem.eql(u8, segs[0], "styles")) {
        try sendStyleOptions(gpa, io, cfg, req, null);
        return true;
    }

    if (!std.mem.eql(u8, segs[0], "courses")) return false;

    if (n == 1 and m == .POST) {
        var parsed = (try body(gpa, req)) orelse return true;
        defer parsed.deinit();
        const v = parsed.value;
        courses.createCourse(gpa, io, cfg.courses_dir, cfg.plugins_dir, cfg.sources_dir, cfg.data_dir, .{
            .course_id = json_util.getObjString(v, "course_id") orelse "",
            .title = json_util.getObjString(v, "title") orelse "Untitled course",
            .kit_id = json_util.getObjString(v, "kit_id") orelse "",
            .book_id = json_util.getObjString(v, "book_id") orelse "",
            .style_plugin = json_util.getObjString(v, "style_plugin") orelse "",
        }) catch |err| {
            try http_server.sendError(gpa, req, .bad_request, "CREATE_FAILED", friendly(err), null);
            return true;
        };
        try http_server.sendJson(req, .ok, "{\"ok\":true}");
        return true;
    }
    if (n < 3) return false;
    const course_id = segs[1];
    if (!course_svc.isSafeId(course_id)) {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_ID", "Invalid course id", null);
        return true;
    }
    const action = segs[2];

    if (std.mem.eql(u8, action, "style")) {
        if (m == .GET and n == 3) {
            try sendStyleOptions(gpa, io, cfg, req, course_id);
            return true;
        }
        if (m == .PUT and n == 3) {
            var parsed = (try body(gpa, req)) orelse return true;
            defer parsed.deinit();
            courses.setCourseStyle(gpa, io, cfg.courses_dir, cfg.plugins_dir, course_id, json_util.getObjString(parsed.value, "plugin_id") orelse "") catch |err| {
                try http_server.sendError(gpa, req, .bad_request, "STYLE_FAILED", friendly(err), null);
                return true;
            };
            try sendStyleOptions(gpa, io, cfg, req, course_id);
            return true;
        }
    }

    if (std.mem.eql(u8, action, "board") and m == .GET and n == 3) {
        try sendBoard(gpa, io, cfg, req, course_id);
        return true;
    }

    if (std.mem.eql(u8, action, "comments")) {
        state_mutex.lockUncancelable(io);
        defer state_mutex.unlock(io);
        var st = try state_mod.State.load(gpa, io, cfg.data_dir, course_id);
        defer st.deinit();
        if (n == 3 and m == .GET) {
            const ch = try http_server.getQueryParam(gpa, query, "chapter_id");
            defer if (ch) |c| gpa.free(c);
            var aw: std.Io.Writer.Allocating = .init(gpa);
            defer aw.deinit();
            try aw.writer.writeAll("{\"comments\":");
            try st.writeComments(&aw.writer, ch orelse "", false);
            try aw.writer.writeByte('}');
            try http_server.sendJson(req, .ok, aw.writer.buffered());
            return true;
        }
        if (n == 3 and m == .POST) {
            var parsed = (try body(gpa, req)) orelse return true;
            defer parsed.deinit();
            const v = parsed.value;
            const text = std.mem.trim(u8, json_util.getObjString(v, "body") orelse "", " \r\n\t");
            const chapter_id = json_util.getObjString(v, "chapter_id") orelse "";
            if (text.len == 0 or chapter_id.len == 0) {
                try http_server.sendError(gpa, req, .bad_request, "INVALID_COMMENT", "Comment needs a chapter and text", null);
                return true;
            }
            const c = try st.addComment(chapter_id, json_util.getObjString(v, "step_id") orelse "", json_util.getObjString(v, "quote") orelse "", text, nowMs(io));
            try st.save(gpa, io, cfg.data_dir, course_id);
            var aw: std.Io.Writer.Allocating = .init(gpa);
            defer aw.deinit();
            try state_mod.writeComment(c, &aw.writer);
            try http_server.sendJson(req, .ok, aw.writer.buffered());
            return true;
        }
        if (n == 4 and m == .DELETE) {
            const ok = st.deleteComment(segs[3]);
            if (ok) try st.save(gpa, io, cfg.data_dir, course_id);
            try http_server.sendJson(req, if (ok) .ok else .not_found, if (ok) "{\"ok\":true}" else "{\"ok\":false}");
            return true;
        }
        if (n == 5 and m == .POST and (std.mem.eql(u8, segs[4], "resolve") or std.mem.eql(u8, segs[4], "reopen"))) {
            var parsed = (try body(gpa, req)) orelse return true;
            defer parsed.deinit();
            const resolve = std.mem.eql(u8, segs[4], "resolve");
            const ok = st.setStatus(segs[3], if (resolve) "resolved" else "open", json_util.getObjString(parsed.value, "resolution") orelse "");
            if (ok) try st.save(gpa, io, cfg.data_dir, course_id);
            try http_server.sendJson(req, if (ok) .ok else .not_found, if (ok) "{\"ok\":true}" else "{\"ok\":false}");
            return true;
        }
    }

    if (std.mem.eql(u8, action, "chapters") and n == 5 and m == .POST and std.mem.eql(u8, segs[4], "approve")) {
        var parsed = (try body(gpa, req)) orelse return true;
        defer parsed.deinit();
        state_mutex.lockUncancelable(io);
        defer state_mutex.unlock(io);
        var st = try state_mod.State.load(gpa, io, cfg.data_dir, course_id);
        defer st.deinit();
        if (json_util.getObjBool(parsed.value, "approved") orelse true) {
            try st.approved.put(st.arena.allocator(), try st.arena.allocator().dupe(u8, segs[3]), nowMs(io));
        } else {
            _ = st.approved.swapRemove(segs[3]);
        }
        try st.save(gpa, io, cfg.data_dir, course_id);
        try http_server.sendJson(req, .ok, "{\"ok\":true}");
        return true;
    }
    return false;
}

fn sendStyleOptions(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, req: *std.http.Server.Request, course_id: ?[]const u8) !void {
    var reg = try plugin_registry.PluginRegistry.load(gpa, io, cfg.plugins_dir);
    defer reg.deinit(gpa);
    reg.dropDisabled(gpa, io, cfg.data_dir);
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"options\":[{\"id\":\"\",\"name\":\"Book's words (verbatim)\",\"description\":\"Default. The author's text is kept 1:1 — no compaction or summary.\"}");
    for (reg.plugins) |p| {
        if (reg.findStyleOverride(&.{p.id}) == null) continue;
        try w.writeAll(",{\"id\":");
        try json_util.writeJsonString(w, p.id);
        try w.writeAll(",\"name\":");
        try json_util.writeJsonString(w, p.name);
        try w.writeAll(",\"description\":");
        try json_util.writeJsonString(w, p.description);
        try w.writeByte('}');
    }
    try w.writeByte(']');
    if (course_id) |cid| {
        const cdir = try std.fs.path.join(gpa, &.{ cfg.courses_dir, cid });
        defer gpa.free(cdir);
        var cs = course_svc.loadCourseSummary(gpa, io, cdir) catch {
            try http_server.sendError(gpa, req, .not_found, "COURSE_NOT_FOUND", "Course not found", cid);
            return;
        };
        defer cs.deinit(gpa);
        try w.writeAll(",\"current\":");
        try style_mod.writeJson(style_mod.resolve(reg, cs.plugins), w);
    }
    try w.writeByte('}');
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

fn sendBoard(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, req: *std.http.Server.Request, course_id: []const u8) !void {
    var detail = course_svc.getCourseDetail(gpa, io, cfg.courses_dir, course_id) catch {
        try http_server.sendError(gpa, req, .not_found, "COURSE_NOT_FOUND", "Course not found", course_id);
        return;
    };
    defer detail.deinit(gpa);
    state_mutex.lockUncancelable(io);
    var st = try state_mod.State.load(gpa, io, cfg.data_dir, course_id);
    state_mutex.unlock(io);
    defer st.deinit();

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"chapters\":[");
    for (detail.chapters, 0..) |ch, i| {
        if (i > 0) try w.writeByte(',');
        const open = st.openCount(ch.id);
        const approved = st.approved.contains(ch.id);
        const status = if (ch.step_count == 0) "not_started" else if (open > 0) "changes_requested" else if (approved) "approved" else "needs_review";
        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, ch.id);
        try w.print(",\"number\":{d},\"title\":", .{ch.number});
        try json_util.writeJsonString(w, ch.title);
        try w.print(",\"step_count\":{d},\"exercise_count\":{d},\"open_comments\":{d},\"status\":\"{s}\"}}", .{ ch.step_count, ch.exercise_count, open, status });
    }
    try w.writeByte(']');
    var reg = try plugin_registry.PluginRegistry.load(gpa, io, cfg.plugins_dir);
    defer reg.deinit(gpa);
    reg.dropDisabled(gpa, io, cfg.data_dir);
    try w.writeAll(",\"style\":");
    try style_mod.writeJsonOpts(style_mod.resolve(reg, detail.summary.plugins), w, false);
    // Source book (for "Convert chapter"), from course.json authoring.source.book_id.
    var book_id: []const u8 = "";
    const cj = try std.fs.path.join(gpa, &.{ cfg.courses_dir, course_id, "course.json" });
    defer gpa.free(cj);
    const raw = std.Io.Dir.cwd().readFileAlloc(io, cj, gpa, .limited(4 * 1024 * 1024)) catch null;
    defer if (raw) |r| gpa.free(r);
    var parsed_opt: ?std.json.Parsed(std.json.Value) = if (raw) |r| std.json.parseFromSlice(std.json.Value, gpa, r, .{}) catch null else null;
    defer if (parsed_opt) |*p| p.deinit();
    if (parsed_opt) |p| if (p.value.object.get("authoring")) |au| if (au.object.get("source")) |src| {
        book_id = json_util.getObjString(src, "book_id") orelse "";
    };
    try w.writeAll(",\"book_id\":");
    try json_util.writeJsonString(w, book_id);
    try w.writeByte('}');
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}
