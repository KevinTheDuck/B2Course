const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn writeJsonString(w: *std.Io.Writer, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |c| {
        switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            0x08 => try w.writeAll("\\b"),
            0x0c => try w.writeAll("\\f"),
            else => {
                if (c < 0x20) {
                    try w.print("\\u00{x:0>2}", .{c});
                } else {
                    try w.writeByte(c);
                }
            },
        }
    }
    try w.writeByte('"');
}

pub fn stringifyAlloc(gpa: Allocator, value: anytype) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    var jw: std.json.Stringify = .{
        .writer = &aw.writer,
        .options = .{ .whitespace = .indent_2 },
    };
    try jw.write(value);
    return aw.toOwnedSlice();
}

pub fn getObjString(val: std.json.Value, key: []const u8) ?[]const u8 {
    if (val != .object) return null;
    const entry = val.object.get(key) orelse return null;
    return if (entry == .string) entry.string else null;
}

pub fn getObjInt(val: std.json.Value, key: []const u8) ?i64 {
    if (val != .object) return null;
    const entry = val.object.get(key) orelse return null;
    return switch (entry) {
        .integer => |n| n,
        .float => |f| @intFromFloat(f),
        else => null,
    };
}

pub fn getObjBool(val: std.json.Value, key: []const u8) ?bool {
    if (val != .object) return null;
    const entry = val.object.get(key) orelse return null;
    return if (entry == .bool) entry.bool else null;
}

pub fn getObjArray(val: std.json.Value, key: []const u8) ?[]const std.json.Value {
    if (val != .object) return null;
    const entry = val.object.get(key) orelse return null;
    return if (entry == .array) entry.array.items else null;
}

pub fn cloneStringArray(gpa: Allocator, val: std.json.Value, key: []const u8) ![]const []const u8 {
    const items = getObjArray(val, key) orelse return &.{};
    var list: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (list.items) |s| gpa.free(s);
        list.deinit(gpa);
    }
    for (items) |item| {
        if (item == .string) {
            try list.append(gpa, try gpa.dupe(u8, item.string));
        }
    }
    return list.toOwnedSlice(gpa);
}

test "writeJsonString escapes special chars" {
    const gpa = std.testing.allocator;
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try writeJsonString(&aw.writer, "hi \"world\"\nline2\\");
    try std.testing.expectEqualStrings("\"hi \\\"world\\\"\\nline2\\\\\"", aw.writer.buffered());
}
