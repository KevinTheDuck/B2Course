const std = @import("std");
const Allocator = std.mem.Allocator;
const sqlite = @import("../../core/sqlite.zig");
const json_util = @import("../../core/json_util.zig");

pub fn upsertStepProgress(
    db: *sqlite.Db,
    course_id: []const u8,
    step_id: []const u8,
    completed: bool,
) !void {
    var stmt = try db.prepare(
        \\INSERT INTO step_progress (course_id, step_id, completed, updated_at)
        \\VALUES (?1, ?2, ?3, datetime('now'))
        \\ON CONFLICT(course_id, step_id) DO UPDATE SET
        \\  completed = excluded.completed,
        \\  updated_at = datetime('now');
    );
    defer stmt.deinit();
    try stmt.bindText(1, course_id);
    try stmt.bindText(2, step_id);
    try stmt.bindInt(3, if (completed) 1 else 0);
    _ = try stmt.step();
}

pub fn upsertCheckAttempt(
    db: *sqlite.Db,
    course_id: []const u8,
    check_id: []const u8,
    chapter_id: []const u8,
    passed: bool,
    answer_json: []const u8,
) !void {
    var stmt = try db.prepare(
        \\INSERT INTO check_attempts (course_id, check_id, chapter_id, passed, answer_json, updated_at)
        \\VALUES (?1, ?2, ?3, ?4, ?5, datetime('now'))
        \\ON CONFLICT(course_id, check_id) DO UPDATE SET
        \\  passed = excluded.passed,
        \\  answer_json = excluded.answer_json,
        \\  updated_at = datetime('now');
    );
    defer stmt.deinit();
    try stmt.bindText(1, course_id);
    try stmt.bindText(2, check_id);
    try stmt.bindText(3, chapter_id);
    try stmt.bindInt(4, if (passed) 1 else 0);
    try stmt.bindText(5, answer_json);
    _ = try stmt.step();
}

pub fn upsertHintUnlock(
    db: *sqlite.Db,
    course_id: []const u8,
    exercise_id: []const u8,
    level: i64,
) !i64 {
    var cur_level: i64 = 0;
    {
        var sel = try db.prepare("SELECT unlocked_level FROM unlocked_hints WHERE course_id = ?1 AND exercise_id = ?2;");
        defer sel.deinit();
        try sel.bindText(1, course_id);
        try sel.bindText(2, exercise_id);
        if (try sel.step()) {
            cur_level = sel.colInt(0);
        }
    }
    const new_level = @max(cur_level, level);
    var stmt = try db.prepare(
        \\INSERT INTO unlocked_hints (course_id, exercise_id, unlocked_level, updated_at)
        \\VALUES (?1, ?2, ?3, datetime('now'))
        \\ON CONFLICT(course_id, exercise_id) DO UPDATE SET
        \\  unlocked_level = excluded.unlocked_level,
        \\  updated_at = datetime('now');
    );
    defer stmt.deinit();
    try stmt.bindText(1, course_id);
    try stmt.bindText(2, exercise_id);
    try stmt.bindInt(3, new_level);
    _ = try stmt.step();
    return new_level;
}

pub fn upsertInterviewAttempt(
    db: *sqlite.Db,
    course_id: []const u8,
    drill_id: []const u8,
    chapter_id: []const u8,
    answer_text: []const u8,
    checked_rubric_json: []const u8,
    confidence: i64,
) !void {
    var stmt = try db.prepare(
        \\INSERT INTO interview_attempts (course_id, drill_id, chapter_id, answer_text, checked_rubric_json, confidence, updated_at)
        \\VALUES (?1, ?2, ?3, ?4, ?5, ?6, datetime('now'))
        \\ON CONFLICT(course_id, drill_id) DO UPDATE SET
        \\  answer_text = excluded.answer_text,
        \\  checked_rubric_json = excluded.checked_rubric_json,
        \\  confidence = excluded.confidence,
        \\  updated_at = datetime('now');
    );
    defer stmt.deinit();
    try stmt.bindText(1, course_id);
    try stmt.bindText(2, drill_id);
    try stmt.bindText(3, chapter_id);
    try stmt.bindText(4, answer_text);
    try stmt.bindText(5, checked_rubric_json);
    try stmt.bindInt(6, confidence);
    _ = try stmt.step();
}

pub fn upsertStepNote(
    db: *sqlite.Db,
    course_id: []const u8,
    step_id: []const u8,
    content: []const u8,
) !void {
    var stmt = try db.prepare(
        \\INSERT INTO step_notes (course_id, step_id, content, updated_at)
        \\VALUES (?1, ?2, ?3, datetime('now'))
        \\ON CONFLICT(course_id, step_id) DO UPDATE SET
        \\  content = excluded.content,
        \\  updated_at = datetime('now');
    );
    defer stmt.deinit();
    try stmt.bindText(1, course_id);
    try stmt.bindText(2, step_id);
    try stmt.bindText(3, content);
    _ = try stmt.step();
}

pub fn getCourseProgressJson(gpa: Allocator, db: *sqlite.Db, course_id: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;

    try w.writeAll("{\"course_id\":");
    try json_util.writeJsonString(w, course_id);

    // steps
    try w.writeAll(",\"steps\":[");
    {
        var st = try db.prepare("SELECT step_id, completed, updated_at FROM step_progress WHERE course_id = ?1;");
        defer st.deinit();
        try st.bindText(1, course_id);
        var idx: usize = 0;
        while (try st.step()) : (idx += 1) {
            if (idx > 0) try w.writeByte(',');
            const sid = try st.colText(gpa, 0);
            defer gpa.free(sid);
            const comp = st.colInt(1) != 0;
            const upd = try st.colText(gpa, 2);
            defer gpa.free(upd);
            try w.writeAll("{\"step_id\":");
            try json_util.writeJsonString(w, sid);
            try w.print(",\"completed\":{s},\"updated_at\":", .{if (comp) "true" else "false"});
            try json_util.writeJsonString(w, upd);
            try w.writeByte('}');
        }
    }

    // checks
    try w.writeAll("],\"checks\":[");
    {
        var st = try db.prepare("SELECT check_id, passed, updated_at FROM check_attempts WHERE course_id = ?1;");
        defer st.deinit();
        try st.bindText(1, course_id);
        var idx: usize = 0;
        while (try st.step()) : (idx += 1) {
            if (idx > 0) try w.writeByte(',');
            const cid = try st.colText(gpa, 0);
            defer gpa.free(cid);
            const passed = st.colInt(1) != 0;
            const upd = try st.colText(gpa, 2);
            defer gpa.free(upd);
            try w.writeAll("{\"check_id\":");
            try json_util.writeJsonString(w, cid);
            try w.print(",\"passed\":{s},\"updated_at\":", .{if (passed) "true" else "false"});
            try json_util.writeJsonString(w, upd);
            try w.writeByte('}');
        }
    }

    // exercise_passes (latest per exercise/profile)
    try w.writeAll("],\"exercise_passes\":[");
    {
        var st = try db.prepare(
            \\SELECT exercise_id, MAX(passed), profile, MAX(created_at)
            \\FROM exercise_runs WHERE course_id = ?1 GROUP BY exercise_id, profile;
        );
        defer st.deinit();
        try st.bindText(1, course_id);
        var idx: usize = 0;
        while (try st.step()) : (idx += 1) {
            if (idx > 0) try w.writeByte(',');
            const eid = try st.colText(gpa, 0);
            defer gpa.free(eid);
            const passed = st.colInt(1) != 0;
            const prof = try st.colText(gpa, 2);
            defer gpa.free(prof);
            const upd = try st.colText(gpa, 3);
            defer gpa.free(upd);
            try w.writeAll("{\"exercise_id\":");
            try json_util.writeJsonString(w, eid);
            try w.print(",\"passed\":{s},\"profile\":", .{if (passed) "true" else "false"});
            try json_util.writeJsonString(w, prof);
            try w.writeAll(",\"updated_at\":");
            try json_util.writeJsonString(w, upd);
            try w.writeByte('}');
        }
    }

    // hints
    try w.writeAll("],\"hints\":[");
    {
        var st = try db.prepare("SELECT exercise_id, unlocked_level FROM unlocked_hints WHERE course_id = ?1;");
        defer st.deinit();
        try st.bindText(1, course_id);
        var idx: usize = 0;
        while (try st.step()) : (idx += 1) {
            if (idx > 0) try w.writeByte(',');
            const eid = try st.colText(gpa, 0);
            defer gpa.free(eid);
            const lvl = st.colInt(1);
            try w.writeAll("{\"exercise_id\":");
            try json_util.writeJsonString(w, eid);
            try w.print(",\"unlocked_level\":{d}}}", .{lvl});
        }
    }

    // interviews
    try w.writeAll("],\"interviews\":[");
    {
        var st = try db.prepare(
            "SELECT drill_id, chapter_id, answer_text, checked_rubric_json, confidence, updated_at FROM interview_attempts WHERE course_id = ?1;",
        );
        defer st.deinit();
        try st.bindText(1, course_id);
        var idx: usize = 0;
        while (try st.step()) : (idx += 1) {
            if (idx > 0) try w.writeByte(',');
            const did = try st.colText(gpa, 0);
            defer gpa.free(did);
            const chid = try st.colText(gpa, 1);
            defer gpa.free(chid);
            const ans = try st.colText(gpa, 2);
            defer gpa.free(ans);
            const rub = try st.colText(gpa, 3);
            defer gpa.free(rub);
            const conf = st.colInt(4);
            const upd = try st.colText(gpa, 5);
            defer gpa.free(upd);
            try w.writeAll("{\"drill_id\":");
            try json_util.writeJsonString(w, did);
            try w.writeAll(",\"chapter_id\":");
            try json_util.writeJsonString(w, chid);
            try w.writeAll(",\"answer_text\":");
            try json_util.writeJsonString(w, ans);
            try w.writeAll(",\"checked_rubric_indices\":");
            try w.writeAll(if (rub.len > 0) rub else "[]");
            try w.print(",\"confidence\":{d},\"updated_at\":", .{conf});
            try json_util.writeJsonString(w, upd);
            try w.writeByte('}');
        }
    }

    // notes
    try w.writeAll("],\"notes\":[");
    {
        var st = try db.prepare("SELECT step_id, content, updated_at FROM step_notes WHERE course_id = ?1;");
        defer st.deinit();
        try st.bindText(1, course_id);
        var idx: usize = 0;
        while (try st.step()) : (idx += 1) {
            if (idx > 0) try w.writeByte(',');
            const sid = try st.colText(gpa, 0);
            defer gpa.free(sid);
            const content = try st.colText(gpa, 1);
            defer gpa.free(content);
            const upd = try st.colText(gpa, 2);
            defer gpa.free(upd);
            try w.writeAll("{\"step_id\":");
            try json_util.writeJsonString(w, sid);
            try w.writeAll(",\"content\":");
            try json_util.writeJsonString(w, content);
            try w.writeAll(",\"updated_at\":");
            try json_util.writeJsonString(w, upd);
            try w.writeByte('}');
        }
    }

    try w.writeAll("]}");
    return aw.toOwnedSlice();
}

pub fn getPluginStateJson(
    gpa: Allocator,
    db: *sqlite.Db,
    plugin_id: []const u8,
    state_key: []const u8,
) !?[]u8 {
    var st = try db.prepare("SELECT value_json FROM plugin_state WHERE plugin_id = ?1 AND state_key = ?2;");
    defer st.deinit();
    try st.bindText(1, plugin_id);
    try st.bindText(2, state_key);
    if (try st.step()) {
        const val = try st.colText(gpa, 0);
        return @constCast(val);
    }
    return null;
}

pub fn upsertPluginState(
    db: *sqlite.Db,
    plugin_id: []const u8,
    state_key: []const u8,
    value_json: []const u8,
) !void {
    var st = try db.prepare(
        \\INSERT INTO plugin_state (plugin_id, state_key, value_json, updated_at)
        \\VALUES (?1, ?2, ?3, datetime('now'))
        \\ON CONFLICT(plugin_id, state_key) DO UPDATE SET
        \\  value_json = excluded.value_json,
        \\  updated_at = datetime('now');
    );
    defer st.deinit();
    try st.bindText(1, plugin_id);
    try st.bindText(2, state_key);
    try st.bindText(3, value_json);
    _ = try st.step();
}

pub fn deleteCourseProgress(db: *sqlite.Db, course_id: []const u8) !void {
    const queries = [_][]const u8{
        "DELETE FROM step_progress WHERE course_id = ?1;",
        "DELETE FROM check_attempts WHERE course_id = ?1;",
        "DELETE FROM exercise_runs WHERE course_id = ?1;",
        "DELETE FROM unlocked_hints WHERE course_id = ?1;",
        "DELETE FROM interview_attempts WHERE course_id = ?1;",
        "DELETE FROM step_notes WHERE course_id = ?1;",
        "DELETE FROM study_time WHERE course_id = ?1;",
    };
    for (queries) |sql| {
        var st = try db.prepare(sql);
        defer st.deinit();
        try st.bindText(1, course_id);
        _ = try st.step();
    }
}
