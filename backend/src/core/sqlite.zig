const std = @import("std");
const Allocator = std.mem.Allocator;

pub const c = struct {
    pub const sqlite3 = opaque {};
    pub const sqlite3_stmt = opaque {};
    pub const sqlite3_destructor_type = ?*const fn (?*anyopaque) callconv(.c) void;

    pub const SQLITE_OK: c_int = 0;
    pub const SQLITE_ROW: c_int = 100;
    pub const SQLITE_DONE: c_int = 101;

    pub extern "c" fn sqlite3_open(filename: [*:0]const u8, ppDb: *?*sqlite3) c_int;
    pub extern "c" fn sqlite3_close(db: *sqlite3) c_int;
    pub extern "c" fn sqlite3_exec(
        db: *sqlite3,
        sql: [*:0]const u8,
        callback: ?*const anyopaque,
        arg: ?*anyopaque,
        errmsg: *?[*:0]u8,
    ) c_int;
    pub extern "c" fn sqlite3_free(ptr: ?*anyopaque) void;
    pub extern "c" fn sqlite3_errmsg(db: *sqlite3) ?[*:0]const u8;
    pub extern "c" fn sqlite3_prepare_v2(
        db: *sqlite3,
        zSql: [*]const u8,
        nByte: c_int,
        ppStmt: *?*sqlite3_stmt,
        pzTail: ?*[*]const u8,
    ) c_int;
    pub extern "c" fn sqlite3_step(stmt: *sqlite3_stmt) c_int;
    pub extern "c" fn sqlite3_finalize(stmt: *sqlite3_stmt) c_int;
    pub extern "c" fn sqlite3_bind_text(
        stmt: *sqlite3_stmt,
        index: c_int,
        value: [*]const u8,
        n: c_int,
        /// Declared as an integer: SQLITE_TRANSIENT is the sentinel -1, which isn't a valid
        /// (aligned) function pointer on every target. Same size and register as a pointer.
        destructor: isize,
    ) c_int;
    pub extern "c" fn sqlite3_bind_int64(stmt: *sqlite3_stmt, index: c_int, value: i64) c_int;
    pub extern "c" fn sqlite3_column_text(stmt: *sqlite3_stmt, iCol: c_int) ?[*]const u8;
    pub extern "c" fn sqlite3_column_bytes(stmt: *sqlite3_stmt, iCol: c_int) c_int;
    pub extern "c" fn sqlite3_column_int64(stmt: *sqlite3_stmt, iCol: c_int) i64;
};

pub const DbError = error{
    SqliteOpenFailed,
    SqliteExecFailed,
    SqlitePrepareFailed,
    SqliteStepFailed,
    SqliteBindFailed,
};

pub const Db = struct {
    handle: *c.sqlite3,

    pub fn open(path_z: [:0]const u8) !Db {
        var db_ptr: ?*c.sqlite3 = null;
        const rc = c.sqlite3_open(path_z.ptr, &db_ptr);
        if (rc != c.SQLITE_OK or db_ptr == null) {
            if (db_ptr) |p| _ = c.sqlite3_close(p);
            return error.SqliteOpenFailed;
        }
        var db: Db = .{ .handle = db_ptr.? };
        errdefer db.close();
        try db.exec("PRAGMA journal_mode=WAL;");
        try db.exec("PRAGMA foreign_keys=ON;");
        try db.migrate();
        return db;
    }

    pub fn close(self: *Db) void {
        _ = c.sqlite3_close(self.handle);
    }

    pub fn exec(self: *Db, sql: [:0]const u8) !void {
        var err_msg: ?[*:0]u8 = null;
        const rc = c.sqlite3_exec(self.handle, sql.ptr, null, null, &err_msg);
        if (err_msg) |m| {
            c.sqlite3_free(m);
        }
        if (rc != c.SQLITE_OK) return error.SqliteExecFailed;
    }

    pub fn prepare(self: *Db, sql: []const u8) !Stmt {
        var stmt_ptr: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(
            self.handle,
            sql.ptr,
            @intCast(sql.len),
            &stmt_ptr,
            null,
        );
        if (rc != c.SQLITE_OK or stmt_ptr == null) {
            return error.SqlitePrepareFailed;
        }
        return .{ .stmt = stmt_ptr.? };
    }

    pub fn lastErrorMessage(self: *Db) []const u8 {
        const msg = c.sqlite3_errmsg(self.handle) orelse return "";
        return std.mem.span(msg);
    }

    fn migrate(self: *Db) !void {
        try self.exec(
            \\CREATE TABLE IF NOT EXISTS step_progress (
            \\  course_id TEXT NOT NULL,
            \\  step_id TEXT NOT NULL,
            \\  completed INTEGER NOT NULL DEFAULT 0,
            \\  updated_at TEXT NOT NULL DEFAULT (datetime('now')),
            \\  PRIMARY KEY (course_id, step_id)
            \\);
            \\CREATE TABLE IF NOT EXISTS check_attempts (
            \\  course_id TEXT NOT NULL,
            \\  check_id TEXT NOT NULL,
            \\  chapter_id TEXT NOT NULL,
            \\  passed INTEGER NOT NULL DEFAULT 0,
            \\  answer_json TEXT NOT NULL DEFAULT '{}',
            \\  updated_at TEXT NOT NULL DEFAULT (datetime('now')),
            \\  PRIMARY KEY (course_id, check_id)
            \\);
            \\CREATE TABLE IF NOT EXISTS exercise_runs (
            \\  id INTEGER PRIMARY KEY AUTOINCREMENT,
            \\  course_id TEXT NOT NULL,
            \\  chapter_id TEXT NOT NULL,
            \\  exercise_id TEXT NOT NULL,
            \\  profile TEXT NOT NULL,
            \\  passed INTEGER NOT NULL DEFAULT 0,
            \\  status TEXT NOT NULL,
            \\  duration_ms INTEGER NOT NULL DEFAULT 0,
            \\  created_at TEXT NOT NULL DEFAULT (datetime('now'))
            \\);
            \\CREATE TABLE IF NOT EXISTS unlocked_hints (
            \\  course_id TEXT NOT NULL,
            \\  exercise_id TEXT NOT NULL,
            \\  unlocked_level INTEGER NOT NULL DEFAULT 0,
            \\  updated_at TEXT NOT NULL DEFAULT (datetime('now')),
            \\  PRIMARY KEY (course_id, exercise_id)
            \\);
            \\CREATE TABLE IF NOT EXISTS interview_attempts (
            \\  course_id TEXT NOT NULL,
            \\  drill_id TEXT NOT NULL,
            \\  chapter_id TEXT NOT NULL,
            \\  answer_text TEXT NOT NULL DEFAULT '',
            \\  checked_rubric_json TEXT NOT NULL DEFAULT '[]',
            \\  confidence INTEGER NOT NULL DEFAULT 3,
            \\  updated_at TEXT NOT NULL DEFAULT (datetime('now')),
            \\  PRIMARY KEY (course_id, drill_id)
            \\);
            \\CREATE TABLE IF NOT EXISTS step_notes (
            \\  course_id TEXT NOT NULL,
            \\  step_id TEXT NOT NULL,
            \\  content TEXT NOT NULL DEFAULT '',
            \\  updated_at TEXT NOT NULL DEFAULT (datetime('now')),
            \\  PRIMARY KEY (course_id, step_id)
            \\);
            \\CREATE TABLE IF NOT EXISTS study_time (
            \\  day TEXT NOT NULL,
            \\  course_id TEXT NOT NULL,
            \\  seconds INTEGER NOT NULL DEFAULT 0,
            \\  updated_at TEXT NOT NULL DEFAULT (datetime('now')),
            \\  PRIMARY KEY (day, course_id)
            \\);
            \\CREATE TABLE IF NOT EXISTS plugin_state (
            \\  plugin_id TEXT NOT NULL,
            \\  state_key TEXT NOT NULL,
            \\  value_json TEXT NOT NULL,
            \\  updated_at TEXT NOT NULL DEFAULT (datetime('now')),
            \\  PRIMARY KEY (plugin_id, state_key)
            \\);
        );
    }
};

pub const Stmt = struct {
    stmt: *c.sqlite3_stmt,

    pub fn deinit(self: *Stmt) void {
        _ = c.sqlite3_finalize(self.stmt);
    }

    pub fn bindText(self: *Stmt, index: c_int, text: []const u8) !void {
        const sqlite_transient: isize = -1; // SQLite copies the text before returning
        const rc = c.sqlite3_bind_text(self.stmt, index, text.ptr, @intCast(text.len), sqlite_transient);
        if (rc != c.SQLITE_OK) return error.SqliteBindFailed;
    }

    pub fn bindInt(self: *Stmt, index: c_int, val: i64) !void {
        const rc = c.sqlite3_bind_int64(self.stmt, index, val);
        if (rc != c.SQLITE_OK) return error.SqliteBindFailed;
    }

    pub fn step(self: *Stmt) !bool {
        const rc = c.sqlite3_step(self.stmt);
        return switch (rc) {
            c.SQLITE_ROW => true,
            c.SQLITE_DONE => false,
            else => error.SqliteStepFailed,
        };
    }

    pub fn colText(self: *Stmt, allocator: Allocator, col: c_int) ![]const u8 {
        const ptr = c.sqlite3_column_text(self.stmt, col);
        const len: usize = @intCast(c.sqlite3_column_bytes(self.stmt, col));
        if (ptr == null or len == 0) return allocator.dupe(u8, "");
        return allocator.dupe(u8, ptr.?[0..len]);
    }

    pub fn colInt(self: *Stmt, col: c_int) i64 {
        return c.sqlite3_column_int64(self.stmt, col);
    }
};

test "sqlite open, migrate, insert and query" {
    var db = try Db.open(":memory:");
    defer db.close();

    var ins = try db.prepare(
        "INSERT INTO step_progress (course_id, step_id, completed) VALUES (?1, ?2, ?3);",
    );
    defer ins.deinit();
    try ins.bindText(1, "cpp-101");
    try ins.bindText(2, "step-1");
    try ins.bindInt(3, 1);
    _ = try ins.step();

    var sel = try db.prepare("SELECT completed FROM step_progress WHERE course_id = ?1 AND step_id = ?2;");
    defer sel.deinit();
    try sel.bindText(1, "cpp-101");
    try sel.bindText(2, "step-1");
    try std.testing.expect(try sel.step());
    try std.testing.expectEqual(@as(i64, 1), sel.colInt(0));
}
