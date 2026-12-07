//! Reported limitations: things B2Course met but does not support yet (an unknown install type, an
//! archive format, a lesson feature an agent needed, a platform gap…). Agents report them with the
//! `report_limitation` MCP tool and the host records what it had to ignore, so unknown edge cases
//! become a visible to-do list instead of silent workarounds.
//!
//! Stored in `<data>/limitations.json`. Both the server and the MCP process (a separate process)
//! write it, so every change is read-modify-write followed by an atomic rename.
const std = @import("std");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");

pub const areas = [_][]const u8{ "dependencies", "plugins", "runner", "lesson-format", "authoring", "platform", "app", "other" };

pub const Entry = struct {
    id: []const u8 = "",
    status: []const u8 = "open",
    /// "agent:plugin", "agent:author", "agent:tutor", "deps", …
    source: []const u8,
    area: []const u8,
    summary: []const u8,
    details: []const u8 = "",
    workaround: []const u8 = "",
    /// Where it happened, e.g. "course professional-cpp-6e" or "plugin go-runner".
    context: []const u8 = "",
    first_seen: i64 = 0,
    last_seen: i64 = 0,
    count: u32 = 1,
};

var mutex: std.Io.Mutex = .init;

fn pathAlloc(a: Allocator, data_dir: []const u8) ![]u8 {
    return std.fs.path.join(a, &.{ data_dir, "limitations.json" });
}

fn nowSec(io: std.Io) i64 {
    return @intCast(@divTrunc(std.Io.Timestamp.now(io, .real).toMilliseconds(), 1000));
}

fn clip(s: []const u8, max: usize) []const u8 {
    if (s.len <= max) return s;
    var n = max;
    while (n > 0 and (s[n] & 0xC0) == 0x80) n -= 1; // don't cut a UTF-8 sequence
    return s[0..n];
}

pub fn load(a: Allocator, io: std.Io, data_dir: []const u8) ![]Entry {
    const path = try pathAlloc(a, data_dir);
    const raw = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(4 * 1024 * 1024)) catch return &.{};
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, raw, .{}) catch return &.{};
    var out: std.ArrayList(Entry) = .empty;
    for (json_util.getObjArray(root, "items") orelse &.{}) |it| {
        const s = struct {
            fn f(v: std.json.Value, k: []const u8) []const u8 {
                return json_util.getObjString(v, k) orelse "";
            }
        }.f;
        if (s(it, "id").len == 0 or s(it, "summary").len == 0) continue;
        try out.append(a, .{
            .id = s(it, "id"),
            .status = if (std.mem.eql(u8, s(it, "status"), "dismissed")) "dismissed" else "open",
            .source = s(it, "source"),
            .area = s(it, "area"),
            .summary = s(it, "summary"),
            .details = s(it, "details"),
            .workaround = s(it, "workaround"),
            .context = s(it, "context"),
            .first_seen = json_util.getObjInt(it, "first_seen") orelse 0,
            .last_seen = json_util.getObjInt(it, "last_seen") orelse 0,
            .count = @intCast(@max(1, @min(json_util.getObjInt(it, "count") orelse 1, std.math.maxInt(u32)))),
        });
    }
    return out.toOwnedSlice(a);
}

pub fn writeEntry(w: *std.Io.Writer, e: Entry) !void {
    try w.writeAll("{\"id\":");
    try json_util.writeJsonString(w, e.id);
    inline for (.{ "status", "source", "area", "summary", "details", "workaround", "context" }) |k| {
        try w.writeAll(",\"" ++ k ++ "\":");
        try json_util.writeJsonString(w, @field(e, k));
    }
    try w.print(",\"first_seen\":{d},\"last_seen\":{d},\"count\":{d}}}", .{ e.first_seen, e.last_seen, e.count });
}

fn save(a: Allocator, io: std.Io, data_dir: []const u8, list: []const Entry) !void {
    var aw: std.Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.writeAll("{\n  \"items\": [");
    for (list, 0..) |e, i| {
        try w.writeAll(if (i > 0) ",\n    " else "\n    ");
        try writeEntry(w, e);
    }
    try w.writeAll("\n  ]\n}\n");
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, data_dir);
    const path = try pathAlloc(a, data_dir);
    var rnd: [4]u8 = undefined;
    io.random(&rnd);
    const tmp = try std.fmt.allocPrint(a, "{s}.{x}.tmp", .{ path, rnd });
    try cwd.writeFile(io, .{ .sub_path = tmp, .data = aw.writer.buffered() });
    try cwd.rename(tmp, cwd, path, io);
}

pub const max_items = 500;

/// Records `e`. The same area + summary + context counts as one entry: it is reopened if it was
/// dismissed, its last_seen updated and, when `bump`, its count increased. Returns the entry id.
pub fn report(a: Allocator, io: std.Io, data_dir: []const u8, e_in: Entry, bump: bool) ![]const u8 {
    var e = e_in;
    e.summary = clip(std.mem.trim(u8, e.summary, " \r\n\t"), 300);
    e.details = clip(e.details, 4000);
    e.workaround = clip(e.workaround, 2000);
    e.context = clip(e.context, 300);
    e.source = clip(e.source, 64);
    if (e.summary.len == 0) return error.MissingSummary;
    var known_area = false;
    for (areas) |ar| if (std.mem.eql(u8, ar, e.area)) {
        known_area = true;
    };
    if (!known_area) e.area = "other";

    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    const list = try load(a, io, data_dir);
    var next: std.ArrayList(Entry) = .empty;
    try next.appendSlice(a, list);
    const now = nowSec(io);
    for (next.items) |*x| {
        if (std.mem.eql(u8, x.area, e.area) and std.mem.eql(u8, x.summary, e.summary) and std.mem.eql(u8, x.context, e.context)) {
            const changed = bump or !std.mem.eql(u8, x.status, "open");
            if (!changed) return x.id; // nothing new: don't rewrite the file on every check
            x.status = "open";
            x.last_seen = now;
            if (bump) x.count +|= 1;
            if (e.details.len > 0) x.details = e.details;
            if (e.workaround.len > 0) x.workaround = e.workaround;
            try save(a, io, data_dir, next.items);
            return x.id;
        }
    }
    var rnd: [6]u8 = undefined;
    io.random(&rnd);
    e.id = try std.fmt.allocPrint(a, "lim-{x}", .{rnd});
    e.status = "open";
    e.first_seen = now;
    e.last_seen = now;
    e.count = 1;
    try next.append(a, e);
    // Keep the file bounded: drop the oldest dismissed entries first, then the oldest open ones.
    while (next.items.len > max_items) {
        var victim: usize = 0;
        var found_dismissed = false;
        for (next.items, 0..) |x, i| if (std.mem.eql(u8, x.status, "dismissed")) {
            victim = i;
            found_dismissed = true;
            break;
        };
        if (!found_dismissed) victim = 0;
        _ = next.orderedRemove(victim);
    }
    try save(a, io, data_dir, next.items);
    return e.id;
}

/// Marks an entry dismissed (it reopens if reported again). Returns false when unknown.
pub fn dismiss(a: Allocator, io: std.Io, data_dir: []const u8, id: []const u8) !bool {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    const list = try load(a, io, data_dir);
    var found = false;
    for (list) |*x| if (std.mem.eql(u8, x.id, id)) {
        x.status = "dismissed";
        found = true;
    };
    if (found) try save(a, io, data_dir, list);
    return found;
}

/// `{"open":n,"items":[…]}`, newest first; dismissed entries only when `include_dismissed`.
pub fn listJson(a: Allocator, io: std.Io, data_dir: []const u8, include_dismissed: bool) ![]u8 {
    const list = try load(a, io, data_dir);
    std.mem.sort(Entry, list, {}, struct {
        fn lt(_: void, x: Entry, y: Entry) bool {
            return x.last_seen > y.last_seen;
        }
    }.lt);
    var open: usize = 0;
    for (list) |x| if (std.mem.eql(u8, x.status, "open")) {
        open += 1;
    };
    var aw: std.Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.print("{{\"open\":{d},\"items\":[", .{open});
    var first = true;
    for (list) |x| {
        if (!include_dismissed and !std.mem.eql(u8, x.status, "open")) continue;
        if (!first) try w.writeByte(',');
        first = false;
        try writeEntry(w, x);
    }
    try w.writeAll("]}");
    return aw.toOwnedSlice();
}

test "limitations dedupe, reopen when reported again, and dismiss" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", a);

    const e: Entry = .{ .source = "agent:plugin", .area = "dependencies", .summary = "No .msi installer support", .context = "plugin dotnet-runner" };
    const id1 = try report(a, io, dir, e, true);
    const id2 = try report(a, io, dir, e, true);
    try std.testing.expectEqualStrings(id1, id2);
    _ = try report(a, io, dir, .{ .source = "deps", .area = "nonsense", .summary = "Other thing" }, false);

    var list = try load(a, io, dir);
    try std.testing.expectEqual(@as(usize, 2), list.len);
    try std.testing.expectEqual(@as(u32, 2), list[0].count);
    try std.testing.expectEqualStrings("other", list[1].area);

    try std.testing.expect(try dismiss(a, io, dir, id1));
    const open_json = try listJson(a, io, dir, false);
    try std.testing.expect(std.mem.indexOf(u8, open_json, "\"open\":1") != null);
    _ = try report(a, io, dir, e, false); // seen again: reopened
    list = try load(a, io, dir);
    try std.testing.expectEqualStrings("open", list[0].status);
}
