//! Updates for courses that live in a Git repository (imported with Clone Git, or an author's own
//! checkout in the courses folder).
//!
//! Checking fetches the branch the copy tracks and compares it with what is checked out. Nothing in
//! the folder changes. Updating moves the copy to the fetched commit:
//!   - a shallow copy (what Clone Git makes) is reset to it, since nobody commits there;
//!   - a full checkout is only fast-forwarded, so an author's own commits are never dropped.
//! Either way a copy whose tracked files were edited is left alone (untracked files never count:
//! they survive both). Learners' work lives in the data folder, not here.
const std = @import("std");
const Allocator = std.mem.Allocator;
const service = @import("../courses/service.zig");

pub const State = enum {
    up_to_date,
    available,
    /// Tracked files were edited here, so it is not updated.
    local_changes,
    /// This copy has commits the repository doesn't (an author's checkout).
    ahead,
    /// Both have commits the other lacks; a full checkout, so it is not touched.
    diverged,
    /// Not on a branch that tracks a remote one.
    no_upstream,
    /// The repository wants credentials: private, and no (working) access token was given.
    needs_token,
    failed,
};

pub const Status = struct {
    course_id: []const u8,
    state: State,
    /// Commits behind; 0 when unknown (a shallow copy can't count them).
    behind: u32 = 0,
    current: []const u8 = "",
    latest: []const u8 = "",
    latest_subject: []const u8 = "",
    /// ISO 8601 commit date of `latest`.
    latest_date: []const u8 = "",
    message: []const u8 = "",
    /// Set by `update` when it moved the copy forward.
    updated: bool = false,

    pub fn writeJson(self: Status, w: *std.Io.Writer) !void {
        const json_util = @import("../../core/json_util.zig");
        try w.writeAll("{\"course_id\":");
        try json_util.writeJsonString(w, self.course_id);
        try w.print(",\"state\":\"{s}\",\"behind\":{d},\"current\":", .{ @tagName(self.state), self.behind });
        try json_util.writeJsonString(w, self.current);
        try w.writeAll(",\"latest\":");
        try json_util.writeJsonString(w, self.latest);
        try w.writeAll(",\"latest_subject\":");
        try json_util.writeJsonString(w, self.latest_subject);
        try w.writeAll(",\"latest_date\":");
        try json_util.writeJsonString(w, self.latest_date);
        try w.writeAll(",\"message\":");
        try json_util.writeJsonString(w, self.message);
        try w.writeByte('}');
    }
};

const fetch_timeout_s = 90;
const local_timeout_s = 30;

/// One git command in `dir`. The result lives in `a`.
fn git(a: Allocator, io: std.Io, dir: []const u8, args: []const []const u8, remote_url: []const u8, token: []const u8, timeout_s: i64) !service.GitResult {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(a, &.{ "git", "-C", dir });
    try argv.appendSlice(a, args);
    return service.runGitCapture(a, io, argv.items, remote_url, token, timeout_s);
}

fn gitOut(a: Allocator, io: std.Io, dir: []const u8, args: []const []const u8) ?[]const u8 {
    const r = git(a, io, dir, args, "", "", local_timeout_s) catch return null;
    return if (r.code == 0) r.out else null;
}

pub fn isGitCopy(io: std.Io, dir: []const u8) bool {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const p = std.fmt.bufPrint(&buf, "{s}{c}.git", .{ dir, std.fs.path.sep }) catch return false;
    _ = std.Io.Dir.cwd().statFile(io, p, .{}) catch return false;
    return true;
}

const Fetched = struct {
    shallow: bool,
    upstream: []const u8,
};

/// Fetches the tracked branch. A shallow copy fetches only the newest commit, so it stays small.
fn fetchUpstream(a: Allocator, io: std.Io, dir: []const u8, token: []const u8, status: *Status) !?Fetched {
    const upstream = gitOut(a, io, dir, &.{ "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}" }) orelse {
        status.state = .no_upstream;
        status.message = "This course can't be updated online.";
        return null;
    };
    const slash = std.mem.indexOfScalar(u8, upstream, '/') orelse {
        status.state = .no_upstream;
        return null;
    };
    const remote = upstream[0..slash];
    const branch = upstream[slash + 1 ..];
    const shallow = if (gitOut(a, io, dir, &.{ "rev-parse", "--is-shallow-repository" })) |o| std.mem.eql(u8, o, "true") else false;
    const url = gitOut(a, io, dir, &.{ "remote", "get-url", remote }) orelse "";

    var args: std.ArrayList([]const u8) = .empty;
    try args.appendSlice(a, &.{ "fetch", "--quiet", "--no-tags" });
    if (shallow) try args.appendSlice(a, &.{ "--depth", "1" });
    try args.appendSlice(a, &.{ remote, try std.fmt.allocPrint(a, "+refs/heads/{s}:refs/remotes/{s}", .{ branch, upstream }) });
    const r = git(a, io, dir, args.items, url, token, fetch_timeout_s) catch |err| {
        status.state = .failed;
        status.message = if (err == error.GitUnavailable) "Install Git to update this course." else "Couldn't check for updates.";
        return null;
    };
    if (r.code != 0) {
        if (needsSignIn(r.out)) {
            status.state = .needs_token;
            status.message = if (token.len == 0) "This course is private. Add an access token to update it." else "This access token can't open the course.";
        } else {
            status.state = .failed;
            status.message = "Couldn't check for updates. Check your internet connection.";
        }
        return null;
    }
    return .{ .shallow = shallow, .upstream = upstream };
}

/// What git prints when the server wants credentials (it may not tell "private" from "missing").
fn needsSignIn(stderr: []const u8) bool {
    const signs = [_][]const u8{ "Authentication failed", "could not read Username", "terminal prompts disabled", "Repository not found", "could not be found", "401", "403", "Permission denied", "access denied", "Access denied" };
    for (signs) |sign| if (std.mem.indexOf(u8, stderr, sign) != null) return true;
    return false;
}

fn hasTrackedChanges(a: Allocator, io: std.Io, dir: []const u8) bool {
    const out = gitOut(a, io, dir, &.{ "status", "--porcelain", "--untracked-files=no" }) orelse return true;
    return out.len > 0;
}

fn isAncestor(a: Allocator, io: std.Io, dir: []const u8, older: []const u8, newer: []const u8) bool {
    const r = git(a, io, dir, &.{ "merge-base", "--is-ancestor", older, newer }, "", "", local_timeout_s) catch return false;
    return r.code == 0;
}

/// Fetches and compares; changes nothing in the working tree. The result lives in `a`.
pub fn check(a: Allocator, io: std.Io, course_id: []const u8, dir: []const u8, token: []const u8) !Status {
    var status: Status = .{ .course_id = course_id, .state = .up_to_date };
    const f = (try fetchUpstream(a, io, dir, token, &status)) orelse return status;

    const head = gitOut(a, io, dir, &.{ "rev-parse", "HEAD" }) orelse "";
    const up = gitOut(a, io, dir, &.{ "rev-parse", f.upstream }) orelse "";
    status.current = head[0..@min(head.len, 12)];
    status.latest = up[0..@min(up.len, 12)];
    if (gitOut(a, io, dir, &.{ "log", "-1", "--format=%s%n%cI", f.upstream })) |info| {
        var it = std.mem.splitScalar(u8, info, '\n');
        status.latest_subject = it.next() orelse "";
        status.latest_date = it.next() orelse "";
    }
    if (std.mem.eql(u8, head, up)) return status;

    if (f.shallow) {
        status.state = .available;
    } else if (isAncestor(a, io, dir, head, up)) {
        status.state = .available;
        const range = try std.fmt.allocPrint(a, "HEAD..{s}", .{f.upstream});
        if (gitOut(a, io, dir, &.{ "rev-list", "--count", range })) |n| status.behind = std.fmt.parseInt(u32, n, 10) catch 0;
    } else if (isAncestor(a, io, dir, up, head)) {
        status.state = .ahead;
        status.message = "This course was changed on this computer.";
        return status;
    } else {
        status.state = .diverged;
        status.message = "This course was changed on this computer, so it can't be updated automatically.";
        return status;
    }
    if (hasTrackedChanges(a, io, dir)) {
        status.state = .local_changes;
        status.message = "This course was changed on this computer, so it can't be updated automatically.";
    }
    return status;
}

pub const UpdateError = error{ UpdateUnavailable, NeedsToken, LocalChanges, NotFastForward, GitFailed };

/// Fetches and moves the copy to the newest commit of its branch. Returns the status it acted on
/// (state `up_to_date` when there was nothing to do).
pub fn update(a: Allocator, io: std.Io, course_id: []const u8, dir: []const u8, token: []const u8) !Status {
    var status = try check(a, io, course_id, dir, token);
    switch (status.state) {
        .up_to_date => return status,
        .available => {},
        .local_changes => return error.LocalChanges,
        .ahead, .diverged => return error.NotFastForward,
        .needs_token => return error.NeedsToken,
        .no_upstream, .failed => return error.UpdateUnavailable,
    }
    const shallow = if (gitOut(a, io, dir, &.{ "rev-parse", "--is-shallow-repository" })) |o| std.mem.eql(u8, o, "true") else false;
    const args: []const []const u8 = if (shallow)
        &.{ "reset", "--hard", "--quiet", "@{u}" }
    else
        &.{ "merge", "--ff-only", "--quiet", "@{u}" };
    const r = try git(a, io, dir, args, "", "", local_timeout_s);
    if (r.code != 0) {
        status.message = r.out;
        return error.GitFailed;
    }
    status.state = .up_to_date;
    status.current = status.latest;
    status.behind = 0;
    status.updated = true;
    return status;
}

// ---- cache of the last check, so opening the app doesn't fetch every course each time ----

const Cached = struct {
    arena: std.heap.ArenaAllocator,
    list: []Status,
    checked_at: i64,
};

var cache: ?Cached = null;
var cache_mutex: std.Io.Mutex = .init;
/// One check or update at a time: git locks the repository, and two fetches would race.
var work_mutex: std.Io.Mutex = .init;

pub const max_age_s: i64 = 6 * 60 * 60;

pub fn nowSeconds(io: std.Io) i64 {
    return @intCast(@divTrunc(std.Io.Timestamp.now(io, .real).toMilliseconds(), 1000));
}

/// Checks every Git course in `courses_dir` (or returns the last result when younger than
/// `max_age_s` and `refresh` is false), as `{"checked_at":…,"courses":[…]}`.
pub fn checkAllJson(gpa: Allocator, a: Allocator, io: std.Io, courses_dir: []const u8, refresh: bool) ![]const u8 {
    work_mutex.lockUncancelable(io);
    defer work_mutex.unlock(io);
    const now = nowSeconds(io);
    {
        cache_mutex.lockUncancelable(io);
        defer cache_mutex.unlock(io);
        if (!refresh) if (cache) |c| if (now - c.checked_at < max_age_s) return writeList(a, c.list, c.checked_at);
    }

    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const ca = arena.allocator();
    var list: std.ArrayList(Status) = .empty;
    var dir = std.Io.Dir.cwd().openDir(io, courses_dir, .{ .iterate = true }) catch return writeList(a, &.{}, now);
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (e.kind != .directory or e.name.len == 0 or e.name[0] == '.' or !service.isSafeId(e.name)) continue;
        const path = try std.fs.path.join(ca, &.{ courses_dir, e.name });
        if (!isGitCopy(io, path)) continue;
        try list.append(ca, try check(ca, io, try ca.dupe(u8, e.name), path, ""));
    }
    std.mem.sortUnstable(Status, list.items, {}, struct {
        fn lt(_: void, x: Status, y: Status) bool {
            return std.mem.lessThan(u8, x.course_id, y.course_id);
        }
    }.lt);

    cache_mutex.lockUncancelable(io);
    defer cache_mutex.unlock(io);
    if (cache) |*c| c.arena.deinit();
    cache = .{ .arena = arena, .list = list.items, .checked_at = now };
    return writeList(a, list.items, now);
}

fn writeList(a: Allocator, list: []const Status, checked_at: i64) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.print("{{\"checked_at\":{d},\"courses\":[", .{checked_at});
    for (list, 0..) |s, i| {
        if (i > 0) try w.writeByte(',');
        try s.writeJson(w);
    }
    try w.writeAll("]}");
    return aw.writer.buffered();
}

/// `update`, holding the same lock as the checks, and recording the result in the cache.
pub fn updateLocked(a: Allocator, io: std.Io, course_id: []const u8, dir: []const u8, token: []const u8) !Status {
    work_mutex.lockUncancelable(io);
    defer work_mutex.unlock(io);
    const result = try update(a, io, course_id, dir, token);
    forget(io, course_id);
    return result;
}

/// Drops a course from the cached check (after it was updated or deleted).
pub fn forget(io: std.Io, course_id: []const u8) void {
    cache_mutex.lockUncancelable(io);
    defer cache_mutex.unlock(io);
    const c = &(cache orelse return);
    for (c.list) |*s| if (std.mem.eql(u8, s.course_id, course_id)) {
        s.state = .up_to_date;
        s.current = s.latest;
        s.behind = 0;
        s.message = "";
    };
}

// ---- tests: a real repository, a shallow clone of it and a full one ----

fn run(a: Allocator, io: std.Io, argv: []const []const u8) !void {
    const r = try service.runGitCapture(a, io, argv, "", "", 30);
    if (r.code != 0) {
        std.debug.print("git failed: {s}\n", .{r.out});
        return error.GitFailed;
    }
}

test "course updates: shallow clone, full clone, local edits" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    const origin = try std.fs.path.join(a, &.{ root, "origin" });
    const shallow = try std.fs.path.join(a, &.{ root, "shallow" });
    const full = try std.fs.path.join(a, &.{ root, "full" });
    const origin_url = try std.fmt.allocPrint(a, "file://{s}", .{origin});

    // git needs an identity to commit; keep it local to these repositories.
    const id: []const []const u8 = &.{ "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false" };
    try run(a, io, &.{ "git", "init", "-q", "-b", "main", origin });
    try tmp.dir.writeFile(io, .{ .sub_path = "origin/course.json", .data = "{\"id\":\"c\"}\n" });
    try run(a, io, &.{ "git", "-C", origin, "add", "." });
    try run(a, io, try std.mem.concat(a, []const u8, &.{ &.{ "git", "-C", origin }, id, &.{ "commit", "-q", "-m", "one" } }));
    try run(a, io, &.{ "git", "clone", "-q", "--depth", "1", origin_url, shallow });
    try run(a, io, &.{ "git", "clone", "-q", origin, full });

    try std.testing.expectEqual(State.up_to_date, (try check(a, io, "c", shallow, "")).state);
    try std.testing.expectEqual(State.up_to_date, (try check(a, io, "c", full, "")).state);

    try tmp.dir.writeFile(io, .{ .sub_path = "origin/course.json", .data = "{\"id\":\"c\",\"v\":2}\n" });
    try run(a, io, try std.mem.concat(a, []const u8, &.{ &.{ "git", "-C", origin }, id, &.{ "commit", "-q", "-am", "two" } }));

    var s = try check(a, io, "c", shallow, "");
    try std.testing.expectEqual(State.available, s.state);
    try std.testing.expectEqualStrings("two", s.latest_subject);
    s = try check(a, io, "c", full, "");
    try std.testing.expectEqual(State.available, s.state);
    try std.testing.expectEqual(@as(u32, 1), s.behind);

    // An edited tracked file blocks the update; an untracked one doesn't.
    try tmp.dir.writeFile(io, .{ .sub_path = "full/course.json", .data = "edited\n" });
    try std.testing.expectEqual(State.local_changes, (try check(a, io, "c", full, "")).state);
    try std.testing.expectError(error.LocalChanges, update(a, io, "c", full, ""));
    try run(a, io, &.{ "git", "-C", full, "checkout", "-q", "--", "course.json" });
    try tmp.dir.writeFile(io, .{ .sub_path = "shallow/notes.txt", .data = "mine\n" });

    try std.testing.expectEqual(State.up_to_date, (try update(a, io, "c", shallow, "")).state);
    try std.testing.expectEqual(State.up_to_date, (try update(a, io, "c", full, "")).state);
    const got = try tmp.dir.readFileAlloc(io, "shallow/course.json", a, .limited(1024));
    try std.testing.expectEqualStrings("{\"id\":\"c\",\"v\":2}\n", got);
    _ = try tmp.dir.statFile(io, "shallow/notes.txt", .{});
    try std.testing.expectEqual(State.up_to_date, (try check(a, io, "c", shallow, "")).state);

    // A commit made in the full checkout puts it ahead; it is never reset.
    try tmp.dir.writeFile(io, .{ .sub_path = "full/extra.txt", .data = "x\n" });
    try run(a, io, &.{ "git", "-C", full, "add", "." });
    try run(a, io, try std.mem.concat(a, []const u8, &.{ &.{ "git", "-C", full }, id, &.{ "commit", "-q", "-m", "mine" } }));
    try std.testing.expectEqual(State.ahead, (try check(a, io, "c", full, "")).state);
}
