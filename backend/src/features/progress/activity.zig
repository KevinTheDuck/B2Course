//! Learning activity: study time heartbeats plus a per-day / per-course summary for the Library.
//! Days are local-time calendar days (`date(…, 'localtime')`), matching what the learner sees.
const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const http_server = @import("../../core/http_server.zig");
const json_util = @import("../../core/json_util.zig");
const sqlite = @import("../../core/sqlite.zig");
const course_svc = @import("../courses/service.zig");

/// One heartbeat never adds more than this, so a stuck client can't inflate totals.
pub const MAX_HEARTBEAT_SECONDS: i64 = 120;

pub fn addStudySeconds(db: *sqlite.Db, course_id: []const u8, seconds: i64) !void {
    const secs = std.math.clamp(seconds, 0, MAX_HEARTBEAT_SECONDS);
    if (secs == 0) return;
    var st = try db.prepare(
        \\INSERT INTO study_time (day, course_id, seconds, updated_at)
        \\VALUES (date('now','localtime'), ?1, ?2, datetime('now'))
        \\ON CONFLICT(day, course_id) DO UPDATE SET
        \\  seconds = seconds + excluded.seconds,
        \\  updated_at = datetime('now');
    );
    defer st.deinit();
    try st.bindText(1, course_id);
    try st.bindInt(2, secs);
    _ = try st.step();
}

const DayRow = struct { seconds: i64 = 0, steps: i64 = 0, checks: i64 = 0, runs: i64 = 0 };

/// Writes `{"today":…,"days":[…],"courses":[…]}`. `days` covers the last 371 days (53 weeks) and
/// only lists days with any activity.
pub fn writeActivityJson(
    gpa: Allocator,
    io: std.Io,
    db: *sqlite.Db,
    courses_dir: []const u8,
    w: *std.Io.Writer,
) !void {
    return writeActivityJsonWithLock(gpa, io, db, null, courses_dir, w);
}

pub fn writeActivityJsonWithLock(
    gpa: Allocator,
    io: std.Io,
    db: *sqlite.Db,
    db_mutex: ?*std.Io.Mutex,
    courses_dir: []const u8,
    w: *std.Io.Writer,
) !void {
    const CourseActivity = struct {
        id: []const u8,
        seconds: i64 = 0,
        done: i64 = 0,
        total: usize = 0,
        last: ?[]const u8 = null,
    };

    // Phase 1 (unlocked): list courses from disk
    const courses = try course_svc.listCourses(gpa, io, courses_dir);
    defer {
        for (courses) |*c| c.deinit(gpa);
        gpa.free(courses);
    }

    var days: std.StringArrayHashMapUnmanaged(DayRow) = .empty;
    defer {
        for (days.keys()) |k| gpa.free(k);
        days.deinit(gpa);
    }
    var today_buf: ?[]const u8 = null;
    defer if (today_buf) |t| gpa.free(t);

    const per_course = try gpa.alloc(CourseActivity, courses.len);
    defer {
        for (per_course) |pc| if (pc.last) |l| gpa.free(l);
        gpa.free(per_course);
    }
    for (courses, 0..) |c, idx| per_course[idx] = .{ .id = c.id };

    // Phase 2 (locked): query SQLite only
    {
        if (db_mutex) |mtx| mtx.lockUncancelable(io);
        defer if (db_mutex) |mtx| mtx.unlock(io);

        const Src = struct { sql: []const u8, field: enum { seconds, steps, checks, runs } };
        const sources = [_]Src{
            .{ .sql = "SELECT day, SUM(seconds) FROM study_time WHERE day >= date('now','localtime','-371 days') GROUP BY day;", .field = .seconds },
            .{ .sql = "SELECT date(updated_at,'localtime') d, COUNT(*) FROM step_progress WHERE completed = 1 AND d >= date('now','localtime','-371 days') GROUP BY d;", .field = .steps },
            .{ .sql = "SELECT date(updated_at,'localtime') d, COUNT(*) FROM check_attempts WHERE passed = 1 AND d >= date('now','localtime','-371 days') GROUP BY d;", .field = .checks },
            .{ .sql = "SELECT date(created_at,'localtime') d, COUNT(*) FROM exercise_runs WHERE d >= date('now','localtime','-371 days') GROUP BY d;", .field = .runs },
        };
        for (sources) |src| {
            var st = try db.prepare(src.sql);
            defer st.deinit();
            while (try st.step()) {
                const day = try st.colText(gpa, 0);
                const n = st.colInt(1);
                const gop = try days.getOrPut(gpa, day);
                if (gop.found_existing) gpa.free(day) else gop.value_ptr.* = .{};
                switch (src.field) {
                    .seconds => gop.value_ptr.seconds += n,
                    .steps => gop.value_ptr.steps += n,
                    .checks => gop.value_ptr.checks += n,
                    .runs => gop.value_ptr.runs += n,
                }
            }
        }

        {
            var st = try db.prepare("SELECT date('now','localtime');");
            defer st.deinit();
            if (try st.step()) today_buf = try st.colText(gpa, 0);
        }

        for (per_course) |*pc| {
            {
                var st = try db.prepare("SELECT COALESCE(SUM(seconds),0), MAX(day) FROM study_time WHERE course_id = ?1;");
                defer st.deinit();
                try st.bindText(1, pc.id);
                if (try st.step()) {
                    pc.seconds = st.colInt(0);
                    const l = try st.colText(gpa, 1);
                    if (l.len > 0) pc.last = l else gpa.free(l);
                }
            }
            {
                var st = try db.prepare("SELECT COUNT(*), MAX(date(updated_at,'localtime')) FROM step_progress WHERE course_id = ?1 AND completed = 1;");
                defer st.deinit();
                try st.bindText(1, pc.id);
                if (try st.step()) {
                    pc.done = st.colInt(0);
                    const l = try st.colText(gpa, 1);
                    if (l.len > 0 and (pc.last == null or std.mem.order(u8, l, pc.last.?) == .gt)) {
                        if (pc.last) |old| gpa.free(old);
                        pc.last = l;
                    } else gpa.free(l);
                }
            }
        }
    }

    // Phase 3 (unlocked): count total steps only for courses with progress, and serialize JSON
    for (per_course) |*pc| {
        if (pc.done > 0) {
            if (course_svc.getCourseDetail(gpa, io, courses_dir, pc.id)) |detail_const| {
                var detail = detail_const;
                defer detail.deinit(gpa);
                for (detail.chapters) |ch| pc.total += ch.step_count;
            } else |_| {}
        }
    }

    const Ctx = struct {
        keys: []const []const u8,
        pub fn lessThan(ctx: @This(), a: usize, b: usize) bool {
            return std.mem.order(u8, ctx.keys[a], ctx.keys[b]) == .lt;
        }
    };
    days.sort(Ctx{ .keys = days.keys() });

    try w.writeAll("{\"today\":");
    try json_util.writeJsonString(w, today_buf orelse "");
    try w.writeAll(",\"days\":[");
    for (days.keys(), days.values(), 0..) |k, v, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"day\":");
        try json_util.writeJsonString(w, k);
        try w.print(",\"seconds\":{d},\"steps\":{d},\"checks\":{d},\"runs\":{d}}}", .{ v.seconds, v.steps, v.checks, v.runs });
    }
    try w.writeAll("],\"courses\":[");
    for (per_course, 0..) |pc, i| {
        if (i > 0) try w.writeByte(',');
        const done_clamped: i64 = if (pc.total > 0) @min(pc.done, @as(i64, @intCast(pc.total))) else pc.done;
        try w.writeAll("{\"course_id\":");
        try json_util.writeJsonString(w, pc.id);
        try w.print(",\"seconds\":{d},\"steps_done\":{d},\"steps_total\":{d},\"last_active\":", .{ pc.seconds, done_clamped, pc.total });
        if (pc.last) |l| try json_util.writeJsonString(w, l) else try w.writeAll("null");
        try w.writeByte('}');
    }
    try w.writeAll("]}");
}

pub fn handleGetActivity(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, db: *sqlite.Db, db_mutex: *std.Io.Mutex, req: *std.http.Server.Request) !void {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try writeActivityJsonWithLock(gpa, io, db, db_mutex, cfg.courses_dir, &aw.writer);
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handleHeartbeat(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, db: *sqlite.Db, db_mutex: *std.Io.Mutex, req: *std.http.Server.Request) !void {
    const body = try http_server.readRequestBody(gpa, req, 4 * 1024);
    defer gpa.free(body);
    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return;
    };
    defer parsed.deinit();
    const course_id = json_util.getObjString(parsed.value, "course_id") orelse "";
    if (!course_svc.isSafeId(course_id)) {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_COURSE_ID", "Invalid course id", null);
        return;
    }
    // Only count time for courses that exist.
    const cdir = try std.fs.path.join(gpa, &.{ cfg.courses_dir, course_id, "course.json" });
    defer gpa.free(cdir);
    std.Io.Dir.cwd().access(io, cdir, .{}) catch {
        try http_server.sendError(gpa, req, .not_found, "COURSE_NOT_FOUND", "Course not found", course_id);
        return;
    };
    const seconds = json_util.getObjInt(parsed.value, "seconds") orelse 0;
    {
        db_mutex.lockUncancelable(io);
        defer db_mutex.unlock(io);
        try addStudySeconds(db, course_id, seconds);
    }
    try http_server.sendJson(req, .ok, "{\"ok\":true}");
}

test "study time accumulates per day and clamps" {
    var db = try sqlite.Db.open(":memory:");
    defer db.close();
    try addStudySeconds(&db, "c1", 60);
    try addStudySeconds(&db, "c1", 10_000);
    try addStudySeconds(&db, "c1", -5);
    var st = try db.prepare("SELECT SUM(seconds) FROM study_time WHERE course_id = 'c1';");
    defer st.deinit();
    try std.testing.expect(try st.step());
    try std.testing.expectEqual(@as(i64, 60 + MAX_HEARTBEAT_SECONDS), st.colInt(0));
}
