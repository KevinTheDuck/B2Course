//! Where installed dependencies live and how plugin processes find them.
//!
//! Managed installs go to `<data>/deps/<id>-<version>/`, listed in `<data>/deps/installed.json`
//! (paths relative to the deps folder, so the data folder can move). Every plugin process gets
//! their `bin` folders in front of PATH, and a plugin command that starts with `python3` or
//! `python` runs on the resolved Python (managed copy, `B2COURSE_PYTHON`, or the system one),
//! so the same manifest works on Linux, macOS and Windows.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const core_environ = @import("../../core/environ.zig");
const json_util = @import("../../core/json_util.zig");
const process_runner = @import("../../core/process_runner.zig");
const spec = @import("spec.zig");

pub const min_python = "3.9";

var data_dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
var data_dir_len: usize = 0;
var mutex: std.Io.Mutex = .init;

/// Cached Python resolution (argv joined by 0 bytes), cleared whenever installs change.
var py_buf: [2048]u8 = undefined;
var py_len: usize = 0;
var py_version_buf: [32]u8 = undefined;
var py_version_len: usize = 0;
var py_managed: bool = false;

pub fn setDataDir(dir: []const u8) void {
    const n = @min(dir.len, data_dir_buf.len);
    @memcpy(data_dir_buf[0..n], dir[0..n]);
    data_dir_len = n;
    invalidate();
}

pub fn dataDir() []const u8 {
    return data_dir_buf[0..data_dir_len];
}

pub fn depsDirAlloc(a: Allocator) ![]u8 {
    return std.fs.path.join(a, &.{ dataDir(), "deps" });
}

/// Forget cached lookups after an install or removal.
pub fn invalidate() void {
    py_len = 0;
    py_version_len = 0;
    py_managed = false;
}

pub fn lock(io: std.Io) void {
    mutex.lockUncancelable(io);
}

pub fn unlock(io: std.Io) void {
    mutex.unlock(io);
}

// ---- installed.json ----

pub const Installed = struct {
    id: []const u8,
    version: []const u8,
    /// Folder name inside the deps folder.
    dir: []const u8,
    bin: []const []const u8,
    /// Extra environment variables for plugin processes; `${dir}` in a value is replaced with the
    /// install's absolute folder (so the data folder can move).
    env: []const EnvVar = &.{},
};

pub const EnvVar = struct { name: []const u8, value: []const u8 };

/// Names a dependency may set: letters, digits, underscore; never PATH (the host manages it).
pub fn isAllowedEnvName(name: []const u8) bool {
    if (name.len == 0 or name.len > 64 or std.ascii.eqlIgnoreCase(name, "PATH")) return false;
    for (name) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_')) return false;
    return !std.ascii.isDigit(name[0]);
}

/// Parses an `{"NAME":"value"}` object, keeping only allowed names and string values.
pub fn parseEnvObject(a: Allocator, v: ?std.json.Value) ![]const EnvVar {
    const obj = v orelse return &.{};
    if (obj != .object) return &.{};
    var out: std.ArrayList(EnvVar) = .empty;
    var it = obj.object.iterator();
    while (it.next()) |kv| {
        if (kv.value_ptr.* != .string or !isAllowedEnvName(kv.key_ptr.*)) continue;
        try out.append(a, .{ .name = try a.dupe(u8, kv.key_ptr.*), .value = try a.dupe(u8, kv.value_ptr.string) });
    }
    return out.toOwnedSlice(a);
}

pub fn loadInstalled(a: Allocator, io: std.Io) ![]Installed {
    if (data_dir_len == 0) return &.{};
    const deps_dir = try depsDirAlloc(a);
    const path = try std.fs.path.join(a, &.{ deps_dir, "installed.json" });
    const raw = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1024 * 1024)) catch return &.{};
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, a, raw, .{}) catch return &.{};
    var out: std.ArrayList(Installed) = .empty;
    const arr = json_util.getObjArray(parsed, "deps") orelse return &.{};
    for (arr) |item| {
        const id = json_util.getObjString(item, "id") orelse continue;
        const version = json_util.getObjString(item, "version") orelse continue;
        const dir = json_util.getObjString(item, "dir") orelse continue;
        if (!spec.isSafeDepId(id) or std.mem.indexOf(u8, dir, "..") != null or std.mem.indexOfAny(u8, dir, "/\\") != null) continue;
        try out.append(a, .{
            .id = id,
            .version = version,
            .dir = dir,
            .bin = try json_util.cloneStringArray(a, item, "bin"),
            .env = try parseEnvObject(a, item.object.get("env")),
        });
    }
    return out.toOwnedSlice(a);
}

/// Writes the list. Caller holds `lock`.
pub fn saveInstalled(a: Allocator, io: std.Io, list: []const Installed) !void {
    const deps_dir = try depsDirAlloc(a);
    try std.Io.Dir.cwd().createDirPath(io, deps_dir);
    var aw: std.Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.writeAll("{\n  \"deps\": [");
    for (list, 0..) |d, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("\n    {\"id\":");
        try json_util.writeJsonString(w, d.id);
        try w.writeAll(",\"version\":");
        try json_util.writeJsonString(w, d.version);
        try w.writeAll(",\"dir\":");
        try json_util.writeJsonString(w, d.dir);
        try w.writeAll(",\"bin\":[");
        for (d.bin, 0..) |b, j| {
            if (j > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, b);
        }
        try w.writeAll("]");
        if (d.env.len > 0) {
            try w.writeAll(",\"env\":{");
            for (d.env, 0..) |e, j| {
                if (j > 0) try w.writeByte(',');
                try json_util.writeJsonString(w, e.name);
                try w.writeByte(':');
                try json_util.writeJsonString(w, e.value);
            }
            try w.writeByte('}');
        }
        try w.writeByte('}');
    }
    try w.writeAll("\n  ]\n}\n");
    const path = try std.fs.path.join(a, &.{ deps_dir, "installed.json" });
    const tmp = try std.fs.path.join(a, &.{ deps_dir, "installed.json.tmp" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp, .data = aw.writer.buffered() });
    try std.Io.Dir.cwd().rename(tmp, std.Io.Dir.cwd(), path, io);
}

pub fn findInstalled(list: []const Installed, id: []const u8) ?Installed {
    for (list) |d| if (std.mem.eql(u8, d.id, id)) return d;
    return null;
}

/// Absolute bin folders of one install.
pub fn binDirsOf(a: Allocator, d: Installed) ![]const []const u8 {
    const deps_dir = try depsDirAlloc(a);
    var out: std.ArrayList([]const u8) = .empty;
    for (d.bin) |b| try out.append(a, try std.fs.path.join(a, &.{ deps_dir, d.dir, b }));
    if (d.bin.len == 0) try out.append(a, try std.fs.path.join(a, &.{ deps_dir, d.dir }));
    return out.toOwnedSlice(a);
}

/// Environment variables of every managed install, `${dir}` expanded. Variables that point into a
/// course's environment folder (`${env}`) are left out: they need `courseEnvVars`.
pub fn managedEnvVars(a: Allocator, list: []const Installed) ![]const EnvVar {
    return expandEnvVars(a, list, null);
}

/// Environment variables of `list` for work on one course: `${dir}` is the install folder and
/// `${env}` the course's environment folder, so tool settings stay out of the user's own setup.
pub fn courseEnvVars(a: Allocator, list: []const Installed, env_dir: []const u8) ![]const EnvVar {
    return expandEnvVars(a, list, env_dir);
}

fn expandEnvVars(a: Allocator, list: []const Installed, env_dir: ?[]const u8) ![]const EnvVar {
    const deps_dir = try depsDirAlloc(a);
    var out: std.ArrayList(EnvVar) = .empty;
    for (list) |d| for (d.env) |e| {
        const uses_env = std.mem.indexOf(u8, e.value, "${env}") != null;
        if (uses_env and env_dir == null) continue;
        const dir = try std.fs.path.join(a, &.{ deps_dir, d.dir });
        var value = try std.mem.replaceOwned(u8, a, e.value, "${dir}", dir);
        if (uses_env) value = try std.mem.replaceOwned(u8, a, value, "${env}", env_dir.?);
        try out.append(a, .{ .name = e.name, .value = value });
    };
    return out.toOwnedSlice(a);
}

/// Absolute bin folders of every managed install.
pub fn managedBinDirs(a: Allocator, io: std.Io) ![]const []const u8 {
    const list = try loadInstalled(a, io);
    var out: std.ArrayList([]const u8) = .empty;
    for (list) |d| try out.appendSlice(a, try binDirsOf(a, d));
    return out.toOwnedSlice(a);
}

const exe_suffixes: []const []const u8 = if (builtin.os.tag == .windows) &.{ ".exe", ".cmd", ".bat", "" } else &.{""};

/// Looks for an executable called `name` in `dirs`.
pub fn findExecutable(a: Allocator, io: std.Io, dirs: []const []const u8, name: []const u8) !?[]u8 {
    if (name.len == 0 or std.mem.indexOfAny(u8, name, "/\\") != null) return null;
    for (dirs) |dir| for (exe_suffixes) |suffix| {
        const file = try std.mem.concat(a, u8, &.{ name, suffix });
        const full = try std.fs.path.join(a, &.{ dir, file });
        if (isExecutableFile(io, full)) return full;
    };
    return null;
}

fn isExecutableFile(io: std.Io, path: []const u8) bool {
    const cwd = std.Io.Dir.cwd();
    const st = cwd.statFile(io, path, .{ .follow_symlinks = false }) catch return false;
    return switch (st.kind) {
        .file => true,
        .sym_link => if (cwd.statFile(io, path, .{})) |target| target.kind == .file else |_| false,
        // Windows App Execution Aliases (winget, python, ... in %LOCALAPPDATA%\Microsoft\WindowsApps)
        // are reparse points only CreateProcess can follow: a followed stat fails, an unfollowed
        // one shows an entry of unknown kind. They still run.
        .unknown => builtin.os.tag == .windows,
        else => false,
    };
}

// ---- child processes ----

/// A command ready to spawn: argv with managed tools / Python resolved, and an environment whose
/// PATH starts with the managed bin folders (null when nothing is installed, meaning "inherit").
pub const Prepared = struct {
    arena: *std.heap.ArenaAllocator,
    argv: []const []const u8,
    env: ?*const std.process.Environ.Map,

    pub fn deinit(self: *Prepared, gpa: Allocator) void {
        self.arena.deinit();
        gpa.destroy(self.arena);
    }
};

pub fn prepare(gpa: Allocator, io: std.Io, argv: []const []const u8) !Prepared {
    core_environ.refreshPath(io);
    const arena = try gpa.create(std.heap.ArenaAllocator);
    arena.* = .init(gpa);
    errdefer {
        arena.deinit();
        gpa.destroy(arena);
    }
    const a = arena.allocator();

    const installed = try loadInstalled(a, io);
    var bins_list: std.ArrayList([]const u8) = .empty;
    for (installed) |d| try bins_list.appendSlice(a, try binDirsOf(a, d));
    const bins = bins_list.items;
    const vars = try managedEnvVars(a, installed);
    var out: std.ArrayList([]const u8) = .empty;
    if (argv.len > 0 and (std.mem.eql(u8, argv[0], "python3") or std.mem.eql(u8, argv[0], "python"))) {
        if (try resolvePython(a, io)) |py| {
            try out.appendSlice(a, py.argv);
            try out.appendSlice(a, argv[1..]);
        }
    }
    if (out.items.len == 0 and argv.len > 0) {
        try out.appendSlice(a, argv);
        if (try findExecutable(a, io, bins, argv[0])) |full| out.items[0] = full;
    }

    var env: ?*const std.process.Environ.Map = null;
    if (bins.len > 0 or vars.len > 0) env = try envFor(a, bins, vars);
    return .{ .arena = arena, .argv = out.items, .env = env };
}

/// Parent environment with `bins` in front of PATH.
pub fn envWithBins(a: Allocator, bins: []const []const u8) !*const std.process.Environ.Map {
    return envFor(a, bins, &.{});
}

/// Parent environment plus `vars`, with `bins` in front of PATH.
pub fn envFor(a: Allocator, bins: []const []const u8, vars: []const EnvVar) !*const std.process.Environ.Map {
    const m = try a.create(std.process.Environ.Map);
    m.* = std.process.Environ.Map.init(a);
    if (core_environ.get()) |p| for (p.keys(), p.values()) |k, v| try m.put(k, v);
    for (vars) |v| try m.put(v.name, v.value);
    var aw: std.Io.Writer.Allocating = .init(a);
    for (bins, 0..) |b, i| {
        if (i > 0) try aw.writer.writeByte(std.fs.path.delimiter);
        try aw.writer.writeAll(b);
    }
    if (m.get("PATH")) |old| if (old.len > 0) {
        try aw.writer.writeByte(std.fs.path.delimiter);
        try aw.writer.writeAll(old);
    };
    try m.put("PATH", aw.writer.buffered());
    return m;
}

// ---- Python ----

pub const PythonInfo = struct {
    argv: []const []const u8,
    version: []const u8,
    managed: bool,
};

const probe_code = "import sys;print('%d.%d.%d' % sys.version_info[:3])";

fn probePython(a: Allocator, io: std.Io, argv: []const []const u8, env: ?*const std.process.Environ.Map) !?[]const u8 {
    var full: std.ArrayList([]const u8) = .empty;
    try full.appendSlice(a, argv);
    try full.appendSlice(a, &.{ "-c", probe_code });
    const out = process_runner.runCaptureEnv(a, io, full.items, null, env, 10_000, 64 * 1024) catch return null;
    if (out.timed_out or out.exit_code != 0) return null;
    const v = spec.extractVersion(out.stdout, "") orelse return null;
    if (spec.compareVersions(v, min_python) == .lt) return null;
    return try a.dupe(u8, v);
}

/// The Python plugin backends run on: a managed install first, then `B2COURSE_PYTHON`, then
/// `py -3` / `python3` / `python` from PATH. Anything older than 3.9 (and the Windows Store
/// placeholder, which prints nothing) is skipped. Null when none is usable.
pub fn resolvePython(a: Allocator, io: std.Io) !?PythonInfo {
    lock(io);
    defer unlock(io);

    if (py_len > 0) {
        var argv: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, py_buf[0..py_len], 0);
        while (it.next()) |part| try argv.append(a, try a.dupe(u8, part));
        return .{ .argv = argv.items, .version = try a.dupe(u8, py_version_buf[0..py_version_len]), .managed = py_managed };
    }

    var candidates: std.ArrayList([]const []const u8) = .empty;
    var managed_count: usize = 0;
    var env: ?*const std.process.Environ.Map = null;
    const installed = try loadInstalled(a, io);
    if (findInstalled(installed, "python")) |d| {
        const dirs = try binDirsOf(a, d);
        env = try envWithBins(a, dirs);
        for ([_][]const u8{ "python3", "python" }) |name| {
            if (try findExecutable(a, io, dirs, name)) |p| {
                try candidates.append(a, try a.dupe([]const u8, &.{p}));
                managed_count += 1;
                break;
            }
        }
    }
    if (core_environ.get()) |pe| if (pe.get("B2COURSE_PYTHON")) |p| if (p.len > 0) {
        try candidates.append(a, try a.dupe([]const u8, &.{try a.dupe(u8, p)}));
    };
    if (builtin.os.tag == .windows) {
        try candidates.append(a, &.{ "py", "-3" });
        try candidates.append(a, &.{"python"});
        try candidates.append(a, &.{"python3"});
    } else {
        try candidates.append(a, &.{"python3"});
        try candidates.append(a, &.{"python"});
    }

    for (candidates.items, 0..) |argv, i| {
        const is_managed = i < managed_count;
        const version = (try probePython(a, io, argv, if (is_managed) env else null)) orelse continue;
        // cache
        var n: usize = 0;
        var fits = true;
        for (argv, 0..) |part, j| {
            const need = part.len + @intFromBool(j > 0);
            if (n + need > py_buf.len) {
                fits = false;
                break;
            }
            if (j > 0) {
                py_buf[n] = 0;
                n += 1;
            }
            @memcpy(py_buf[n .. n + part.len], part);
            n += part.len;
        }
        if (fits and version.len <= py_version_buf.len) {
            py_len = n;
            @memcpy(py_version_buf[0..version.len], version);
            py_version_len = version.len;
            py_managed = is_managed;
        }
        return .{ .argv = argv, .version = version, .managed = is_managed };
    }
    return null;
}

test "findExecutable finds files and Windows app aliases, not folders" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);

    const ext = if (builtin.os.tag == .windows) ".exe" else "";
    try tmp.dir.writeFile(io, .{ .sub_path = "tool" ++ ext, .data = "x" });
    try tmp.dir.createDirPath(io, "folder" ++ ext);
    const found = (try findExecutable(a, io, &.{root}, "tool")).?;
    try std.testing.expect(std.mem.endsWith(u8, found, "tool" ++ ext));
    try std.testing.expect(try findExecutable(a, io, &.{root}, "folder") == null);

    // winget is an App Execution Alias on Windows: a reparse point that only CreateProcess follows.
    if (builtin.os.tag != .windows) return;
    const local = std.testing.environ.getAlloc(a, "LOCALAPPDATA") catch return;
    const aliases = try std.fs.path.join(a, &.{ local, "Microsoft", "WindowsApps" });
    const alias = try std.fs.path.join(a, &.{ aliases, "winget.exe" });
    _ = std.Io.Dir.cwd().statFile(io, alias, .{ .follow_symlinks = false }) catch return error.SkipZigTest;
    try std.testing.expectEqualStrings(alias, (try findExecutable(a, io, &.{aliases}, "winget")).?);
}

test "prepare puts managed bin folders on PATH and resolves tools there" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(root);

    const saved_len = data_dir_len;
    var saved: [std.Io.Dir.max_path_bytes]u8 = undefined;
    @memcpy(saved[0..saved_len], data_dir_buf[0..saved_len]);
    defer setDataDir(saved[0..saved_len]);
    setDataDir(root);

    const tool_name = if (builtin.os.tag == .windows) "faketool.exe" else "faketool";
    const tool_dir = try std.fs.path.join(gpa, &.{ root, "deps", "fake-1.0", "bin" });
    defer gpa.free(tool_dir);
    try std.Io.Dir.cwd().createDirPath(io, tool_dir);
    const tool = try std.fs.path.join(gpa, &.{ tool_dir, tool_name });
    defer gpa.free(tool);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tool, .data = "x" });

    {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        lock(io);
        defer unlock(io);
        try saveInstalled(arena.allocator(), io, &.{.{ .id = "fake", .version = "1.0", .dir = "fake-1.0", .bin = &.{"bin"}, .env = &.{.{ .name = "FAKE_HOME", .value = "${dir}/home" }} }});
    }

    var p = try prepare(gpa, io, &.{ "faketool", "--version" });
    defer p.deinit(gpa);
    try std.testing.expectEqualStrings(tool, p.argv[0]);
    try std.testing.expectEqualStrings("--version", p.argv[1]);
    const path = p.env.?.get("PATH").?;
    try std.testing.expect(std.mem.startsWith(u8, path, tool_dir));
    const fake_home = try std.fs.path.join(gpa, &.{ root, "deps", "fake-1.0" });
    defer gpa.free(fake_home);
    const home_val = p.env.?.get("FAKE_HOME").?;
    try std.testing.expect(std.mem.startsWith(u8, home_val, fake_home));
    try std.testing.expect(std.mem.endsWith(u8, home_val, "/home"));

    var q = try prepare(gpa, io, &.{ "not-managed", "x" });
    defer q.deinit(gpa);
    try std.testing.expectEqualStrings("not-managed", q.argv[0]);
}
