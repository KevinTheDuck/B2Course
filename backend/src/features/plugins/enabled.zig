//! Which plugins the user switched off (Plugins page). The app stores the list in SQLite plugin
//! state ("_host"/"disabled_plugins"); it is mirrored to `<data>/plugins-disabled.json` so that every
//! process (the server and the agents' MCP server) can respect it without opening the database.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn path(gpa: Allocator, data_dir: []const u8) ![]u8 {
    return std.fs.path.join(gpa, &.{ data_dir, "plugins-disabled.json" });
}

/// `json_array` is the raw JSON value saved by the app (an array of plugin ids).
pub fn writeMirror(gpa: Allocator, io: std.Io, data_dir: []const u8, json_array: []const u8) void {
    const p = path(gpa, data_dir) catch return;
    defer gpa.free(p);
    std.Io.Dir.cwd().createDirPath(io, data_dir) catch {};
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = json_array }) catch {};
}

/// Caller frees each id and the slice.
pub fn loadDisabled(gpa: Allocator, io: std.Io, data_dir: []const u8) ![]const []const u8 {
    const p = try path(gpa, data_dir);
    defer gpa.free(p);
    const raw = std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(64 * 1024)) catch return &.{};
    defer gpa.free(raw);
    var parsed = std.json.parseFromSlice(std.json.Value, gpa, raw, .{}) catch return &.{};
    defer parsed.deinit();
    if (parsed.value != .array) return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (out.items) |s| gpa.free(s);
        out.deinit(gpa);
    }
    for (parsed.value.array.items) |v| if (v == .string) try out.append(gpa, try gpa.dupe(u8, v.string));
    return out.toOwnedSlice(gpa);
}
