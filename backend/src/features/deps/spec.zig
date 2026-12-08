//! Dependency declarations (`requires`) shared by plugins and courses.
//!
//! Every dependency is a tool from the catalog (tools.json, see catalog.zig): the publisher's own
//! portable build, pinned per platform and unpacked into the app's data folder. Plugins declare
//! what they need in `plugin.json` (courses built on a plugin inherit it), courses add anything
//! extra in `course.json`:
//!
//!   "requires": ["cxx", "ffmpeg", "blender@4.5"]
//!
//! An entry may also be an object: `{"id": "blender", "version": "4.5", "optional": true}`, or a
//! whole tool entry with the catalog's shape (`version` + `files`) for a tool the catalog lacks.
//! Installer-only proprietary software is declared `manual`: a download page for the learner and a
//! check that looks for it on the computer.
//!
//!   { "id": "matlab", "check": {"command": ["matlab", "-batch", "version"]},
//!     "install": [{"type": "manual", "url": "https://www.mathworks.com/downloads/"}] }
//!
//! The 0.2 form with an `archive` install recipe is still read (as a tool entry). `package` and
//! `plugin` recipes are gone: B2Course never uses package managers or plugin installers.
//!
//! Everything here is allocated in a caller-provided arena.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");
const catalog = @import("catalog.zig");
const runtime = @import("runtime.zig");

/// This build's platform key, as used in catalog files.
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

pub const Check = struct {
    command: []const []const u8 = &.{},
    version_after: []const u8 = "",
};

pub const Rename = struct { from: []const u8, to: []const u8 };

/// One platform's file of a tool.
pub const ArchiveTarget = struct {
    url: []const u8,
    sha256: []const u8,
    size: u64 = 0,
    bin: []const []const u8 = &.{},
    /// Byte-identical copies tried in order when `url` fails. Same sha256.
    mirrors: []const []const u8 = &.{},
    /// Files renamed after unpacking (for programs whose names carry a version).
    rename: []const Rename = &.{},
};

pub const MinOs = struct { os: []const u8, version: []const u8 };

pub const EnvVar = runtime.EnvVar;

/// A tool: a catalog entry, or one a course or plugin defines with the same shape.
pub const Tool = struct {
    id: []const u8,
    version: []const u8,
    label: []const u8 = "",
    description: []const u8 = "",
    source: []const u8 = "",
    /// Alternatives: the first whose program is in the tool's bin folders is run.
    checks: []const Check = &.{},
    min_os: []const MinOs = &.{},
    /// OS parts this tool needs on this platform's OS (for example "command-line-tools").
    os_components: []const []const u8 = &.{},
    /// Variables for processes using the tool. `${dir}` is the install folder, `${env}` the
    /// course's environment folder.
    env: []const EnvVar = &.{},
    /// Platforms the entry has a file for.
    platforms: []const []const u8 = &.{},
    /// The chosen platform's file; null when the entry has none for it.
    file: ?ArchiveTarget = null,
};

/// Something in a declaration the host ignored. `unsupported` marks things a newer B2Course might
/// support (unknown fields, file types, platforms), which are also recorded as reported
/// limitations; the rest are mistakes in the declaration or forms that were removed.
pub const Warning = struct {
    dep_id: []const u8,
    declared_by: []const u8,
    text: []const u8,
    unsupported: bool,
};

pub const Warnings = ?*std.ArrayList(Warning);

pub fn warn(a: Allocator, warns: Warnings, dep_id: []const u8, declared_by: []const u8, unsupported: bool, comptime fmt: []const u8, args: anytype) !void {
    const list = warns orelse return;
    try list.append(a, .{ .dep_id = dep_id, .declared_by = declared_by, .text = try std.fmt.allocPrint(a, fmt, args), .unsupported = unsupported });
}

const known_req_keys = [_][]const u8{ "id", "version", "label", "description", "min_version", "optional", "check", "install" };
const known_check_keys = [_][]const u8{ "command", "version_after" };
const known_target_keys = [_][]const u8{ "url", "sha256", "size", "bin", "mirrors", "rename" };
const known_archive_keys = [_][]const u8{ "type", "version", "source", "platforms" };
pub const known_platforms = [_][]const u8{ "linux-x86_64", "linux-arm64", "windows-x86_64", "windows-arm64", "macos-x86_64", "macos-arm64" };

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

/// Warns about keys of `obj` that are not in `known` (fields a newer format may add).
pub fn warnUnknownKeys(a: Allocator, warns: Warnings, dep_id: []const u8, by: []const u8, obj: std.json.Value, known: []const []const u8, where: []const u8) !void {
    if (obj != .object) return;
    var it = obj.object.iterator();
    while (it.next()) |kv| {
        if (contains(known, kv.key_ptr.*)) continue;
        if (where.len == 0)
            try warn(a, warns, dep_id, by, true, "field \"{s}\" is not supported and was ignored", .{kv.key_ptr.*})
        else
            try warn(a, warns, dep_id, by, true, "{s}: field \"{s}\" is not supported and was ignored", .{ where, kv.key_ptr.* });
    }
}

pub const ArchiveKind = enum { tar_gz, tar_xz, zip, dmg, appimage };

/// Archive format from the URL's file name; null when the format is not supported.
pub fn archiveKind(url: []const u8) ?ArchiveKind {
    const path = if (std.mem.indexOfAny(u8, url, "?#")) |i| url[0..i] else url;
    if (std.ascii.endsWithIgnoreCase(path, ".tar.gz") or std.ascii.endsWithIgnoreCase(path, ".tgz")) return .tar_gz;
    if (std.ascii.endsWithIgnoreCase(path, ".tar.xz") or std.ascii.endsWithIgnoreCase(path, ".txz")) return .tar_xz;
    if (std.ascii.endsWithIgnoreCase(path, ".zip")) return .zip;
    if (std.ascii.endsWithIgnoreCase(path, ".dmg")) return .dmg;
    if (std.ascii.endsWithIgnoreCase(path, ".appimage")) return .appimage;
    return null;
}

/// Parses one platform's file. Null, with a warning, when it is unusable: not https, an
/// unsupported file type, a bad checksum, or a path leaving the archive.
pub fn parseTarget(a: Allocator, t: std.json.Value, warns: Warnings, dep_id: []const u8, by: []const u8, platform: []const u8) !?ArchiveTarget {
    if (t != .object) {
        try warn(a, warns, dep_id, by, false, "file for {s} must be an object", .{platform});
        return null;
    }
    try warnUnknownKeys(a, warns, dep_id, by, t, &known_target_keys, try std.fmt.allocPrint(a, "file for {s}", .{platform}));
    const url = json_util.getObjString(t, "url") orelse "";
    const sha = json_util.getObjString(t, "sha256") orelse "";
    const bins = try stringOrArray(a, t.object.get("bin"));
    var paths_ok = true;
    for (bins) |b| if (!isSafeRelPath(b)) {
        paths_ok = false;
    };
    var renames: std.ArrayList(Rename) = .empty;
    if (t.object.get("rename")) |rv| if (rv == .object) {
        var it = rv.object.iterator();
        while (it.next()) |kv| {
            if (kv.value_ptr.* != .string or !isSafeRelPath(kv.key_ptr.*) or !isSafeRelPath(kv.value_ptr.string)) {
                paths_ok = false;
                continue;
            }
            try renames.append(a, .{ .from = try a.dupe(u8, kv.key_ptr.*), .to = try a.dupe(u8, kv.value_ptr.string) });
        }
    };
    var mirrors: std.ArrayList([]const u8) = .empty;
    for (try stringOrArray(a, t.object.get("mirrors"))) |m| {
        if (isAllowedDownloadUrl(m)) try mirrors.append(a, m) else try warn(a, warns, dep_id, by, false, "file for {s}: mirror {s} ignored, mirrors must be https", .{ platform, m });
    }
    const url_ok = isAllowedDownloadUrl(url);
    const kind_ok = archiveKind(url) != null;
    if (!url_ok) try warn(a, warns, dep_id, by, false, "file for {s}: url must be https", .{platform});
    if (url_ok and !kind_ok) try warn(a, warns, dep_id, by, true, "file for {s}: file type of {s} is not supported (use .tar.gz, .tgz, .tar.xz, .zip, .dmg or .AppImage)", .{ platform, url });
    if (!isHex64(sha)) try warn(a, warns, dep_id, by, false, "file for {s}: sha256 must be the 64-hex checksum", .{platform});
    if (!paths_ok) try warn(a, warns, dep_id, by, false, "file for {s}: bin and rename paths must stay inside the archive", .{platform});
    if (!(url_ok and kind_ok and isHex64(sha) and paths_ok)) return null;
    const size = json_util.getObjInt(t, "size") orelse 0;
    return .{
        .url = try a.dupe(u8, url),
        .sha256 = try std.ascii.allocLowerString(a, sha),
        .size = @intCast(@max(0, size)),
        .bin = bins,
        .mirrors = mirrors.items,
        .rename = renames.items,
    };
}

pub const Requirement = struct {
    id: []const u8,
    /// Version asked for ("4.5" in "blender@4.5"); empty means the catalog's newest.
    version: []const u8 = "",
    label: []const u8 = "",
    description: []const u8 = "",
    min_version: []const u8 = "",
    optional: bool = false,
    /// What gets installed: a catalog entry or one the declaration defines.
    tool: ?Tool = null,
    /// Installer-only software the learner installs: its download page, and `checks` that look for
    /// it on the computer.
    manual_url: []const u8 = "",
    manual_label: []const u8 = "",
    checks: []const Check = &.{},
    /// Who asked for it: "course" or plugin ids.
    needed_by: std.ArrayList([]const u8) = .empty,

    pub fn isManual(self: Requirement) bool {
        return self.tool == null and self.manual_url.len > 0;
    }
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

pub fn isSafeRelPath(p: []const u8) bool {
    if (p.len == 0 or p.len > 256) return false;
    if (p[0] == '/' or p[0] == '\\' or std.mem.indexOfScalar(u8, p, ':') != null) return false;
    var it = std.mem.tokenizeAny(u8, p, "/\\");
    while (it.next()) |part| if (std.mem.eql(u8, part, "..")) return false;
    return true;
}

pub fn isHex64(s: []const u8) bool {
    if (s.len != 64) return false;
    for (s) |c| if (!std.ascii.isHex(c)) return false;
    return true;
}

/// Downloads come over https. Plain http is accepted only from this machine (tests, local mirrors).
pub fn isAllowedDownloadUrl(url: []const u8) bool {
    if (std.mem.startsWith(u8, url, "https://")) return url.len > "https://".len;
    for ([_][]const u8{ "http://127.0.0.1:", "http://127.0.0.1/", "http://localhost:", "http://localhost/" }) |p| {
        if (std.mem.startsWith(u8, url, p)) return true;
    }
    return false;
}

pub fn stringOrArray(a: Allocator, v: ?std.json.Value) ![]const []const u8 {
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

pub fn parseCheck(a: Allocator, v: std.json.Value, warns: Warnings, dep_id: []const u8, by: []const u8) !?Check {
    if (v != .object) {
        try warn(a, warns, dep_id, by, false, "check must be an object (or an array of objects)", .{});
        return null;
    }
    if (v.object.get("plugin") != null) {
        try warn(a, warns, dep_id, by, false, "check: \"plugin\" checks were removed in 0.3.0; ignored", .{});
        return null;
    }
    try warnUnknownKeys(a, warns, dep_id, by, v, &known_check_keys, "check");
    const cmd = try stringOrArray(a, v.object.get("command"));
    if (cmd.len == 0) {
        try warn(a, warns, dep_id, by, false, "check needs a \"command\"", .{});
        return null;
    }
    return .{ .command = cmd, .version_after = try str(a, v, "version_after") };
}

pub fn parseChecks(a: Allocator, v: ?std.json.Value, warns: Warnings, dep_id: []const u8, by: []const u8) ![]const Check {
    var checks: std.ArrayList(Check) = .empty;
    if (v) |cv| switch (cv) {
        .array => |arr| for (arr.items) |item| if (try parseCheck(a, item, warns, dep_id, by)) |c| try checks.append(a, c),
        else => if (try parseCheck(a, cv, warns, dep_id, by)) |c| try checks.append(a, c),
    };
    return checks.toOwnedSlice(a);
}

/// A 0.2 `archive` recipe, read as a tool entry.
fn legacyArchiveTool(a: Allocator, v: std.json.Value, recipe: std.json.Value, checks: []const Check, warns: Warnings, id: []const u8, by: []const u8) !?Tool {
    try warnUnknownKeys(a, warns, id, by, recipe, &known_archive_keys, "archive");
    const version = json_util.getObjString(recipe, "version") orelse "";
    if (!isSafeDepId(version)) {
        try warn(a, warns, id, by, false, "archive needs a \"version\" like \"1.27.4\"; ignored", .{});
        return null;
    }
    var platforms: std.ArrayList([]const u8) = .empty;
    var file: ?ArchiveTarget = null;
    if (recipe.object.get("platforms")) |pv| if (pv == .object) {
        var it = pv.object.iterator();
        while (it.next()) |kv| {
            if (!contains(&known_platforms, kv.key_ptr.*)) {
                try warn(a, warns, id, by, true, "archive: platform \"{s}\" is not supported", .{kv.key_ptr.*});
                continue;
            }
            try platforms.append(a, try a.dupe(u8, kv.key_ptr.*));
            if (std.mem.eql(u8, kv.key_ptr.*, platform_key)) file = try parseTarget(a, kv.value_ptr.*, warns, id, by, platform_key);
        }
    };
    return .{
        .id = id,
        .version = try a.dupe(u8, version),
        .label = try str(a, v, "label"),
        .description = try str(a, v, "description"),
        .source = try str(a, recipe, "source"),
        .checks = checks,
        .platforms = platforms.items,
        .file = file,
    };
}

/// Parses one entry of a `requires` array. Returns null for entries without a usable id.
/// `declared_by` is "course" or the plugin id.
pub fn parseRequirement(a: Allocator, v: std.json.Value, declared_by: []const u8, warns: Warnings) !?Requirement {
    var req: Requirement = undefined;
    if (v == .string) {
        const ref = catalog.parseRef(v.string) orelse {
            try warn(a, warns, try a.dupe(u8, v.string), declared_by, false, "requires entry ignored: use a tool id like \"cxx\" or \"blender@4.5\"", .{});
            return null;
        };
        req = .{ .id = try a.dupe(u8, ref.id), .version = try a.dupe(u8, ref.version) };
    } else {
        const raw_id = json_util.getObjString(v, "id") orelse "";
        if (v != .object or !isSafeDepId(raw_id)) {
            try warn(a, warns, try a.dupe(u8, raw_id), declared_by, false, "requires entry ignored: \"id\" must be lowercase letters, digits and - _ . +", .{});
            return null;
        }
        const id = try a.dupe(u8, raw_id);
        req = .{
            .id = id,
            .label = try str(a, v, "label"),
            .description = try str(a, v, "description"),
            .min_version = try str(a, v, "min_version"),
            .optional = json_util.getObjBool(v, "optional") orelse false,
        };
        if (v.object.get("files") != null) {
            // A whole tool entry, for a tool the catalog does not have.
            req.tool = try catalog.parseTool(a, v, platform_key, declared_by, warns);
            if (req.tool) |t| req.version = t.version;
        } else {
            try warnUnknownKeys(a, warns, id, declared_by, v, &known_req_keys, "");
            req.version = try str(a, v, "version");
            if (req.version.len > 0 and !isSafeDepId(req.version)) {
                try warn(a, warns, id, declared_by, false, "\"version\" must look like \"4.5\"; ignored", .{});
                req.version = "";
            }
            req.checks = try parseChecks(a, v.object.get("check"), warns, id, declared_by);
            if (json_util.getObjArray(v, "install")) |arr| for (arr) |item| {
                if (item != .object) {
                    try warn(a, warns, id, declared_by, false, "install entries must be objects", .{});
                    continue;
                }
                const kind = json_util.getObjString(item, "type") orelse "";
                if (std.mem.eql(u8, kind, "archive")) {
                    if (req.tool == null) req.tool = try legacyArchiveTool(a, v, item, req.checks, warns, id, declared_by);
                } else if (std.mem.eql(u8, kind, "manual")) {
                    const url = json_util.getObjString(item, "url") orelse "";
                    if (!std.mem.startsWith(u8, url, "https://") and !std.mem.startsWith(u8, url, "http://")) {
                        try warn(a, warns, id, declared_by, false, "manual: url must be a web link", .{});
                        continue;
                    }
                    req.manual_url = try a.dupe(u8, url);
                    req.manual_label = try str(a, item, "label");
                } else if (std.mem.eql(u8, kind, "package") or std.mem.eql(u8, kind, "plugin")) {
                    try warn(a, warns, id, declared_by, false, "install type \"{s}\" was removed in 0.3.0 (B2Course installs its own portable copy); ignored", .{kind});
                } else {
                    try warn(a, warns, id, declared_by, true, "install type \"{s}\" is not supported", .{kind});
                }
            };
            // A manual entry is checked on the computer; everything else is a private install.
            if (req.tool != null) req.manual_url = "";
        }
    }
    try req.needed_by.append(a, try a.dupe(u8, declared_by));
    return req;
}

/// Parses `root.requires` and merges every entry into `list`.
pub fn collect(a: Allocator, list: *std.ArrayList(Requirement), root: std.json.Value, declared_by: []const u8, warns: Warnings) !void {
    if (root == .object) if (root.object.get("requires")) |rv| if (rv != .array) {
        try warn(a, warns, "", declared_by, false, "\"requires\" must be an array", .{});
        return;
    };
    const arr = json_util.getObjArray(root, "requires") orelse return;
    for (arr) |item| {
        if (try parseRequirement(a, item, declared_by, warns)) |r| try merge(a, list, r);
    }
}

/// Adds `r`, or merges it into an entry with the same id: the higher minimum version wins, an
/// entry is optional only if every declaration says so, and the first declaration that names a
/// version, defines a tool or provides a label wins for those.
pub fn merge(a: Allocator, list: *std.ArrayList(Requirement), r: Requirement) !void {
    for (list.items) |*e| {
        if (!std.mem.eql(u8, e.id, r.id)) continue;
        if (r.min_version.len > 0 and (e.min_version.len == 0 or compareVersions(r.min_version, e.min_version) == .gt)) e.min_version = r.min_version;
        e.optional = e.optional and r.optional;
        if (e.version.len == 0) e.version = r.version;
        if (e.label.len == 0) e.label = r.label;
        if (e.description.len == 0) e.description = r.description;
        if (e.tool == null) e.tool = r.tool;
        if (e.manual_url.len == 0) {
            e.manual_url = r.manual_url;
            e.manual_label = r.manual_label;
        }
        if (e.checks.len == 0) e.checks = r.checks;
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

/// Resolves every requirement without its own tool entry against the built-in catalog, and fills
/// labels from it.
pub fn fillFromCatalog(a: Allocator, list: []Requirement) !void {
    const tools = try catalog.load(a, platform_key);
    for (list) |*r| {
        if (r.tool == null and !r.isManual()) r.tool = catalog.find(tools, .{ .id = r.id, .version = r.version });
        if (r.tool) |t| {
            if (r.label.len == 0) r.label = t.label;
            if (r.description.len == 0) r.description = t.description;
        }
    }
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

test "requires merge by id and resolve from the catalog" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var list: std.ArrayList(Requirement) = .empty;

    const plugin_json =
        \\{"requires":["cxx",
        \\ {"id":"go","min_version":"1.21","check":{"command":["go","version"],"version_after":"go"},
        \\  "install":[{"type":"archive","version":"1.27.4","platforms":{"linux-x86_64":{"url":"https://go.dev/dl/x.tar.gz","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["go/bin"]},
        \\   "macos-arm64":{"url":"https://go.dev/dl/x.tar.gz","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["go/bin"]},
        \\   "windows-x86_64":{"url":"https://go.dev/dl/x.zip","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["go/bin"]},
        \\   "linux-arm64":{"url":"https://go.dev/dl/x.tar.gz","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["go/bin"]},
        \\   "windows-arm64":{"url":"https://go.dev/dl/x.zip","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["go/bin"]},
        \\   "macos-x86_64":{"url":"https://go.dev/dl/x.tar.gz","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["go/bin"]}}},
        \\  {"type":"package","apt":"golang-go"},{"type":"teleport"}]},
        \\ {"id":"../evil"}, "Bad@"]}
    ;
    const course_json =
        \\{"requires":[{"id":"go","min_version":"1.22","optional":true},"blender@4.5",{"id":"python","min_version":"3.11"},
        \\ {"id":"matlab","check":{"command":["matlab","-batch","version"]},"install":[{"type":"manual","url":"https://www.mathworks.com/downloads/"}]}]}
    ;
    const p = try std.json.parseFromSlice(std.json.Value, a, plugin_json, .{});
    const c = try std.json.parseFromSlice(std.json.Value, a, course_json, .{});
    var warns: std.ArrayList(Warning) = .empty;
    try collect(a, &list, p.value, "go-runner", &warns);
    try collect(a, &list, c.value, "course", &warns);
    try fillFromCatalog(a, list.items);

    try std.testing.expectEqual(@as(usize, 5), list.items.len);
    const cxx = list.items[0];
    try std.testing.expectEqualStrings("cxx", cxx.tool.?.id);
    try std.testing.expect(cxx.label.len > 0);

    // The plugin's own archive recipe became its tool, not the catalog's go.
    const go = list.items[1];
    try std.testing.expectEqualStrings("1.22", go.min_version);
    try std.testing.expect(!go.optional);
    try std.testing.expectEqual(@as(usize, 2), go.needed_by.items.len);
    try std.testing.expectEqualStrings("1.27.4", go.tool.?.version);
    try std.testing.expect(go.tool.?.file != null);
    try std.testing.expectEqual(@as(usize, 1), go.tool.?.checks.len);

    try std.testing.expectEqualStrings("4.5.17", list.items[2].tool.?.version);
    try std.testing.expectEqualStrings("python", list.items[3].tool.?.id);
    const matlab = list.items[4];
    try std.testing.expect(matlab.isManual());
    try std.testing.expect(matlab.checks.len == 1);

    // Removed "package" recipe, unknown "teleport", bad id and bad string are reported.
    var unsupported: usize = 0;
    for (warns.items) |w| {
        if (w.unsupported) unsupported += 1;
    }
    try std.testing.expectEqual(@as(usize, 4), warns.items.len);
    try std.testing.expectEqual(@as(usize, 1), unsupported);
    try std.testing.expect(std.mem.indexOf(u8, warns.items[0].text, "removed") != null);
}

test "a course may define a whole tool entry" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\{"requires":[{"id":"mytool","version":"2.0","label":"My tool","check":{"command":["mytool","--version"]},
        \\ "files":{"linux-x86_64":{"url":"https://x/m.tar.gz","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["bin"],
        \\   "mirrors":["https://mirror/m.tar.gz","ftp://no"],"rename":{"mytool-2.0":"mytool"}},
        \\   "linux-arm64":{"url":"https://x/m.tar.gz","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["bin"]},
        \\   "windows-x86_64":{"url":"https://x/m.zip","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["bin"]},
        \\   "windows-arm64":{"url":"https://x/m.zip","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["bin"]},
        \\   "macos-x86_64":{"url":"https://x/m.tar.gz","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["bin"]},
        \\   "macos-arm64":{"url":"https://x/m.tar.gz","sha256":"7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840","bin":["bin"]}}}]}
    ;
    const v = try std.json.parseFromSlice(std.json.Value, a, text, .{});
    var list: std.ArrayList(Requirement) = .empty;
    var warns: std.ArrayList(Warning) = .empty;
    try collect(a, &list, v.value, "course", &warns);
    try fillFromCatalog(a, list.items);
    const t = list.items[0].tool.?;
    try std.testing.expectEqualStrings("2.0", t.version);
    try std.testing.expect(t.file != null);
    // Only the https mirror is kept (and only linux-x86_64 declares one).
    if (std.mem.eql(u8, platform_key, "linux-x86_64")) {
        try std.testing.expectEqual(@as(usize, 1), t.file.?.mirrors.len);
        try std.testing.expectEqualStrings("mytool", t.file.?.rename[0].to);
        try std.testing.expectEqual(@as(usize, 1), warns.items.len);
    }
}
