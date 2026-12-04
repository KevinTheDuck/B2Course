//! Per-course review state kept outside the course folder (so drafts and git stay clean):
//! anchored review comments and chapter approvals, in `<data>/authoring/<course_id>.json`.
//! Shared by the HTTP API (the app) and the MCP server (agents resolve comments they addressed).
const std = @import("std");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");

pub const Comment = struct {
    id: []const u8,
    chapter_id: []const u8,
    step_id: []const u8,
    quote: []const u8,
    body: []const u8,
    /// open | resolved
    status: []const u8,
    resolution: []const u8,
    created_ms: i64,
};

/// Owns all strings through an arena.
pub const State = struct {
    arena: std.heap.ArenaAllocator,
    comments: std.ArrayList(Comment) = .empty,
    approved: std.StringArrayHashMapUnmanaged(i64) = .empty,
    next_id: u64 = 1,

    pub fn deinit(self: *State) void {
        self.arena.deinit();
    }

    fn a(self: *State) Allocator {
        return self.arena.allocator();
    }

    pub fn statePath(gpa: Allocator, data_dir: []const u8, course_id: []const u8) ![]u8 {
        const name = try std.fmt.allocPrint(gpa, "{s}.json", .{course_id});
        defer gpa.free(name);
        return std.fs.path.join(gpa, &.{ data_dir, "authoring", name });
    }

    pub fn load(gpa: Allocator, io: std.Io, data_dir: []const u8, course_id: []const u8) !State {
        var st: State = .{ .arena = .init(gpa) };
        errdefer st.deinit();
        const p = try statePath(gpa, data_dir, course_id);
        defer gpa.free(p);
        const raw = std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(16 * 1024 * 1024)) catch return st;
        defer gpa.free(raw);
        var parsed = std.json.parseFromSlice(std.json.Value, gpa, raw, .{}) catch return st;
        defer parsed.deinit();
        const v = parsed.value;
        const al = st.a();
        st.next_id = @intCast(@max(1, json_util.getObjInt(v, "next_id") orelse 1));
        for (json_util.getObjArray(v, "comments") orelse &.{}) |c| {
            try st.comments.append(al, .{
                .id = try al.dupe(u8, json_util.getObjString(c, "id") orelse continue),
                .chapter_id = try al.dupe(u8, json_util.getObjString(c, "chapter_id") orelse ""),
                .step_id = try al.dupe(u8, json_util.getObjString(c, "step_id") orelse ""),
                .quote = try al.dupe(u8, json_util.getObjString(c, "quote") orelse ""),
                .body = try al.dupe(u8, json_util.getObjString(c, "body") orelse ""),
                .status = try al.dupe(u8, json_util.getObjString(c, "status") orelse "open"),
                .resolution = try al.dupe(u8, json_util.getObjString(c, "resolution") orelse ""),
                .created_ms = json_util.getObjInt(c, "created_ms") orelse 0,
            });
        }
        if (v.object.get("approved")) |ap| if (ap == .object) {
            var it = ap.object.iterator();
            while (it.next()) |e| {
                const ms: i64 = switch (e.value_ptr.*) {
                    .integer => |i| i,
                    else => 0,
                };
                try st.approved.put(al, try al.dupe(u8, e.key_ptr.*), ms);
            }
        };
        return st;
    }

    pub fn save(self: *State, gpa: Allocator, io: std.Io, data_dir: []const u8, course_id: []const u8) !void {
        const p = try statePath(gpa, data_dir, course_id);
        defer gpa.free(p);
        if (std.fs.path.dirname(p)) |d| try std.Io.Dir.cwd().createDirPath(io, d);
        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();
        const w = &aw.writer;
        try w.print("{{\"next_id\":{d},\"comments\":", .{self.next_id});
        try self.writeComments(w, "", false);
        try w.writeAll(",\"approved\":{");
        for (self.approved.keys(), self.approved.values(), 0..) |k, ms, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, k);
            try w.print(":{d}", .{ms});
        }
        try w.writeAll("}}\n");
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = aw.writer.buffered() });
    }

    pub fn addComment(self: *State, chapter_id: []const u8, step_id: []const u8, quote: []const u8, body: []const u8, now_ms: i64) !Comment {
        const al = self.a();
        const c: Comment = .{
            .id = try std.fmt.allocPrint(al, "c{d}", .{self.next_id}),
            .chapter_id = try al.dupe(u8, chapter_id),
            .step_id = try al.dupe(u8, step_id),
            .quote = try al.dupe(u8, quote[0..@min(quote.len, 2000)]),
            .body = try al.dupe(u8, body[0..@min(body.len, 8000)]),
            .status = "open",
            .resolution = "",
            .created_ms = now_ms,
        };
        self.next_id += 1;
        try self.comments.append(al, c);
        // A new comment re-opens the chapter for review.
        _ = self.approved.swapRemove(chapter_id);
        return c;
    }

    pub fn setStatus(self: *State, id: []const u8, status: []const u8, resolution: []const u8) bool {
        for (self.comments.items) |*c| {
            if (!std.mem.eql(u8, c.id, id)) continue;
            c.status = self.a().dupe(u8, status) catch return false;
            c.resolution = self.a().dupe(u8, resolution[0..@min(resolution.len, 4000)]) catch return false;
            return true;
        }
        return false;
    }

    pub fn deleteComment(self: *State, id: []const u8) bool {
        for (self.comments.items, 0..) |c, i| {
            if (std.mem.eql(u8, c.id, id)) {
                _ = self.comments.orderedRemove(i);
                return true;
            }
        }
        return false;
    }

    pub fn openCount(self: *State, chapter_id: []const u8) usize {
        var n: usize = 0;
        for (self.comments.items) |c| {
            if (std.mem.eql(u8, c.chapter_id, chapter_id) and std.mem.eql(u8, c.status, "open")) n += 1;
        }
        return n;
    }

    /// `chapter_filter` empty = all chapters. `open_only` hides resolved comments.
    pub fn writeComments(self: *State, w: *std.Io.Writer, chapter_filter: []const u8, open_only: bool) !void {
        try w.writeByte('[');
        var first = true;
        for (self.comments.items) |c| {
            if (chapter_filter.len > 0 and !std.mem.eql(u8, c.chapter_id, chapter_filter)) continue;
            if (open_only and !std.mem.eql(u8, c.status, "open")) continue;
            if (!first) try w.writeByte(',');
            first = false;
            try writeComment(c, w);
        }
        try w.writeByte(']');
    }
};

pub fn writeComment(c: Comment, w: *std.Io.Writer) !void {
    try w.writeAll("{\"id\":");
    try json_util.writeJsonString(w, c.id);
    try w.writeAll(",\"chapter_id\":");
    try json_util.writeJsonString(w, c.chapter_id);
    try w.writeAll(",\"step_id\":");
    try json_util.writeJsonString(w, c.step_id);
    try w.writeAll(",\"quote\":");
    try json_util.writeJsonString(w, c.quote);
    try w.writeAll(",\"body\":");
    try json_util.writeJsonString(w, c.body);
    try w.writeAll(",\"status\":");
    try json_util.writeJsonString(w, c.status);
    try w.writeAll(",\"resolution\":");
    try json_util.writeJsonString(w, c.resolution);
    try w.print(",\"created_ms\":{d}}}", .{c.created_ms});
}

test "comments roundtrip and approval reset" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const dir = "/tmp/b2c_test_authoring_state";
    std.Io.Dir.cwd().deleteTree(io, dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, dir) catch {};

    var st = try State.load(gpa, io, dir, "demo");
    try st.approved.put(st.arena.allocator(), "ch1", 5);
    const c = try st.addComment("ch1", "s1", "quoted", "Please clarify", 10);
    var id_buf: [16]u8 = undefined;
    const id = id_buf[0..c.id.len];
    @memcpy(id, c.id);
    try std.testing.expect(!st.approved.contains("ch1"));
    try std.testing.expectEqual(@as(usize, 1), st.openCount("ch1"));
    try st.save(gpa, io, dir, "demo");
    st.deinit();

    var st2 = try State.load(gpa, io, dir, "demo");
    defer st2.deinit();
    try std.testing.expect(st2.setStatus(id, "resolved", "done"));
    try std.testing.expectEqual(@as(usize, 0), st2.openCount("ch1"));
}
