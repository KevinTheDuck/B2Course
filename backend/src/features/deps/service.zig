//! A course's effective dependency list and its status on this machine.
//!
//! Effective list = the course's own `requires`, plus the `requires` of every plugin it uses
//! (course.json `plugins` and `environment.runner`), plus Python for plugins whose backend is a
//! Python script, merged by id and completed from the built-in catalog.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const core_environ = @import("../../core/environ.zig");
const json_util = @import("../../core/json_util.zig");
const process_runner = @import("../../core/process_runner.zig");
const carry = @import("../plugins/carry.zig");
const manifest = @import("../plugins/manifest.zig");
const plugin_rpc = @import("../plugins/rpc_client.zig");
const env_svc = @import("../environments/service.zig");
const spec = @import("spec.zig");
const runtime = @import("runtime.zig");
const limitations = @import("../limitations/store.zig");

fn readJson(a: Allocator, io: std.Io, path: []const u8) !std.json.Value {
    const raw = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(4 * 1024 * 1024));
    return std.json.parseFromSliceLeaky(std.json.Value, a, raw, .{});
}

fn isPythonCommand(cmd: []const u8) bool {
    return std.mem.eql(u8, cmd, "python3") or std.mem.eql(u8, cmd, "python");
}

/// Adds the `requires` of one installed plugin (and Python when its backend needs it).
pub fn collectPlugin(a: Allocator, io: std.Io, plugins_dir: []const u8, plugin_id: []const u8, list: *std.ArrayList(spec.Requirement), warns: spec.Warnings) !void {
    const path = try std.fs.path.join(a, &.{ plugins_dir, plugin_id, "plugin.json" });
    const root = readJson(a, io, path) catch return;
    try spec.collect(a, list, root, plugin_id, warns);
    if (root == .object) if (root.object.get("backend")) |b| {
        const cmd = json_util.getObjArray(b, "command") orelse &.{};
        if (cmd.len > 0 and cmd[0] == .string and isPythonCommand(cmd[0].string)) {
            var py: spec.Requirement = .{ .id = "python", .min_version = runtime.min_python };
            try py.needed_by.append(a, try a.dupe(u8, plugin_id));
            try spec.merge(a, list, py);
        }
    };
}

pub const CourseRequirements = struct {
    items: []spec.Requirement,
    warnings: []const spec.Warning,
};

pub fn courseRequirements(a: Allocator, io: std.Io, cfg: config_mod.AppConfig, course_id: []const u8) !CourseRequirements {
    if (!env_svc.isSafeId(course_id)) return error.InvalidId;
    const course_dir = try std.fs.path.join(a, &.{ cfg.courses_dir, course_id });
    const manifest_path = try std.fs.path.join(a, &.{ course_dir, "course.json" });
    const root = readJson(a, io, manifest_path) catch |err| switch (err) {
        error.FileNotFound => return error.CourseNotFound,
        else => return error.InvalidCourseManifest,
    };
    var list: std.ArrayList(spec.Requirement) = .empty;
    var warns: std.ArrayList(spec.Warning) = .empty;
    try spec.collect(a, &list, root, "course", &warns);
    const ids = carry.neededIdsAlloc(a, io, course_dir) catch &.{};
    for (ids) |pid| try collectPlugin(a, io, cfg.plugins_dir, pid, &list, &warns);
    try spec.fillFromCatalog(a, list.items);
    return .{ .items = list.items, .warnings = warns.items };
}

/// Records the warnings a newer B2Course might fix (unknown install types, formats, fields…) as
/// reported limitations, so they show up on the to-do list instead of being silently skipped.
pub fn recordUnsupported(a: Allocator, io: std.Io, data_dir: []const u8, course_id: []const u8, warns: []const spec.Warning) void {
    for (warns) |w| {
        if (!w.unsupported) continue;
        const summary = std.fmt.allocPrint(a, "{s}: {s}", .{ if (w.dep_id.len > 0) w.dep_id else "requires", w.text }) catch continue;
        const context = (if (std.mem.eql(u8, w.declared_by, "course"))
            std.fmt.allocPrint(a, "course.json of {s} ({s})", .{ course_id, spec.platform_key })
        else
            std.fmt.allocPrint(a, "plugin {s}, used by course {s} ({s})", .{ w.declared_by, course_id, spec.platform_key })) catch continue;
        _ = limitations.report(a, io, data_dir, .{
            .source = "deps",
            .area = "dependencies",
            .summary = summary,
            .details = "A dependency declaration uses something this version of B2Course ignores. Learners don't get that install option or check until it is supported.",
            .context = context,
        }, false) catch {};
    }
}

// ---- checks ----

pub const Status = enum { ready, missing, too_old, unknown };

pub const CheckResult = struct {
    status: Status = .missing,
    version: []const u8 = "",
    /// "managed" (installed by B2Course), "system", or "" when not found.
    where: []const u8 = "",
    detail: []const u8 = "",
};

fn judge(version: []const u8, min_version: []const u8) Status {
    if (min_version.len == 0 or version.len == 0) return .ready;
    return if (spec.compareVersions(version, min_version) == .lt) .too_old else .ready;
}

pub fn checkRequirement(a: Allocator, io: std.Io, cfg: config_mod.AppConfig, req: spec.Requirement) !CheckResult {
    if (std.mem.eql(u8, req.id, "python")) {
        const py = (try runtime.resolvePython(a, io)) orelse return .{ .status = .missing, .detail = "No Python 3.9+ found" };
        const cmd = try std.mem.join(a, " ", py.argv);
        return .{ .status = judge(py.version, req.min_version), .version = py.version, .where = if (py.managed) "managed" else "system", .detail = cmd };
    }
    if (req.checks.len == 0) return .{ .status = .unknown, .detail = "No check declared" };

    var best: CheckResult = .{ .status = .missing };
    for (req.checks) |c| {
        const r = if (c.plugin.len > 0) try pluginCheck(a, io, cfg, c.plugin, req.id) else try commandCheck(a, io, c);
        const res = r orelse continue;
        const status = judge(res.version, req.min_version);
        if (status == .ready) return .{ .status = .ready, .version = res.version, .where = res.where, .detail = res.detail };
        if (best.status == .missing) best = .{ .status = status, .version = res.version, .where = res.where, .detail = res.detail };
    }
    return best;
}

fn commandCheck(a: Allocator, io: std.Io, c: spec.Check) !?CheckResult {
    var prep = try runtime.prepare(a, io, c.command);
    defer prep.deinit(a);
    const out = process_runner.runCaptureEnv(a, io, prep.argv, null, prep.env, 15_000, 256 * 1024) catch return null;
    if (out.timed_out) return null;
    const combined = try std.mem.concat(a, u8, &.{ out.stdout, "\n", out.stderr });
    const version = spec.extractVersion(combined, c.version_after);
    if (out.exit_code != 0 and version == null) return null;
    const managed = !std.mem.eql(u8, prep.argv[0], c.command[0]);
    const where_path = if (managed) prep.argv[0] else c.command[0];
    return .{
        .version = if (version) |v| try a.dupe(u8, v) else "",
        .where = if (managed) "managed" else "system",
        .detail = try a.dupe(u8, where_path),
    };
}

fn pluginCheck(a: Allocator, io: std.Io, cfg: config_mod.AppConfig, plugin_id: []const u8, dep_id: []const u8) !?CheckResult {
    if (!env_svc.isSafeId(plugin_id)) return null;
    const dir = try std.fs.path.join(a, &.{ cfg.plugins_dir, plugin_id });
    const plug = manifest.PluginManifest.loadFromFile(a, io, dir) catch return null;
    var params: std.Io.Writer.Allocating = .init(a);
    try params.writer.writeAll("{\"id\":");
    try json_util.writeJsonString(&params.writer, dep_id);
    try params.writer.print(",\"platform\":\"{s}\"}}", .{spec.platform_key});
    const raw = plugin_rpc.callRaw(a, io, plug, "deps/check", params.writer.buffered()) catch return null;
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, a, raw, .{}) catch return null;
    const result = if (parsed == .object) parsed.object.get("result") orelse return null else return null;
    if (!(json_util.getObjBool(result, "found") orelse false)) return null;
    return .{
        .version = try a.dupe(u8, json_util.getObjString(result, "version") orelse ""),
        .where = if (json_util.getObjBool(result, "managed") orelse false) "managed" else "system",
        .detail = try a.dupe(u8, json_util.getObjString(result, "detail") orelse ""),
    };
}

// ---- package managers ----

fn managerBinary(key: []const u8) []const u8 {
    if (std.mem.eql(u8, key, "brew_cask")) return "brew";
    if (std.mem.eql(u8, key, "apt")) return "apt-get";
    return key;
}

const extra_bin_dirs: []const []const u8 = switch (builtin.os.tag) {
    .macos => &.{ "/opt/homebrew/bin", "/usr/local/bin" },
    .windows => &.{},
    else => &.{ "/usr/bin", "/usr/local/bin", "/home/linuxbrew/.linuxbrew/bin" },
};

/// Whether a package manager's program is on PATH (or in its usual folder).
pub fn managerAvailable(a: Allocator, io: std.Io, key: []const u8) bool {
    core_environ.refreshPath(io);
    var dirs: std.ArrayList([]const u8) = .empty;
    if (core_environ.get()) |e| if (e.get("PATH")) |p| {
        var it = std.mem.tokenizeScalar(u8, p, std.fs.path.delimiter);
        while (it.next()) |d| dirs.append(a, d) catch return false;
    };
    dirs.appendSlice(a, extra_bin_dirs) catch return false;
    if (builtin.os.tag == .windows) if (core_environ.get()) |e| if (e.get("LOCALAPPDATA")) |l| {
        const wa = std.fs.path.join(a, &.{ l, "Microsoft", "WindowsApps" }) catch return false;
        dirs.append(a, wa) catch return false;
    };
    const found = runtime.findExecutable(a, io, dirs.items, managerBinary(key)) catch return false;
    return found != null;
}

/// The command a learner runs to install with a package manager (shown, never run by the host).
pub fn packageCommand(a: Allocator, key: []const u8, ids: []const []const u8) ![]u8 {
    const joined = try std.mem.join(a, " ", ids);
    const first = ids[0];
    if (std.mem.eql(u8, key, "winget")) return std.fmt.allocPrint(a, "winget install --id {s} -e", .{first});
    if (std.mem.eql(u8, key, "scoop")) return std.fmt.allocPrint(a, "scoop install {s}", .{joined});
    if (std.mem.eql(u8, key, "choco")) return std.fmt.allocPrint(a, "choco install {s} -y", .{joined});
    if (std.mem.eql(u8, key, "brew")) return std.fmt.allocPrint(a, "brew install {s}", .{joined});
    if (std.mem.eql(u8, key, "brew_cask")) return std.fmt.allocPrint(a, "brew install --cask {s}", .{joined});
    if (std.mem.eql(u8, key, "apt")) return std.fmt.allocPrint(a, "sudo apt install {s}", .{joined});
    if (std.mem.eql(u8, key, "dnf")) return std.fmt.allocPrint(a, "sudo dnf install {s}", .{joined});
    if (std.mem.eql(u8, key, "pacman")) return std.fmt.allocPrint(a, "sudo pacman -S --needed {s}", .{joined});
    if (std.mem.eql(u8, key, "zypper")) return std.fmt.allocPrint(a, "sudo zypper install {s}", .{joined});
    if (std.mem.eql(u8, key, "apk")) return std.fmt.allocPrint(a, "sudo apk add {s}", .{joined});
    if (std.mem.eql(u8, key, "flatpak")) return std.fmt.allocPrint(a, "flatpak install flathub {s}", .{first});
    return error.UnknownManager;
}

fn managerOs(key: []const u8) []const u8 {
    for (spec.managers) |m| if (std.mem.eql(u8, m.key, key)) return m.os;
    return "";
}

fn thisOs() []const u8 {
    return switch (builtin.os.tag) {
        .windows => "windows",
        .macos => "macos",
        else => "linux",
    };
}

fn hostOf(url: []const u8) []const u8 {
    const after = if (std.mem.indexOf(u8, url, "://")) |i| url[i + 3 ..] else url;
    const end = std.mem.indexOfAny(u8, after, "/?#") orelse after.len;
    return after[0..end];
}

// ---- JSON ----

fn writeStrArray(w: *std.Io.Writer, items: []const []const u8) !void {
    try w.writeByte('[');
    for (items, 0..) |s, i| {
        if (i > 0) try w.writeByte(',');
        try json_util.writeJsonString(w, s);
    }
    try w.writeByte(']');
}

fn writeOptions(a: Allocator, io: std.Io, w: *std.Io.Writer, req: spec.Requirement) !void {
    try w.writeByte('[');
    var first = true;
    for (req.install) |r| switch (r) {
        .archive => |ar| {
            const t = ar.target orelse continue;
            if (!first) try w.writeByte(',');
            first = false;
            try w.writeAll("{\"type\":\"archive\",\"version\":");
            try json_util.writeJsonString(w, ar.version);
            try w.writeAll(",\"host\":");
            try json_util.writeJsonString(w, hostOf(t.url));
            try w.writeAll(",\"url\":");
            try json_util.writeJsonString(w, t.url);
            try w.writeAll(",\"source\":");
            try json_util.writeJsonString(w, ar.source);
            try w.print(",\"size\":{d}}}", .{t.size});
        },
        .package => |pk| {
            // This OS's managers, available ones first.
            for ([_]bool{ true, false }) |want_available| {
                for (pk.entries) |e| {
                    if (!std.mem.eql(u8, managerOs(e.manager), thisOs())) continue;
                    const available = managerAvailable(a, io, e.manager);
                    if (available != want_available) continue;
                    if (!first) try w.writeByte(',');
                    first = false;
                    try w.writeAll("{\"type\":\"package\",\"manager\":");
                    try json_util.writeJsonString(w, e.manager);
                    try w.writeAll(",\"command\":");
                    try json_util.writeJsonString(w, try packageCommand(a, e.manager, e.ids));
                    try w.print(",\"available\":{}}}", .{available});
                }
            }
        },
        .plugin => |pl| {
            if (!first) try w.writeByte(',');
            first = false;
            try w.writeAll("{\"type\":\"plugin\",\"plugin\":");
            try json_util.writeJsonString(w, pl.plugin);
            try w.writeAll(",\"label\":");
            try json_util.writeJsonString(w, pl.label);
            try w.writeByte('}');
        },
        .manual => |m| {
            if (!first) try w.writeByte(',');
            first = false;
            try w.writeAll("{\"type\":\"manual\",\"url\":");
            try json_util.writeJsonString(w, m.url);
            try w.writeAll(",\"label\":");
            try json_util.writeJsonString(w, m.label);
            try w.writeByte('}');
        },
    };
    try w.writeByte(']');
}

fn writeWarning(w: *std.Io.Writer, wa: spec.Warning) !void {
    try w.writeAll("{\"text\":");
    try json_util.writeJsonString(w, wa.text);
    try w.writeAll(",\"by\":");
    try json_util.writeJsonString(w, wa.declared_by);
    try w.print(",\"unsupported\":{}}}", .{wa.unsupported});
}

/// `{course_id, platform, ready, items:[…], warnings:[…]}` for the Env dialog.
pub fn courseDepsJson(a: Allocator, io: std.Io, cfg: config_mod.AppConfig, course_id: []const u8) ![]u8 {
    const cr = try courseRequirements(a, io, cfg, course_id);
    const reqs = cr.items;
    recordUnsupported(a, io, cfg.data_dir, course_id, cr.warnings);
    const installed = try runtime.loadInstalled(a, io);
    var aw: std.Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.writeAll("{\"course_id\":");
    try json_util.writeJsonString(w, course_id);
    try w.print(",\"platform\":\"{s}\",\"items\":[", .{spec.platform_key});
    var all_ready = true;
    for (reqs, 0..) |r, i| {
        const res = try checkRequirement(a, io, cfg, r);
        if (!r.optional and res.status != .ready and res.status != .unknown) all_ready = false;
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, r.id);
        try w.writeAll(",\"label\":");
        try json_util.writeJsonString(w, if (r.label.len > 0) r.label else r.id);
        try w.writeAll(",\"description\":");
        try json_util.writeJsonString(w, r.description);
        try w.writeAll(",\"min_version\":");
        try json_util.writeJsonString(w, r.min_version);
        try w.print(",\"optional\":{},\"needed_by\":", .{r.optional});
        try writeStrArray(w, r.needed_by.items);
        try w.print(",\"status\":\"{s}\",\"version\":", .{@tagName(res.status)});
        try json_util.writeJsonString(w, res.version);
        try w.writeAll(",\"where\":");
        try json_util.writeJsonString(w, res.where);
        try w.writeAll(",\"detail\":");
        try json_util.writeJsonString(w, res.detail);
        try w.writeAll(",\"installed\":");
        if (runtime.findInstalled(installed, r.id)) |d| {
            try w.writeAll("{\"version\":");
            try json_util.writeJsonString(w, d.version);
            try w.writeByte('}');
        } else try w.writeAll("null");
        try w.writeAll(",\"options\":");
        try writeOptions(a, io, w, r);
        try w.writeAll(",\"warnings\":[");
        var wi: usize = 0;
        for (cr.warnings) |wa| {
            if (!std.mem.eql(u8, wa.dep_id, r.id)) continue;
            if (wi > 0) try w.writeByte(',');
            wi += 1;
            try writeWarning(w, wa);
        }
        if (r.archive() == null) for (r.install) |rec| if (rec == .archive) {
            if (wi > 0) try w.writeByte(',');
            wi += 1;
            try w.print("{{\"text\":\"No download for {s}; use another option below\",\"by\":\"\",\"unsupported\":false}}", .{spec.platform_key});
            break;
        };
        try w.writeAll("]}");
    }
    // Warnings for entries that were dropped entirely (no usable id).
    try w.writeAll("],\"warnings\":[");
    var first = true;
    for (cr.warnings) |wa| {
        var matched = false;
        for (reqs) |r| if (std.mem.eql(u8, r.id, wa.dep_id)) {
            matched = true;
        };
        if (matched) continue;
        if (!first) try w.writeByte(',');
        first = false;
        try writeWarning(w, wa);
    }
    try w.print("],\"ready\":{}}}", .{all_ready});
    return aw.toOwnedSlice();
}

/// `{platform, installed:[{id,version,size}], python:{…}|null}`.
pub fn installedJson(a: Allocator, io: std.Io) ![]u8 {
    const installed = try runtime.loadInstalled(a, io);
    const deps_dir = try runtime.depsDirAlloc(a);
    var aw: std.Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.print("{{\"platform\":\"{s}\",\"installed\":[", .{spec.platform_key});
    for (installed, 0..) |d, i| {
        if (i > 0) try w.writeByte(',');
        const p = try std.fs.path.join(a, &.{ deps_dir, d.dir });
        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, d.id);
        try w.writeAll(",\"version\":");
        try json_util.writeJsonString(w, d.version);
        try w.print(",\"size\":{d}}}", .{env_svc.computeDirSizeBytes(a, io, p)});
    }
    try w.writeAll("],\"python\":");
    if (try runtime.resolvePython(a, io)) |py| {
        try w.writeAll("{\"version\":");
        try json_util.writeJsonString(w, py.version);
        try w.print(",\"managed\":{},\"command\":", .{py.managed});
        try writeStrArray(w, py.argv);
        try w.writeByte('}');
    } else try w.writeAll("null");
    try w.writeByte('}');
    return aw.toOwnedSlice();
}

test "package commands are built from ids, never raw strings" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("winget install --id GoLang.Go -e", try packageCommand(a, "winget", &.{"GoLang.Go"}));
    try std.testing.expectEqualStrings("sudo apt install g++ make", try packageCommand(a, "apt", &.{ "g++", "make" }));
    try std.testing.expectEqualStrings("brew install --cask blender", try packageCommand(a, "brew_cask", &.{"blender"}));
    try std.testing.expectEqualStrings("github.com", hostOf("https://github.com/a/b.tar.gz"));
}
