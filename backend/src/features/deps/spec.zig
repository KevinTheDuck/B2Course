//! Dependency declarations (`requires`) shared by plugins and courses.
//!
//! The host knows nothing about particular tools. A dependency is an id, an optional minimum
//! version, how to check for it, and a list of install recipes. Plugins declare what they need in
//! `plugin.json`, courses add anything extra in `course.json`, and the host fills gaps from a small
//! built-in catalog (catalog.json, currently just the Python runtime that plugin backends use).
//!
//!   "requires": [{
//!     "id": "go", "label": "Go toolchain", "min_version": "1.22", "optional": false,
//!     "check": { "command": ["go", "version"], "version_after": "go" },      // or an array of them
//!     "install": [
//!       { "type": "archive", "version": "1.27.4", "platforms": { "linux-x86_64": {
//!           "url": "https://…", "sha256": "…", "size": 70680823, "bin": ["go/bin"] } } },
//!       { "type": "package", "winget": "GoLang.Go", "brew": "go", "apt": "golang-go" },
//!       { "type": "plugin", "plugin": "go-runner", "label": "Install with the plugin" },
//!       { "type": "manual", "url": "https://go.dev/dl/" }
//!     ]
//!   }]
//!
//! Everything here is allocated in a caller-provided arena.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");

/// This build's platform key, as used in archive recipes.
pub const platform_key: []const u8 = blk: {
    const os = switch (builtin.os.tag) {
        .windows => "windows",
        .macos => "macos",
        else => "linux",
    };
    const arch = switch (builtin.cpu.arch) {
        .aarch64 => "arm64",
        else => "x86_64",
    };
    break :blk os ++ "-" ++ arch;
};

pub const catalog_json = @embedFile("catalog.json");

pub const Check = struct {
    command: []const []const u8 = &.{},
    version_after: []const u8 = "",
    /// Ask this plugin's `deps/check` RPC instead of running a command.
    plugin: []const u8 = "",
};

pub const ArchiveTarget = struct {
    url: []const u8,
    sha256: []const u8,
    size: u64 = 0,
    bin: []const []const u8 = &.{},
};

pub const PackageEntry = struct {
    manager: []const u8,
    ids: []const []const u8,
};

pub const Recipe = union(enum) {
    /// Only this platform's target is kept; null when the recipe has none for this platform.
    archive: struct { version: []const u8, source: []const u8, target: ?ArchiveTarget },
    package: struct { entries: []const PackageEntry },
    plugin: struct { plugin: []const u8, label: []const u8 },
    manual: struct { url: []const u8, label: []const u8 },
};

pub const Requirement = struct {
    id: []const u8,
    label: []const u8 = "",
    description: []const u8 = "",
    min_version: []const u8 = "",
    optional: bool = false,
    checks: []const Check = &.{},
    install: []const Recipe = &.{},
    /// Who asked for it: "course" or plugin ids.
    needed_by: std.ArrayList([]const u8) = .empty,

    pub fn archive(self: Requirement) ?Recipe {
        for (self.install) |r| if (r == .archive and r.archive.target != null) return r;
        return null;
    }
};

pub const managers = [_]struct { key: []const u8, os: []const u8 }{
    .{ .key = "winget", .os = "windows" },
    .{ .key = "scoop", .os = "windows" },
    .{ .key = "choco", .os = "windows" },
    .{ .key = "brew", .os = "macos" },
    .{ .key = "brew_cask", .os = "macos" },
    .{ .key = "apt", .os = "linux" },
    .{ .key = "dnf", .os = "linux" },
    .{ .key = "pacman", .os = "linux" },
    .{ .key = "zypper", .os = "linux" },
    .{ .key = "apk", .os = "linux" },
    .{ .key = "flatpak", .os = "linux" },
};

pub fn isSafeDepId(id: []const u8) bool {
    if (id.len == 0 or id.len > 64) return false;
    if (std.mem.indexOf(u8, id, "..") != null) return false;
    for (id) |c| {
        const ok = (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '-' or c == '_' or c == '.' or c == '+';
        if (!ok) return false;
    }
    return true;
}

fn isSafePackageId(s: []const u8) bool {
    if (s.len == 0 or s.len > 128 or s[0] == '-') return false;
    for (s) |c| {
        const ok = std.ascii.isAlphanumeric(c) or c == '.' or c == '-' or c == '_' or c == '+' or c == '@' or c == '/' or c == ':';
        if (!ok) return false;
    }
    return true;
}

pub fn isSafeRelPath(p: []const u8) bool {
    if (p.len == 0 or p.len > 256) return false;
    if (p[0] == '/' or p[0] == '\\' or std.mem.indexOfScalar(u8, p, ':') != null) return false;
    var it = std.mem.tokenizeAny(u8, p, "/\\");
    while (it.next()) |part| if (std.mem.eql(u8, part, "..")) return false;
    return true;
}

fn isHex64(s: []const u8) bool {
    if (s.len != 64) return false;
    for (s) |c| if (!std.ascii.isHex(c)) return false;
    return true;
}

/// Archives come over https. Plain http is accepted only from this machine (tests, local mirrors).
pub fn isAllowedDownloadUrl(url: []const u8) bool {
    if (std.mem.startsWith(u8, url, "https://")) return url.len > "https://".len;
    for ([_][]const u8{ "http://127.0.0.1:", "http://127.0.0.1/", "http://localhost:", "http://localhost/" }) |p| {
        if (std.mem.startsWith(u8, url, p)) return true;
    }
    return false;
}

fn stringOrArray(a: Allocator, v: ?std.json.Value) ![]const []const u8 {
    const val = v orelse return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    switch (val) {
        .string => |s| try out.append(a, try a.dupe(u8, s)),
        .array => |arr| for (arr.items) |item| if (item == .string) try out.append(a, try a.dupe(u8, item.string)),
        else => {},
    }
    return out.toOwnedSlice(a);
}

fn str(a: Allocator, v: std.json.Value, key: []const u8) ![]const u8 {
    return a.dupe(u8, json_util.getObjString(v, key) orelse "");
}

fn parseCheck(a: Allocator, v: std.json.Value) !?Check {
    if (v != .object) return null;
    const plugin = json_util.getObjString(v, "plugin") orelse "";
    const cmd = try stringOrArray(a, v.object.get("command"));
    if (cmd.len == 0 and plugin.len == 0) return null;
    return .{ .command = cmd, .version_after = try str(a, v, "version_after"), .plugin = try a.dupe(u8, plugin) };
}

fn parseRecipe(a: Allocator, v: std.json.Value) !?Recipe {
    if (v != .object) return null;
    const kind = json_util.getObjString(v, "type") orelse return null;
    if (std.mem.eql(u8, kind, "archive")) {
        const version = json_util.getObjString(v, "version") orelse return null;
        if (!isSafeDepId(version)) return null;
        var target: ?ArchiveTarget = null;
        if (v.object.get("platforms")) |pv| if (pv == .object) {
            if (pv.object.get(platform_key)) |t| if (t == .object) {
                const url = json_util.getObjString(t, "url") orelse "";
                const sha = json_util.getObjString(t, "sha256") orelse "";
                const bins = try stringOrArray(a, t.object.get("bin"));
                var bins_ok = true;
                for (bins) |b| if (!isSafeRelPath(b)) {
                    bins_ok = false;
                };
                if (isAllowedDownloadUrl(url) and isHex64(sha) and bins_ok) {
                    const size = json_util.getObjInt(t, "size") orelse 0;
                    target = .{
                        .url = try a.dupe(u8, url),
                        .sha256 = try std.ascii.allocLowerString(a, sha),
                        .size = @intCast(@max(0, size)),
                        .bin = bins,
                    };
                }
            };
        };
        return .{ .archive = .{ .version = try a.dupe(u8, version), .source = try str(a, v, "source"), .target = target } };
    }
    if (std.mem.eql(u8, kind, "package")) {
        var entries: std.ArrayList(PackageEntry) = .empty;
        for (managers) |m| {
            const ids = try stringOrArray(a, v.object.get(m.key));
            if (ids.len == 0) continue;
            var ok = true;
            for (ids) |id| if (!isSafePackageId(id)) {
                ok = false;
            };
            if (ok) try entries.append(a, .{ .manager = m.key, .ids = ids });
        }
        if (entries.items.len == 0) return null;
        return .{ .package = .{ .entries = try entries.toOwnedSlice(a) } };
    }
    if (std.mem.eql(u8, kind, "plugin")) {
        const plugin = json_util.getObjString(v, "plugin") orelse "";
        return .{ .plugin = .{ .plugin = try a.dupe(u8, plugin), .label = try str(a, v, "label") } };
    }
    if (std.mem.eql(u8, kind, "manual")) {
        const url = json_util.getObjString(v, "url") orelse "";
        if (url.len > 0 and !std.mem.startsWith(u8, url, "https://") and !std.mem.startsWith(u8, url, "http://")) return null;
        return .{ .manual = .{ .url = try a.dupe(u8, url), .label = try str(a, v, "label") } };
    }
    return null; // unknown recipe types are skipped, so new ones can be added later
}

/// Parses one entry of a `requires` array. Returns null for entries without a usable id.
/// `declared_by` is "course" or the plugin id; plugin recipes without an explicit plugin default
/// to the declaring plugin.
pub fn parseRequirement(a: Allocator, v: std.json.Value, declared_by: []const u8) !?Requirement {
    if (v != .object) return null;
    const id = json_util.getObjString(v, "id") orelse return null;
    if (!isSafeDepId(id)) return null;

    var checks: std.ArrayList(Check) = .empty;
    if (v.object.get("check")) |cv| switch (cv) {
        .object => if (try parseCheck(a, cv)) |c| try checks.append(a, c),
        .array => |arr| for (arr.items) |item| if (try parseCheck(a, item)) |c| try checks.append(a, c),
        else => {},
    };
    var recipes: std.ArrayList(Recipe) = .empty;
    if (json_util.getObjArray(v, "install")) |arr| for (arr) |item| {
        if (try parseRecipe(a, item)) |r| {
            var rr = r;
            if (rr == .plugin and rr.plugin.plugin.len == 0) rr.plugin.plugin = try a.dupe(u8, declared_by);
            try recipes.append(a, rr);
        }
    };
    for (checks.items) |*c| {
        if (c.plugin.len > 0 and std.mem.eql(u8, c.plugin, "self")) c.plugin = try a.dupe(u8, declared_by);
    }

    var req: Requirement = .{
        .id = try a.dupe(u8, id),
        .label = try str(a, v, "label"),
        .description = try str(a, v, "description"),
        .min_version = try str(a, v, "min_version"),
        .optional = json_util.getObjBool(v, "optional") orelse false,
        .checks = try checks.toOwnedSlice(a),
        .install = try recipes.toOwnedSlice(a),
    };
    try req.needed_by.append(a, try a.dupe(u8, declared_by));
    return req;
}

/// Parses `root.requires` and merges every entry into `list`.
pub fn collect(a: Allocator, list: *std.ArrayList(Requirement), root: std.json.Value, declared_by: []const u8) !void {
    const arr = json_util.getObjArray(root, "requires") orelse return;
    for (arr) |item| {
        if (try parseRequirement(a, item, declared_by)) |r| try merge(a, list, r);
    }
}

/// Adds `r`, or merges it into an entry with the same id: the higher minimum version wins, an
/// entry is optional only if every declaration says so, and the first declaration that has
/// checks / recipes / a label provides them.
pub fn merge(a: Allocator, list: *std.ArrayList(Requirement), r: Requirement) !void {
    for (list.items) |*e| {
        if (!std.mem.eql(u8, e.id, r.id)) continue;
        if (r.min_version.len > 0 and (e.min_version.len == 0 or compareVersions(r.min_version, e.min_version) == .gt)) e.min_version = r.min_version;
        e.optional = e.optional and r.optional;
        if (e.label.len == 0) e.label = r.label;
        if (e.description.len == 0) e.description = r.description;
        if (e.checks.len == 0) e.checks = r.checks;
        if (e.install.len == 0) e.install = r.install;
        for (r.needed_by.items) |n| {
            var seen = false;
            for (e.needed_by.items) |x| if (std.mem.eql(u8, x, n)) {
                seen = true;
            };
            if (!seen) try e.needed_by.append(a, n);
        }
        return;
    }
    try list.append(a, r);
}

/// Fills label, checks and recipes that no declaration provided from the built-in catalog.
pub fn fillFromCatalog(a: Allocator, list: []Requirement) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, a, catalog_json, .{});
    defer parsed.deinit();
    const arr = json_util.getObjArray(parsed.value, "requires") orelse return;
    for (list) |*r| {
        if (r.checks.len > 0 and r.install.len > 0 and r.label.len > 0) continue;
        for (arr) |item| {
            const id = json_util.getObjString(item, "id") orelse continue;
            if (!std.mem.eql(u8, id, r.id)) continue;
            const c = (try parseRequirement(a, item, "catalog")) orelse break;
            if (r.label.len == 0) r.label = c.label;
            if (r.description.len == 0) r.description = c.description;
            if (r.checks.len == 0) r.checks = c.checks;
            if (r.install.len == 0) r.install = c.install;
            break;
        }
    }
}

/// Catalog entry by id (null if the catalog has none).
pub fn catalogEntry(a: Allocator, id: []const u8) !?Requirement {
    var one = [_]Requirement{.{ .id = id }};
    try fillFromCatalog(a, &one);
    if (one[0].checks.len == 0 and one[0].install.len == 0) return null;
    return one[0];
}

// ---- versions ----

fn leadingNumber(s: []const u8) u64 {
    var n: u64 = 0;
    for (s) |c| {
        if (c < '0' or c > '9') break;
        n = n *| 10 +| (c - '0');
    }
    return n;
}

/// Compares dotted versions numerically ("1.9" < "1.22"); missing parts count as 0, a leading
/// "v" and non-numeric suffixes ("3rc1") are ignored.
pub fn compareVersions(a: []const u8, b: []const u8) std.math.Order {
    const ta = std.mem.trimStart(u8, a, "vV");
    const tb = std.mem.trimStart(u8, b, "vV");
    var ia = std.mem.splitScalar(u8, ta, '.');
    var ib = std.mem.splitScalar(u8, tb, '.');
    while (true) {
        const pa = ia.next();
        const pb = ib.next();
        if (pa == null and pb == null) return .eq;
        const na = if (pa) |p| leadingNumber(p) else 0;
        const nb = if (pb) |p| leadingNumber(p) else 0;
        if (na != nb) return std.math.order(na, nb);
    }
}

/// Finds a version number in a tool's output: the first dotted number after `after` (when given
/// and present), otherwise the first dotted number anywhere, otherwise the first plain number.
pub fn extractVersion(output: []const u8, after: []const u8) ?[]const u8 {
    var start: usize = 0;
    if (after.len > 0) {
        if (std.mem.indexOf(u8, output, after)) |i| start = i + after.len;
    }
    if (scanDotted(output[start..])) |v| return v;
    if (start > 0) if (scanDotted(output)) |v| return v;
    var i: usize = start;
    while (i < output.len and !std.ascii.isDigit(output[i])) i += 1;
    if (i == output.len) return null;
    var j = i;
    while (j < output.len and std.ascii.isDigit(output[j])) j += 1;
    return output[i..j];
}

fn scanDotted(s: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (!std.ascii.isDigit(s[i])) continue;
        var j = i;
        var dots: usize = 0;
        while (j < s.len) : (j += 1) {
            if (std.ascii.isDigit(s[j])) continue;
            if (s[j] == '.' and j + 1 < s.len and std.ascii.isDigit(s[j + 1])) {
                dots += 1;
                continue;
            }
            break;
        }
        if (dots > 0) return s[i..j];
        i = j;
    }
    return null;
}

test "versions compare numerically and are found in tool output" {
    const t = std.testing;
    try t.expectEqual(std.math.Order.lt, compareVersions("1.9", "1.22"));
    try t.expectEqual(std.math.Order.eq, compareVersions("3.12", "3.12.0"));
    try t.expectEqual(std.math.Order.gt, compareVersions("v14.2.1", "14"));
    try t.expectEqualStrings("1.27.4", extractVersion("go version go1.27.4 linux/amd64", "go").?);
    try t.expectEqualStrings("3.12.16", extractVersion("Python 3.12.16\n", "Python").?);
    try t.expectEqualStrings("14.2.1", extractVersion("g++ (GCC) 14.2.1 20250207\n", "").?);
    try t.expectEqualStrings("4.2.0", extractVersion("Blender 4.2.0 LTS", "Blender").?);
    try t.expect(extractVersion("no digits here", "") == null);
}

test "requires merge by id and fill from the catalog" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var list: std.ArrayList(Requirement) = .empty;

    const plugin_json =
        \\{"requires":[{"id":"go","min_version":"1.21","check":{"command":["go","version"],"version_after":"go"},
        \\ "install":[{"type":"archive","version":"1.27.4","platforms":{"linux-x86_64":{"url":"https://go.dev/dl/x.tar.gz","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["go/bin"]},
        \\   "macos-arm64":{"url":"https://go.dev/dl/x.tar.gz","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["go/bin"]},
        \\   "windows-x86_64":{"url":"https://go.dev/dl/x.zip","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["go/bin"]},
        \\   "linux-arm64":{"url":"https://go.dev/dl/x.tar.gz","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["go/bin"]},
        \\   "macos-x86_64":{"url":"https://go.dev/dl/x.tar.gz","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["go/bin"]}}},
        \\  {"type":"package","apt":"golang-go","winget":"GoLang.Go","brew":"go; rm -rf /"},{"type":"teleport"},{"type":"plugin"}]},
        \\ {"id":"../evil"}]}
    ;
    const course_json =
        \\{"requires":[{"id":"go","min_version":"1.22","optional":true},{"id":"python","min_version":"3.11"}]}
    ;
    const p = try std.json.parseFromSlice(std.json.Value, a, plugin_json, .{});
    const c = try std.json.parseFromSlice(std.json.Value, a, course_json, .{});
    try collect(a, &list, p.value, "go-runner");
    try collect(a, &list, c.value, "course");
    try fillFromCatalog(a, list.items);

    try std.testing.expectEqual(@as(usize, 2), list.items.len);
    const go = list.items[0];
    try std.testing.expectEqualStrings("1.22", go.min_version);
    try std.testing.expect(!go.optional);
    try std.testing.expectEqual(@as(usize, 2), go.needed_by.items.len);
    // archive + package (brew entry rejected, others kept) + plugin; unknown type skipped
    try std.testing.expectEqual(@as(usize, 3), go.install.len);
    try std.testing.expect(go.install[0].archive.target != null);
    for (go.install[1].package.entries) |e| try std.testing.expect(!std.mem.eql(u8, e.manager, "brew"));
    try std.testing.expectEqualStrings("go-runner", go.install[2].plugin.plugin);

    const py = list.items[1];
    try std.testing.expectEqualStrings("3.11", py.min_version);
    try std.testing.expect(py.checks.len == 3);
    try std.testing.expect(py.archive() != null);
}
