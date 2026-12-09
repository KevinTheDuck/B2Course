const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const http_server = @import("../../core/http_server.zig");
const json_util = @import("../../core/json_util.zig");
const sqlite = @import("../../core/sqlite.zig");
const course_svc = @import("../courses/service.zig");
const ws_svc = @import("../workspaces/service.zig");
const repo = @import("repository.zig");

pub fn handleGetProgress(gpa: Allocator, db: *sqlite.Db, course_id: []const u8, req: *std.http.Server.Request) !void {
    const json = try repo.getCourseProgressJson(gpa, db, course_id);
    defer gpa.free(json);
    try http_server.sendJson(req, .ok, json);
}

pub fn handleUpdateStep(gpa: Allocator, db: *sqlite.Db, course_id: []const u8, step_id: []const u8, req: *std.http.Server.Request) !void {
    const body = try http_server.readRequestBody(gpa, req, 64 * 1024);
    defer gpa.free(body);

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return;
    };
    defer parsed.deinit();

    const completed = json_util.getObjBool(parsed.value, "completed") orelse true;
    try repo.upsertStepProgress(db, course_id, step_id, completed);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try aw.writer.writeAll("{\"step_id\":");
    try json_util.writeJsonString(&aw.writer, step_id);
    try aw.writer.print(",\"completed\":{s},\"updated_at\":\"now\"}}", .{if (completed) "true" else "false"});
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handleSubmitCheck(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    db: *sqlite.Db,
    db_mutex: *std.Io.Mutex,
    course_id: []const u8,
    check_id: []const u8,
    req: *std.http.Server.Request,
) !void {
    const body = try http_server.readRequestBody(gpa, req, 128 * 1024);
    defer gpa.free(body);

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return;
    };
    defer parsed.deinit();

    const chapter_id = json_util.getObjString(parsed.value, "chapter_id") orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_CHAPTER_ID", "Missing chapter_id", null);
        return;
    };

    var ch = course_svc.getChapterDetail(gpa, io, cfg.courses_dir, course_id, chapter_id) catch {
        try http_server.sendError(gpa, req, .not_found, "CHAPTER_NOT_FOUND", "Chapter not found", chapter_id);
        return;
    };
    defer ch.deinit(gpa);

    var found_check: ?@import("../courses/model.zig").CheckBlock = null;
    for (ch.parsed.steps) |s| {
        for (s.blocks) |b| {
            if (b == .check and std.mem.eql(u8, b.check.id, check_id)) {
                found_check = b.check;
                break;
            }
        }
    }
    const chk = found_check orelse {
        try http_server.sendError(gpa, req, .not_found, "CHECK_NOT_FOUND", "Check block not found", check_id);
        return;
    };

    var passed = false;
    if (chk.correct_index) |ci| {
        if (json_util.getObjInt(parsed.value, "selected_index")) |sel| {
            passed = (sel == ci);
        }
    } else if (chk.expected_answer.len > 0) {
        if (json_util.getObjString(parsed.value, "answer_text")) |ans| {
            const a_trim = std.mem.trim(u8, ans, " \r\n\t");
            const e_trim = std.mem.trim(u8, chk.expected_answer, " \r\n\t");
            passed = std.mem.eql(u8, a_trim, e_trim);
        }
    }

    {
        db_mutex.lockUncancelable(io);
        defer db_mutex.unlock(io);
        try repo.upsertCheckAttempt(db, course_id, check_id, chapter_id, passed, body);
    }

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try aw.writer.writeAll("{\"check_id\":");
    try json_util.writeJsonString(&aw.writer, check_id);
    try aw.writer.print(",\"passed\":{s},\"explanation\":", .{if (passed) "true" else "false"});
    try json_util.writeJsonString(&aw.writer, chk.explanation);
    try aw.writer.writeByte('}');
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handleUnlockHint(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    db: *sqlite.Db,
    db_mutex: *std.Io.Mutex,
    course_id: []const u8,
    exercise_id: []const u8,
    req: *std.http.Server.Request,
) !void {
    const body = try http_server.readRequestBody(gpa, req, 64 * 1024);
    defer gpa.free(body);

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return;
    };
    defer parsed.deinit();

    const chapter_id = json_util.getObjString(parsed.value, "chapter_id") orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_CHAPTER_ID", "Missing chapter_id", null);
        return;
    };
    if (!course_svc.isSafeId(course_id) or !course_svc.isSafeId(chapter_id) or !course_svc.isSafeId(exercise_id)) {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_ID", "Invalid course, chapter, or exercise ID", null);
        return;
    }
    const req_level = json_util.getObjInt(parsed.value, "level") orelse 1;

    const ex_dir = try ws_svc.getExerciseDir(gpa, cfg.courses_dir, .{
        .course_id = course_id,
        .chapter_id = chapter_id,
        .exercise_id = exercise_id,
    });
    defer gpa.free(ex_dir);

    var manifest = course_svc.loadExerciseManifest(gpa, io, ex_dir) catch {
        try http_server.sendError(gpa, req, .not_found, "EXERCISE_NOT_FOUND", "Exercise not found", exercise_id);
        return;
    };
    defer manifest.deinit(gpa);

    const unlocked = blk: {
        db_mutex.lockUncancelable(io);
        defer db_mutex.unlock(io);
        break :blk try repo.upsertHintUnlock(db, course_id, exercise_id, req_level);
    };

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"exercise_id\":");
    try json_util.writeJsonString(w, exercise_id);
    try w.print(",\"unlocked_level\":{d},\"hints\":[", .{unlocked});

    const max_hints: usize = @min(manifest.hints.len, @as(usize, @intCast(@max(0, unlocked))));
    for (manifest.hints[0..max_hints], 0..) |h, i| {
        if (i > 0) try w.writeByte(',');
        try json_util.writeJsonString(w, h);
    }
    try w.writeAll("],\"solution_files\":[");

    // Unlock solution files once level exceeds total hints
    if (unlocked > @as(i64, @intCast(manifest.hints.len))) {
        const sol_dir = try std.fs.path.join(gpa, &.{ ex_dir, "solution" });
        defer gpa.free(sol_dir);
        const sol_files = try course_svc.collectRelativeFiles(gpa, io, sol_dir);
        defer {
            for (sol_files) |sf| gpa.free(sf);
            gpa.free(sol_files);
        }
        for (sol_files, 0..) |rel, i| {
            if (i > 0) try w.writeByte(',');
            const full = try std.fs.path.join(gpa, &.{ sol_dir, rel });
            defer gpa.free(full);
            const content = try std.Io.Dir.cwd().readFileAlloc(io, full, gpa, .limited(4 * 1024 * 1024));
            defer gpa.free(content);
            try w.writeAll("{\"path\":");
            try json_util.writeJsonString(w, rel);
            try w.writeAll(",\"content\":");
            try json_util.writeJsonString(w, content);
            try w.print(",\"size\":{d}}}", .{content.len});
        }
    }

    try w.writeAll("]}");
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handleSubmitInterview(
    gpa: Allocator,
    db: *sqlite.Db,
    course_id: []const u8,
    drill_id: []const u8,
    req: *std.http.Server.Request,
) !void {
    const body = try http_server.readRequestBody(gpa, req, 256 * 1024);
    defer gpa.free(body);

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return;
    };
    defer parsed.deinit();

    const chapter_id = json_util.getObjString(parsed.value, "chapter_id") orelse "";
    const answer_text = json_util.getObjString(parsed.value, "answer_text") orelse "";
    const confidence = std.math.clamp(json_util.getObjInt(parsed.value, "confidence") orelse 3, 1, 5);

    var rubric_aw: std.Io.Writer.Allocating = .init(gpa);
    defer rubric_aw.deinit();
    if (parsed.value.object.get("checked_rubric_indices")) |rv| {
        var jw: std.json.Stringify = .{ .writer = &rubric_aw.writer };
        try jw.write(rv);
    } else {
        try rubric_aw.writer.writeAll("[]");
    }

    try repo.upsertInterviewAttempt(db, course_id, drill_id, chapter_id, answer_text, rubric_aw.writer.buffered(), confidence);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"drill_id\":");
    try json_util.writeJsonString(w, drill_id);
    try w.writeAll(",\"chapter_id\":");
    try json_util.writeJsonString(w, chapter_id);
    try w.writeAll(",\"answer_text\":");
    try json_util.writeJsonString(w, answer_text);
    try w.writeAll(",\"checked_rubric_indices\":");
    try w.writeAll(rubric_aw.writer.buffered());
    try w.print(",\"confidence\":{d},\"updated_at\":\"now\"}}", .{confidence});
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handleSaveNote(
    gpa: Allocator,
    db: *sqlite.Db,
    course_id: []const u8,
    step_id: []const u8,
    req: *std.http.Server.Request,
) !void {
    const body = try http_server.readRequestBody(gpa, req, 512 * 1024);
    defer gpa.free(body);

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return;
    };
    defer parsed.deinit();

    const content = json_util.getObjString(parsed.value, "content") orelse "";
    try repo.upsertStepNote(db, course_id, step_id, content);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try aw.writer.writeAll("{\"step_id\":");
    try json_util.writeJsonString(&aw.writer, step_id);
    try aw.writer.writeAll(",\"content\":");
    try json_util.writeJsonString(&aw.writer, content);
    try aw.writer.writeAll(",\"updated_at\":\"now\"}");
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}
