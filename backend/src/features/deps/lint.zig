//! Authoring checks for a plugin.json or course.json `requires` (and a course's `setup`), on every
//! platform at once. Nothing is downloaded or run; `b2course deps verify --from <file>` does the
//! downloading part of the publishing check.
//!
//! Errors are declarations the app would ignore or that cannot work; warnings are gaps (a platform
//! without a build, a missing size) and things this version does not support yet.
const std = @import("std");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");
const spec = @import("spec.zig");
const catalog = @import("catalog.zig");

pub const Severity = enum { @"error", warning };
pub const Issue = struct { severity: Severity, text: []const u8 };

const Issues = struct {
    a: Allocator,
    list: std.ArrayList(Issue) = .empty,

    fn add(self: *Issues, severity: Severity, comptime fmt: []const u8, args: anytype) !void {
        const text = try std.fmt.allocPrint(self.a, fmt, args);
        for (self.list.items) |i| if (std.mem.eql(u8, i.text, text)) return;
        try self.list.append(self.a, .{ .severity = severity, .text = text });
    }
};

fn fromWarnings(issues: *Issues, warns: []const spec.Warning) !void {
    for (warns) |w| {
        const who = if (w.dep_id.len > 0) w.dep_id else "requires";
        if (w.unsupported)
            try issues.add(.warning, "{s}: {s}. B2Course ignores this today; if it is really needed, call report_limitation (area \"dependencies\").", .{ who, w.text })
        else
            try issues.add(.@"error", "{s}: {s}", .{ who, w.text });
    }
}

/// Checks `root.requires` (and `root.setup` when `is_course`). The result lives in `a`.
pub fn check(a: Allocator, root: std.json.Value, by: []const u8, is_course: bool) ![]Issue {
    var issues: Issues = .{ .a = a };

    // What the app itself would warn about, read for this computer's platform.
    var list: std.ArrayList(spec.Requirement) = .empty;
    var warns: std.ArrayList(spec.Warning) = .empty;
    try spec.collect(a, &list, root, by, &warns);
    try fromWarnings(&issues, warns.items);

    var catalogs: [spec.known_platforms.len][]const catalog.Tool = undefined;
    for (spec.known_platforms, 0..) |p, i| catalogs[i] = try catalog.load(a, p);

    for (json_util.getObjArray(root, "requires") orelse &[_]std.json.Value{}) |item| {
        if (item == .string) {
            const ref = catalog.parseRef(item.string) orelse continue; // already reported
            if (catalog.find(catalogs[0], ref) == null) {
                try issues.add(.@"error", "{s}: not in the tool catalog. Use a catalog id (b2course deps list) or define the whole entry with \"files\".", .{item.string});
                continue;
            }
            for (spec.known_platforms, 0..) |p, i| {
                const t = catalog.find(catalogs[i], ref) orelse continue;
                if (t.file == null) try issues.add(.warning, "{s}: the catalog has no build for {s}, so learners on {s} can't set this up", .{ item.string, p, p });
            }
            continue;
        }
        if (item != .object) continue;
        const id = json_util.getObjString(item, "id") orelse continue;

        if (item.object.get("files")) |fv| {
            // A whole entry: every platform's file is checked, not just this computer's.
            if (catalog.find(catalogs[0], .{ .id = id }) != null)
                try issues.add(.warning, "{s}: the catalog already has this tool; write \"{s}\" (or \"{s}@<version>\") instead of defining it", .{ id, id, id });
            if (fv != .object) continue;
            var pw: std.ArrayList(spec.Warning) = .empty;
            for (spec.known_platforms) |p| {
                const tv = fv.object.get(p) orelse {
                    try issues.add(.warning, "{s}: no file for {s}, so learners on {s} can't set this up", .{ id, p, p });
                    continue;
                };
                const target = try spec.parseTarget(a, tv, &pw, id, by, p) orelse continue;
                if (target.size == 0) try issues.add(.warning, "{s}: file for {s} has no \"size\" (bytes); the setup window can't show the download size", .{ id, p });
                if (target.bin.len == 0) try issues.add(.@"error", "{s}: file for {s} lists no \"bin\" folder, so its programs can't be found", .{ id, p });
            }
            try fromWarnings(&issues, pw.items);
            continue;
        }

        // Older shape: check / install recipes.
        for (json_util.getObjArray(item, "install") orelse &[_]std.json.Value{}) |rec| {
            const kind = json_util.getObjString(rec, "type") orelse "";
            if (std.mem.eql(u8, kind, "archive"))
                try issues.add(.warning, "{s}: \"archive\" recipes are the old format; write a catalog id, or a whole entry with \"files\" per platform", .{id});
        }
        if (catalog.find(catalogs[0], .{ .id = id }) != null and item.object.get("install") == null)
            continue; // {"id":"go","min_version":"1.22"}: a catalog tool with options
        var manual = false;
        for (list.items) |r| if (std.mem.eql(u8, r.id, id) and r.isManual()) {
            manual = true;
        };
        if (manual) {
            if (item.object.get("check") == null)
                try issues.add(.warning, "{s}: manual software without a \"check\"; the app can't tell whether it is installed", .{id});
        } else if (catalog.find(catalogs[0], .{ .id = id }) == null) {
            try issues.add(.@"error", "{s}: not in the tool catalog and nothing installs it. Use a catalog id, a whole entry with \"files\", or a \"manual\" link for installer-only software.", .{id});
        }
    }

    if (is_course) if (root.object.get("setup")) |sv| {
        if (sv != .array) {
            try issues.add(.@"error", "\"setup\" must be an array of {{\"label\",\"command\":[...]}}", .{});
        } else for (sv.array.items, 0..) |item, i| {
            const argv = spec.stringOrArray(a, if (item == .object) item.object.get("command") else null) catch &.{};
            if (argv.len == 0) try issues.add(.@"error", "setup[{d}]: needs a \"command\" array whose program is one of the course's tools", .{i});
        }
    };
    return issues.list.items;
}

pub fn hasErrors(issues: []const Issue) bool {
    for (issues) |i| if (i.severity == .@"error") return true;
    return false;
}

/// `[{"severity","text"}]`
pub fn writeJson(w: *std.Io.Writer, issues: []const Issue) !void {
    try w.writeByte('[');
    for (issues, 0..) |i, n| {
        if (n > 0) try w.writeByte(',');
        try w.print("{{\"severity\":\"{s}\",\"text\":", .{@tagName(i.severity)});
        try json_util.writeJsonString(w, i.text);
        try w.writeByte('}');
    }
    try w.writeByte(']');
}

fn checkText(a: Allocator, json: []const u8, is_course: bool) ![]Issue {
    const root = try std.json.parseFromSliceLeaky(std.json.Value, a, json, .{});
    return check(a, root, "test", is_course);
}

fn hasText(issues: []const Issue, severity: Severity, needle: []const u8) bool {
    for (issues) |i| if (i.severity == severity and std.mem.indexOf(u8, i.text, needle) != null) return true;
    return false;
}

test "lint: catalog ids, whole entries, old recipes, setup" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try std.testing.expectEqual(@as(usize, 0), (try checkText(a, "{\"requires\":[\"go\",\"node@26\"]}", false)).len);
    var issues = try checkText(a, "{\"requires\":[\"cxx\"]}", false);
    try std.testing.expect(!hasErrors(issues));
    try std.testing.expect(hasText(issues, .warning, "no build for windows-arm64"));

    issues = try checkText(a, "{\"requires\":[\"nosuchtool\"]}", false);
    try std.testing.expect(hasText(issues, .@"error", "not in the tool catalog"));

    const sha = "0000000000000000000000000000000000000000000000000000000000000000";
    issues = try checkText(a, "{\"requires\":[{\"id\":\"mytool\",\"version\":\"1.0\",\"check\":{\"command\":[\"mytool\",\"--version\"]}," ++
        "\"files\":{\"linux-x86_64\":{\"url\":\"https://example.com/t.tar.gz\",\"sha256\":\"" ++ sha ++ "\",\"bin\":[\"bin\"]}," ++
        "\"macos-arm64\":{\"url\":\"http://example.com/t.zip\",\"sha256\":\"x\",\"bin\":[\"bin\"]}}}]}", false);
    try std.testing.expect(hasText(issues, .warning, "no file for windows-x86_64"));
    try std.testing.expect(hasText(issues, .warning, "file for linux-x86_64 has no \"size\""));
    try std.testing.expect(hasText(issues, .@"error", "file for macos-arm64: url must be https"));
    try std.testing.expect(!hasErrors(try checkText(a, "{\"requires\":[{\"id\":\"go\",\"min_version\":\"1.22\"}]}", false)));

    issues = try checkText(a, "{\"requires\":[{\"id\":\"rust\",\"install\":[{\"type\":\"package\",\"brew\":\"rust\"}]}]}", false);
    try std.testing.expect(hasText(issues, .@"error", "was removed in 0.3.0"));
    try std.testing.expect(hasText(issues, .@"error", "nothing installs it"));

    issues = try checkText(a, "{\"requires\":[{\"id\":\"matlab\",\"install\":[{\"type\":\"manual\",\"url\":\"https://mathworks.com\"}]}],\"setup\":[{\"label\":\"x\"}]}", true);
    try std.testing.expect(hasText(issues, .warning, "manual software without a \"check\""));
    try std.testing.expect(hasText(issues, .@"error", "setup[0]"));
}
