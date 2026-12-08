//! The tool catalog (tools.json): every dependency is the publisher's own portable build, pinned
//! by version and sha256 for each platform and unpacked into the app's data folder. Never an
//! installer, a package manager, or a tool already on the computer.
//!
//!   { "format": 1, "tools": [{
//!       "id": "blender", "version": "4.5.17", "label": "Blender 4.5 LTS", "description": "…",
//!       "source": "https://download.blender.org/release/Blender4.5/",
//!       "check": { "command": ["blender", "--version"], "version_after": "Blender" },
//!       "min_os": { "windows": "10", "macos": "11.2", "linux": "glibc 2.28" },
//!       "os_components": { "macos": ["command-line-tools"] },     // optional
//!       "env": { "NAME": "${dir}/…" },                              // optional
//!       "files": { "macos-arm64": { "url": "https://….dmg", "sha256": "…", "size": 311552366,
//!                                   "bin": ["Blender.app/Contents/MacOS"] }, … } }] }
//!
//! Every entry has the same shape; only the data differs. Entries never change once published:
//! a new build is a new version. Courses and plugins refer to entries as "id" or "id@version",
//! where the version matches whole components ("blender@4.5" is 4.5.17, never 4.50).
//! Everything here is allocated in a caller-provided arena.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");
const spec = @import("spec.zig");
const runtime = @import("runtime.zig");

pub const tools_json = @embedFile("tools.json");

pub const os_name: []const u8 = switch (builtin.os.tag) {
    .windows => "windows",
    .macos => "macos",
    else => "linux",
};

pub const MinOs = struct { os: []const u8, version: []const u8 };

pub const Tool = struct {
    id: []const u8,
    version: []const u8,
    label: []const u8 = "",
    description: []const u8 = "",
    source: []const u8 = "",
    /// Alternatives: the first whose program is in the tool's bin folders is run.
    checks: []const spec.Check = &.{},
    min_os: []const MinOs = &.{},
    /// OS parts this tool needs on the chosen platform's OS (for example "command-line-tools").
    os_components: []const []const u8 = &.{},
    env: []const runtime.EnvVar = &.{},
    /// Platforms the entry has a file for.
    platforms: []const []const u8 = &.{},
    /// The chosen platform's file; null when the entry has none for it.
    file: ?spec.ArchiveTarget = null,
};

const known_tool_keys = [_][]const u8{ "id", "version", "label", "description", "source", "check", "min_os", "os_components", "env", "files" };

fn osOf(platform: []const u8) []const u8 {
    const dash = std.mem.indexOfScalar(u8, platform, '-') orelse return platform;
    return platform[0..dash];
}

/// Parses one entry for `platform`. Null (with a warning) when the entry is unusable.
pub fn parseTool(a: Allocator, v: std.json.Value, platform: []const u8, by: []const u8, warns: spec.Warnings) !?Tool {
    const id = json_util.getObjString(v, "id") orelse "";
    const version = json_util.getObjString(v, "version") orelse "";
    if (v != .object or !spec.isSafeDepId(id) or std.mem.indexOfScalar(u8, id, '@') != null) {
        try spec.warn(a, warns, try a.dupe(u8, id), by, false, "tool ignored: \"id\" must be lowercase letters, digits and - _ . +", .{});
        return null;
    }
    if (!spec.isSafeDepId(version)) {
        try spec.warn(a, warns, try a.dupe(u8, id), by, false, "tool ignored: needs a \"version\" like \"4.5.17\"", .{});
        return null;
    }
    try spec.warnUnknownKeys(a, warns, id, by, v, &known_tool_keys, "");

    var checks: std.ArrayList(spec.Check) = .empty;
    if (v.object.get("check")) |cv| switch (cv) {
        .array => |arr| for (arr.items) |item| if (try spec.parseCheck(a, item, warns, id, by)) |c| try checks.append(a, c),
        else => if (try spec.parseCheck(a, cv, warns, id, by)) |c| try checks.append(a, c),
    };
    for (checks.items) |c| if (c.command.len == 0) {
        try spec.warn(a, warns, id, by, false, "check needs a \"command\"", .{});
        return null;
    };
    if (checks.items.len == 0) try spec.warn(a, warns, id, by, false, "tool has no \"check\" command", .{});

    var min_os: std.ArrayList(MinOs) = .empty;
    if (v.object.get("min_os")) |mv| if (mv == .object) {
        var it = mv.object.iterator();
        while (it.next()) |kv| if (kv.value_ptr.* == .string) {
            try min_os.append(a, .{ .os = try a.dupe(u8, kv.key_ptr.*), .version = try a.dupe(u8, kv.value_ptr.string) });
        };
    };

    const os = osOf(platform);
    var components: []const []const u8 = &.{};
    if (v.object.get("os_components")) |cv| if (cv == .object) {
        var it = cv.object.iterator();
        while (it.next()) |kv| {
            const names = try spec.stringOrArray(a, kv.value_ptr.*);
            for (names) |n| if (!isKnownComponent(kv.key_ptr.*, n))
                try spec.warn(a, warns, id, by, true, "os component \"{s}\" for {s} is not supported", .{ n, kv.key_ptr.* });
            if (std.mem.eql(u8, kv.key_ptr.*, os)) components = names;
        }
    };

    var platforms: std.ArrayList([]const u8) = .empty;
    var file: ?spec.ArchiveTarget = null;
    if (v.object.get("files")) |fv| if (fv == .object) {
        var it = fv.object.iterator();
        while (it.next()) |kv| {
            const key = kv.key_ptr.*;
            var known = false;
            for (spec.known_platforms) |p| if (std.mem.eql(u8, p, key)) {
                known = true;
            };
            if (!known) {
                try spec.warn(a, warns, id, by, true, "platform \"{s}\" is not supported", .{key});
                continue;
            }
            try platforms.append(a, try a.dupe(u8, key));
            if (std.mem.eql(u8, key, platform)) file = try spec.parseTarget(a, kv.value_ptr.*, warns, id, by, platform);
        }
    };

    return .{
        .id = try a.dupe(u8, id),
        .version = try a.dupe(u8, version),
        .label = try a.dupe(u8, json_util.getObjString(v, "label") orelse ""),
        .description = try a.dupe(u8, json_util.getObjString(v, "description") orelse ""),
        .source = try a.dupe(u8, json_util.getObjString(v, "source") orelse ""),
        .checks = try checks.toOwnedSlice(a),
        .min_os = try min_os.toOwnedSlice(a),
        .os_components = components,
        .env = try runtime.parseEnvObject(a, v.object.get("env")),
        .platforms = try platforms.toOwnedSlice(a),
        .file = file,
    };
}

/// Parses a whole catalog for `platform`.
pub fn parse(a: Allocator, text: []const u8, platform: []const u8, warns: spec.Warnings) ![]Tool {
    const root = try std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
    const format = json_util.getObjInt(root, "format") orelse 0;
    if (format != 1) return error.UnsupportedCatalogFormat;
    var out: std.ArrayList(Tool) = .empty;
    const arr = json_util.getObjArray(root, "tools") orelse return out.toOwnedSlice(a);
    for (arr) |item| if (try parseTool(a, item, platform, "catalog", warns)) |t| try out.append(a, t);
    return out.toOwnedSlice(a);
}

/// The built-in catalog for `platform`.
pub fn load(a: Allocator, platform: []const u8) ![]Tool {
    return parse(a, tools_json, platform, null);
}

pub const Ref = struct { id: []const u8, version: []const u8 = "" };

/// "blender" or "blender@4.5". Null when malformed.
pub fn parseRef(s: []const u8) ?Ref {
    const at = std.mem.indexOfScalar(u8, s, '@');
    const id = if (at) |i| s[0..i] else s;
    const version = if (at) |i| s[i + 1 ..] else "";
    if (!spec.isSafeDepId(id)) return null;
    if (at != null and !spec.isSafeDepId(version)) return null;
    return .{ .id = id, .version = version };
}

/// True when `want` is empty or names whole leading components of `have` ("4.5" ⊂ "4.5.17").
pub fn versionMatches(have: []const u8, want: []const u8) bool {
    if (want.len == 0) return true;
    if (!std.mem.startsWith(u8, have, want)) return false;
    return have.len == want.len or have[want.len] == '.' or have[want.len] == '-';
}

/// The newest entry matching `ref`.
pub fn find(tools: []const Tool, ref: Ref) ?Tool {
    var best: ?Tool = null;
    for (tools) |t| {
        if (!std.mem.eql(u8, t.id, ref.id) or !versionMatches(t.version, ref.version)) continue;
        if (best == null or spec.compareVersions(t.version, best.?.version) == .gt) best = t;
    }
    return best;
}

// ---- OS components ----

/// The only exception mechanism: parts of the OS that only the OS's own installer may add.
const known_components = [_]struct { os: []const u8, name: []const u8 }{
    .{ .os = "macos", .name = "command-line-tools" },
};

fn isKnownComponent(os: []const u8, name: []const u8) bool {
    for (known_components) |c| if (std.mem.eql(u8, c.os, os) and std.mem.eql(u8, c.name, name)) return true;
    return false;
}

test "catalog entries parse for every platform and resolve by id@version" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    for (spec.known_platforms) |p| {
        var warns: std.ArrayList(spec.Warning) = .empty;
        const tools = try parse(a, tools_json, p, &warns);
        for (warns.items) |w| std.debug.print("{s}: {s} ({s})\n", .{ p, w.text, w.dep_id });
        try std.testing.expectEqual(@as(usize, 0), warns.items.len);
        try std.testing.expect(tools.len >= 5);
        for (tools) |t| {
            try std.testing.expect(t.checks.len > 0);
            try std.testing.expect(t.label.len > 0);
            for (t.platforms) |tp| if (std.mem.eql(u8, tp, p)) try std.testing.expect(t.file != null);
        }
        // Every proof tool has a file for the desktop platforms our CI covers.
        if (std.mem.eql(u8, p, "linux-x86_64") or std.mem.eql(u8, p, "windows-x86_64") or std.mem.eql(u8, p, "macos-arm64")) {
            for ([_][]const u8{ "python", "uv", "ffmpeg", "blender", "cxx" }) |id| {
                const t = find(tools, .{ .id = id }) orelse return error.TestMissingTool;
                try std.testing.expect(t.file != null);
            }
        }
    }

    const mac = try parse(a, tools_json, "macos-arm64", null);
    const cxx = find(mac, parseRef("cxx").?).?;
    try std.testing.expectEqualStrings("command-line-tools", cxx.os_components[0]);
    const lin = try parse(a, tools_json, "linux-x86_64", null);
    try std.testing.expectEqual(@as(usize, 0), find(lin, .{ .id = "cxx" }).?.os_components.len);
    try std.testing.expect(find(lin, parseRef("blender@4.5").?) != null);
    try std.testing.expect(find(lin, parseRef("blender@4").?) != null);
    try std.testing.expect(find(lin, parseRef("blender@4.50").?) == null);
    try std.testing.expect(parseRef("Blender") == null);
    try std.testing.expect(parseRef("blender@") == null);
}

test "bad entries are reported, not trusted" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\{"format":1,"tools":[
        \\ {"id":"ok","version":"1.0","label":"Ok","check":{"command":["ok","--version"]},
        \\  "files":{"linux-x86_64":{"url":"https://x/ok.AppImage","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["bin"]},
        \\           "plan9-mips":{"url":"https://x/a.zip"}}},
        \\ {"id":"insecure","version":"1.0","check":{"command":["x"]},
        \\  "files":{"linux-x86_64":{"url":"http://example.com/a.zip","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["../.."]}}},
        \\ {"id":"Bad Id","version":"1"},
        \\ {"id":"nover","check":{"command":["x"]}}]}
    ;
    var warns: std.ArrayList(spec.Warning) = .empty;
    const tools = try parse(a, text, "linux-x86_64", &warns);
    try std.testing.expectEqual(@as(usize, 2), tools.len);
    try std.testing.expectEqual(spec.ArchiveKind.appimage, spec.archiveKind(tools[0].file.?.url).?);
    try std.testing.expect(tools[1].file == null);
    // plan9 platform, http url, bin escaping the archive, bad id, missing version
    try std.testing.expectEqual(@as(usize, 5), warns.items.len);
    try std.testing.expectError(error.UnsupportedCatalogFormat, parse(a, "{\"format\":2}", "linux-x86_64", null));
}
