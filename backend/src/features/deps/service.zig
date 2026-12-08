//! A course's effective dependency list and its status on this machine.
//!
//! Effective list = the course's own `requires`, plus the `requires` of every plugin it uses
//! (course.json `plugins` and `environment.runner`), plus Python for plugins whose backend is a
//! Python script, merged by id and resolved against the built-in catalog (tools.json).
const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const json_util = @import("../../core/json_util.zig");
const process_runner = @import("../../core/process_runner.zig");
const carry = @import("../plugins/carry.zig");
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

// ---- status ----

pub const Status = enum {
    ready,
    missing,
    too_old,
    /// No portable build for this platform, or not in the catalog at all.
    unavailable,
    /// Manual software without a check.
    unknown,
};

pub const CheckResult = struct {
    status: Status = .missing,
    version: []const u8 = "",
    /// "managed" (installed by B2Course), "system" (manual software), or "" when not found.
    where: []const u8 = "",
    detail: []const u8 = "",
};

fn judge(version: []const u8, min_version: []const u8) Status {
    if (min_version.len == 0 or version.len == 0) return .ready;
    return if (spec.compareVersions(version, min_version) == .lt) .too_old else .ready;
}

/// Whether every bin folder of an install is on disk.
fn installPresent(a: Allocator, io: std.Io, d: runtime.Installed) bool {
    const dirs = runtime.binDirsOf(a, d) catch return false;
    for (dirs) |dir| {
        const st = std.Io.Dir.cwd().statFile(io, dir, .{}) catch return false;
        if (st.kind != .directory) return false;
    }
    return true;
}

/// Status of one requirement. Private installs are read from installed.json (nothing is run, so it
/// is instant and the same on every OS); only manual software is looked for on the computer.
pub fn checkRequirement(a: Allocator, io: std.Io, installed: []const runtime.Installed, req: spec.Requirement) !CheckResult {
    if (req.tool) |t| {
        if (t.file == null) return .{ .status = .unavailable, .version = t.version, .detail = try std.fmt.allocPrint(a, "No portable build of {s} {s} for {s}", .{ t.id, t.version, spec.platform_key }) };
        if (judge(t.version, req.min_version) == .too_old)
            return .{ .status = .too_old, .version = t.version, .detail = try std.fmt.allocPrint(a, "The catalog has {s} {s}; {s} or newer is needed", .{ t.id, t.version, req.min_version }) };
        if (runtime.findInstalled(installed, t.id)) |d| {
            if (std.mem.eql(u8, d.version, t.version) and installPresent(a, io, d)) {
                const deps_dir = try runtime.depsDirAlloc(a);
                return .{ .status = .ready, .version = d.version, .where = "managed", .detail = try std.fs.path.join(a, &.{ deps_dir, d.dir }) };
            }
            if (!std.mem.eql(u8, d.version, t.version))
                return .{ .status = .missing, .detail = try std.fmt.allocPrint(a, "{s} is installed; this course uses {s}", .{ d.version, t.version }) };
        }
        return .{ .status = .missing };
    }
    if (!req.isManual()) return .{ .status = .unavailable, .detail = "Not in the B2Course tool catalog" };
    if (req.checks.len == 0) return .{ .status = .unknown, .detail = "No check declared" };

    var best: CheckResult = .{ .status = .missing };
    for (req.checks) |c| {
        const res = (try commandCheck(a, io, c)) orelse continue;
        const status = judge(res.version, req.min_version);
        if (status == .ready) return .{ .status = .ready, .version = res.version, .where = res.where, .detail = res.detail };
        if (best.status == .missing) best = .{ .status = status, .version = res.version, .where = res.where, .detail = res.detail };
    }
    return best;
}

/// Runs a manual tool's check command, found on the computer's PATH.
fn commandCheck(a: Allocator, io: std.Io, c: spec.Check) !?CheckResult {
    const out = process_runner.runCaptureEnv(a, io, c.command, null, null, 15_000, 256 * 1024) catch return null;
    if (out.timed_out) return null;
    const combined = try std.mem.concat(a, u8, &.{ out.stdout, "\n", out.stderr });
    const version = spec.extractVersion(combined, c.version_after);
    if (out.exit_code != 0 and version == null) return null;
    return .{
        .version = if (version) |v| try a.dupe(u8, v) else "",
        .where = "system",
        .detail = try a.dupe(u8, c.command[0]),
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

fn writeOptions(w: *std.Io.Writer, req: spec.Requirement) !void {
    try w.writeByte('[');
    if (req.tool) |t| if (t.file) |f| {
        try w.writeAll("{\"type\":\"archive\",\"version\":");
        try json_util.writeJsonString(w, t.version);
        try w.writeAll(",\"host\":");
        try json_util.writeJsonString(w, hostOf(f.url));
        try w.writeAll(",\"url\":");
        try json_util.writeJsonString(w, f.url);
        try w.writeAll(",\"source\":");
        try json_util.writeJsonString(w, t.source);
        try w.print(",\"size\":{d}}}", .{f.size});
    };
    if (req.isManual()) {
        try w.writeAll("{\"type\":\"manual\",\"url\":");
        try json_util.writeJsonString(w, req.manual_url);
        try w.writeAll(",\"label\":");
        try json_util.writeJsonString(w, req.manual_label);
        try w.writeByte('}');
    }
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
        const res = try checkRequirement(a, io, installed, r);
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
        try w.writeAll(",\"os_components\":");
        try writeStrArray(w, if (r.tool) |t| t.os_components else &.{});
        try w.writeAll(",\"options\":");
        try writeOptions(w, r);
        try w.writeAll(",\"warnings\":[");
        var wi: usize = 0;
        for (cr.warnings) |wa| {
            if (!std.mem.eql(u8, wa.dep_id, r.id)) continue;
            if (wi > 0) try w.writeByte(',');
            wi += 1;
            try writeWarning(w, wa);
        }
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

test "host of a download url" {
    try std.testing.expectEqualStrings("github.com", hostOf("https://github.com/a/b.tar.gz"));
}
