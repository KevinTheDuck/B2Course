//! `b2course deps …`: the catalog from the command line, on the same code the app uses. CI uses
//! it to install every entry into a temporary data folder and run each entry's own check, the
//! same way on every OS, with no tool-specific code.
//!
//!   deps list    [--platform P]                       catalog entries for a platform (JSON)
//!   deps install (<id[@version]>… | --all) [--markdown]  download, verify, unpack, record
//!   deps check   (<id[@version]>… | --all) [--markdown]  run each installed tool's check
//!   deps run     -- <tool> [args…]                    run a private tool, the others on PATH
//!   deps verify  (<id[@version]>… | --all | --from <course.json|plugin.json>) [--platform P | --all-platforms] [--markdown]
//!       Publishing check, nothing is run: download each platform's file, verify its sha256,
//!       unpack it, confirm the bin folder exists, and read the program's header (PE, Mach-O or
//!       ELF) to confirm OS and architecture. A .dmg is unpacked only on macOS and an .AppImage
//!       only on matching Linux; elsewhere only the checksum is verified. With --from, the entries
//!       a course or plugin defines itself (whole entries with "files") are checked instead.
//!
//! JSON goes to stdout, progress to stderr. The exit code is 1 when anything failed.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");
const process_runner = @import("../../core/process_runner.zig");
const spec = @import("spec.zig");
const catalog = @import("catalog.zig");
const runtime = @import("runtime.zig");
const install = @import("install.zig");

const Out = struct {
    io: std.Io,
    fn err(self: Out, comptime fmt: []const u8, args: anytype) void {
        var buf: [2048]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, fmt, args) catch return;
        std.Io.File.stderr().writeStreamingAll(self.io, s) catch {};
    }
    fn out(self: Out, s: []const u8) !void {
        try std.Io.File.stdout().writeStreamingAll(self.io, s);
    }
};

const Args = struct {
    refs: std.ArrayList([]const u8) = .empty,
    all: bool = false,
    markdown: bool = false,
    all_platforms: bool = false,
    platform: []const u8 = spec.platform_key,
    /// verify: the whole entries a course.json or plugin.json defines, instead of catalog entries.
    from: []const u8 = "",
};

fn parseArgs(a: Allocator, rest: []const []const u8) !Args {
    var args: Args = .{};
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        const s = rest[i];
        if (std.mem.eql(u8, s, "--all")) {
            args.all = true;
        } else if (std.mem.eql(u8, s, "--markdown")) {
            args.markdown = true;
        } else if (std.mem.eql(u8, s, "--all-platforms")) {
            args.all_platforms = true;
        } else if (std.mem.eql(u8, s, "--from") and i + 1 < rest.len) {
            i += 1;
            args.from = rest[i];
        } else if (std.mem.eql(u8, s, "--platform") and i + 1 < rest.len) {
            i += 1;
            args.platform = rest[i];
        } else {
            try args.refs.append(a, s);
        }
    }
    return args;
}

/// Entries named on the command line (or all of them), for `platform`.
fn selectTools(a: Allocator, o: Out, tools: []const catalog.Tool, args: Args) ![]const catalog.Tool {
    var out: std.ArrayList(catalog.Tool) = .empty;
    if (args.all) {
        // Newest version of each id.
        for (tools) |t| {
            var seen = false;
            for (out.items) |x| if (std.mem.eql(u8, x.id, t.id)) {
                seen = true;
            };
            if (!seen) try out.append(a, catalog.find(tools, .{ .id = t.id }).?);
        }
        return out.items;
    }
    for (args.refs.items) |r| {
        const ref = catalog.parseRef(r) orelse {
            o.err("not a tool reference: {s}\n", .{r});
            return error.BadToolRef;
        };
        const t = catalog.find(tools, ref) orelse {
            o.err("not in the catalog: {s}\n", .{r});
            return error.UnknownTool;
        };
        try out.append(a, t);
    }
    if (out.items.len == 0) return error.NoToolsGiven;
    return out.items;
}

pub fn run(gpa: Allocator, io: std.Io, rest: []const []const u8) !u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const o: Out = .{ .io = io };
    if (rest.len == 0) return error.MissingDepsAction;
    const action = rest[0];

    if (std.mem.eql(u8, action, "run")) {
        var cmd = rest[1..];
        if (cmd.len > 0 and std.mem.eql(u8, cmd[0], "--")) cmd = cmd[1..];
        if (cmd.len == 0) return error.MissingCommand;
        return runCommand(gpa, io, cmd);
    }

    const args = try parseArgs(a, rest[1..]);
    if (std.mem.eql(u8, action, "list")) {
        const tools = try catalog.load(a, args.platform);
        try o.out(try json_util.stringifyAlloc(a, tools));
        try o.out("\n");
        return 0;
    }
    if (std.mem.eql(u8, action, "install")) return installTools(a, io, o, args);
    if (std.mem.eql(u8, action, "check")) return checkTools(a, io, o, args);
    if (std.mem.eql(u8, action, "verify")) return verifyTools(a, io, o, args);
    return error.InvalidDepsAction;
}

// ---- install ----

const InstallResult = struct {
    id: []const u8,
    version: []const u8,
    platform: []const u8,
    status: []const u8, // "installed", "no-build", "failed"
    download_bytes: u64 = 0,
    installed_bytes: u64 = 0,
    seconds: f64 = 0,
    os_components: []const []const u8 = &.{},
    missing_os_components: []const []const u8 = &.{},
    message: []const u8 = "",
};

fn secondsSince(io: std.Io, start: std.Io.Timestamp) f64 {
    const now = std.Io.Timestamp.now(io, .awake);
    const ms: f64 = @floatFromInt(now.toMilliseconds() - start.toMilliseconds());
    return ms / 1000.0;
}

fn installTools(a: Allocator, io: std.Io, o: Out, args: Args) !u8 {
    const tools = try selectTools(a, o, try catalog.load(a, spec.platform_key), args);
    var results: std.ArrayList(InstallResult) = .empty;
    var failed = false;
    for (tools) |t| {
        var r: InstallResult = .{ .id = t.id, .version = t.version, .platform = spec.platform_key, .status = "installed", .os_components = t.os_components };
        const target = t.file orelse {
            r.status = "no-build";
            r.message = "The catalog has no build for this platform.";
            o.err("- {s} {s}: no build for {s}\n", .{ t.id, t.version, spec.platform_key });
            try results.append(a, r);
            continue;
        };
        r.download_bytes = target.size;
        var missing: std.ArrayList([]const u8) = .empty;
        for (t.os_components) |c| if (!osComponentPresent(a, io, c)) try missing.append(a, c);
        r.missing_os_components = missing.items;

        o.err("- {s} {s}: downloading {d:.1} MB … ", .{ t.id, t.version, mb(target.size) });
        const start = std.Io.Timestamp.now(io, .awake);
        install.installArchive(a, io, 0, t.id, t.version, target, t.env) catch |e| {
            r.status = "failed";
            r.message = try a.dupe(u8, @errorName(e));
            failed = true;
        };
        r.seconds = secondsSince(io, start);
        if (std.mem.eql(u8, r.status, "installed")) {
            const dir = try std.fs.path.join(a, &.{ try runtime.depsDirAlloc(a), try std.fmt.allocPrint(a, "{s}-{s}", .{ t.id, t.version }) });
            r.installed_bytes = dirSize(io, dir);
            o.err("ok in {d:.1}s ({d:.0} MB unpacked)\n", .{ r.seconds, mb(r.installed_bytes) });
        } else {
            o.err("FAILED after {d:.1}s: {s}\n", .{ r.seconds, r.message });
        }
        if (missing.items.len > 0) {
            failed = true;
            o.err("  needs OS part(s) that are missing: {s}\n", .{missing.items[0]});
        }
        try results.append(a, r);
    }
    if (args.markdown) {
        var aw: std.Io.Writer.Allocating = .init(a);
        const w = &aw.writer;
        try w.print("| Tool | Version | Platform | Result | Download | Unpacked | Time |\n|---|---|---|---|---|---|---|\n", .{});
        for (results.items) |r| try w.print("| {s} | {s} | {s} | {s}{s} | {d:.0} MB | {d:.0} MB | {d:.1} s |\n", .{
            r.id, r.version, r.platform, r.status, if (r.message.len > 0) try std.fmt.allocPrint(a, " ({s})", .{r.message}) else "", mb(r.download_bytes), mb(r.installed_bytes), r.seconds,
        });
        try o.out(aw.writer.buffered());
    } else {
        try o.out(try json_util.stringifyAlloc(a, results.items));
        try o.out("\n");
    }
    return @intFromBool(failed);
}

fn mb(bytes: u64) f64 {
    return @as(f64, @floatFromInt(bytes)) / (1024.0 * 1024.0);
}

fn dirSize(io: std.Io, path: []const u8) u64 {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return 0;
    defer dir.close(io);
    var buf: [64 * 1024]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    var walker = dir.walk(fba.allocator()) catch return 0;
    defer walker.deinit();
    var total: u64 = 0;
    while (walker.next(io) catch null) |e| {
        if (e.kind != .file) continue;
        const st = e.dir.statFile(io, e.basename, .{ .follow_symlinks = false }) catch continue;
        total += st.size;
    }
    return total;
}

// ---- OS components ----

/// Whether an OS part from `os_components` is present. The only one so far is Apple's Command
/// Line Tools (the macOS SDK and linker), which only Apple's own installer may add.
pub fn osComponentPresent(a: Allocator, io: std.Io, name: []const u8) bool {
    if (std.mem.eql(u8, name, "command-line-tools")) {
        if (builtin.os.tag != .macos) return true;
        var res = process_runner.runCapture(a, io, &.{ "xcode-select", "-p" }, null, 10_000, 4096) catch return false;
        defer res.deinit(a);
        return res.exit_code == 0;
    }
    return false;
}

// ---- check ----

const CheckResult = struct {
    id: []const u8,
    version: []const u8,
    ok: bool,
    command: []const u8 = "",
    found_version: []const u8 = "",
    message: []const u8 = "",
};

/// Runs an installed tool's check. The program must come from the tool's own bin folders: a
/// program of the same name elsewhere on the computer never makes a check pass.
fn checkOne(a: Allocator, io: std.Io, t: catalog.Tool, installed: []const runtime.Installed, env: *const std.process.Environ.Map) !CheckResult {
    var r: CheckResult = .{ .id = t.id, .version = t.version, .ok = false };
    const d = runtime.findInstalled(installed, t.id) orelse {
        r.message = "not installed";
        return r;
    };
    if (!std.mem.eql(u8, d.version, t.version)) {
        r.message = try std.fmt.allocPrint(a, "installed version is {s}", .{d.version});
        return r;
    }
    const dirs = try runtime.binDirsOf(a, d);
    for (t.checks) |c| {
        const exe = (try runtime.findExecutable(a, io, dirs, c.command[0])) orelse continue;
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.append(a, exe);
        try argv.appendSlice(a, c.command[1..]);
        r.command = try std.mem.join(a, " ", c.command);
        var res = process_runner.runCaptureEnv(a, io, argv.items, null, env, 120_000, 256 * 1024) catch |e| {
            r.message = try std.fmt.allocPrint(a, "could not start: {s}", .{@errorName(e)});
            return r;
        };
        defer res.deinit(a);
        const both = try std.mem.concat(a, u8, &.{ res.stdout, "\n", res.stderr });
        r.found_version = try a.dupe(u8, spec.extractVersion(both, c.version_after) orelse "");
        r.ok = !res.timed_out and res.exit_code == 0;
        if (!r.ok) r.message = try std.fmt.allocPrint(a, "exit code {d}: {s}", .{ res.exit_code, std.mem.trim(u8, both[0..@min(both.len, 600)], " \r\n") });
        return r;
    }
    r.message = "none of the check programs is in the tool's bin folders";
    return r;
}

fn managedEnv(a: Allocator, io: std.Io, installed: []const runtime.Installed) !*const std.process.Environ.Map {
    _ = io;
    var bins: std.ArrayList([]const u8) = .empty;
    for (installed) |d| try bins.appendSlice(a, try runtime.binDirsOf(a, d));
    return runtime.envFor(a, bins.items, try runtime.managedEnvVars(a, installed));
}

fn checkTools(a: Allocator, io: std.Io, o: Out, args: Args) !u8 {
    const tools = try selectTools(a, o, try catalog.load(a, spec.platform_key), args);
    const installed = try runtime.loadInstalled(a, io);
    const env = try managedEnv(a, io, installed);
    var results: std.ArrayList(CheckResult) = .empty;
    var failed = false;
    for (tools) |t| {
        if (t.file == null) continue;
        const r = try checkOne(a, io, t, installed, env);
        if (!r.ok) failed = true;
        o.err("- {s} {s}: {s} {s} {s}\n", .{ t.id, t.version, if (r.ok) "ok" else "FAILED", r.found_version, r.message });
        try results.append(a, r);
    }
    if (args.markdown) {
        var aw: std.Io.Writer.Allocating = .init(a);
        const w = &aw.writer;
        try w.print("| Tool | Check | Result | Reports |\n|---|---|---|---|\n", .{});
        for (results.items) |r| try w.print("| {s} | `{s}` | {s} | {s} |\n", .{ r.id, r.command, if (r.ok) "pass" else r.message, r.found_version });
        try o.out(aw.writer.buffered());
    } else {
        try o.out(try json_util.stringifyAlloc(a, results.items));
        try o.out("\n");
    }
    return @intFromBool(failed);
}

// ---- run ----

fn runCommand(gpa: Allocator, io: std.Io, cmd: []const []const u8) !u8 {
    var p = runtime.prepare(gpa, io, cmd) catch |err| switch (err) {
        error.PythonNotInstalled, error.ToolNotInstalled => {
            std.debug.print("{s} is not an installed catalog tool (b2course deps install <id>)\n", .{cmd[0]});
            return 127;
        },
        else => return err,
    };
    defer p.deinit(gpa);
    var child = try std.process.spawn(io, .{ .argv = p.argv, .environ_map = p.env });
    const term = try child.wait(io);
    return switch (term) {
        .exited => |c| c,
        else => 1,
    };
}

// ---- verify (publishing check) ----

const VerifyResult = struct {
    id: []const u8,
    version: []const u8,
    platform: []const u8,
    ok: bool,
    checked: []const u8 = "", // "header", "checksum only"
    program: []const u8 = "",
    found: []const u8 = "",
    message: []const u8 = "",
};

fn verifyTools(a: Allocator, io: std.Io, o: Out, args: Args) !u8 {
    var platforms: []const []const u8 = &.{args.platform};
    if (args.all_platforms) platforms = &spec.known_platforms;
    var results: std.ArrayList(VerifyResult) = .empty;
    var failed = false;
    const tmp_root = try std.fs.path.join(a, &.{ try runtime.depsDirAlloc(a), ".verify" });
    defer std.Io.Dir.cwd().deleteTree(io, tmp_root) catch {};

    const from_root: ?std.json.Value = if (args.from.len > 0) blk: {
        const raw = std.Io.Dir.cwd().readFileAlloc(io, args.from, a, .limited(4 * 1024 * 1024)) catch {
            o.err("cannot read {s}\n", .{args.from});
            return 1;
        };
        break :blk std.json.parseFromSliceLeaky(std.json.Value, a, raw, .{}) catch {
            o.err("{s} is not valid JSON\n", .{args.from});
            return 1;
        };
    } else null;

    for (platforms) |p| {
        const tools = if (from_root) |root| try definedTools(a, root, p) else try selectTools(a, o, try catalog.load(a, p), args);
        for (tools) |t| {
            const target = t.file orelse {
                // A defined entry that has a file for this platform which can't be read.
                const listed = for (t.platforms) |x| {
                    if (std.mem.eql(u8, x, p)) break true;
                } else false;
                if (from_root != null and listed) {
                    try results.append(a, .{ .id = t.id, .version = t.version, .platform = p, .ok = false, .message = "invalid file entry (url, sha256 or bin)" });
                    failed = true;
                    o.err("- {s} {s} {s}: invalid file entry\n", .{ t.id, t.version, p });
                }
                continue;
            };
            var r: VerifyResult = .{ .id = t.id, .version = t.version, .platform = p, .ok = false };
            o.err("- {s} {s} {s}: {d:.0} MB … ", .{ t.id, t.version, p, mb(target.size) });
            const work = try std.fs.path.join(a, &.{ tmp_root, try std.fmt.allocPrint(a, "{s}-{s}", .{ t.id, p }) });
            try std.Io.Dir.cwd().createDirPath(io, work);
            defer std.Io.Dir.cwd().deleteTree(io, work) catch {};

            const mode: install.Unpack = if (canUnpackHere(target.url, p)) .unpack else .verify_only;
            if (install.fetchAndUnpack(a, io, 0, t.id, target, work, mode)) |out_dir| {
                if (mode == .verify_only) {
                    r.ok = true;
                    r.checked = "checksum only";
                } else {
                    try verifyHeader(a, io, &r, t, target, out_dir, p);
                }
            } else |e| {
                r.message = try a.dupe(u8, @errorName(e));
            }
            install.discardDownload(a, io, target);
            if (!r.ok) failed = true;
            o.err("{s} {s} {s}\n", .{ if (r.ok) "ok" else "FAILED", r.found, r.message });
            try results.append(a, r);
        }
    }
    if (args.markdown) {
        var aw: std.Io.Writer.Allocating = .init(a);
        const w = &aw.writer;
        try w.print("| Tool | Version | Platform | Result | Checked | Program |\n|---|---|---|---|---|---|\n", .{});
        for (results.items) |r| try w.print("| {s} | {s} | {s} | {s} | {s} | {s} {s} |\n", .{ r.id, r.version, r.platform, if (r.ok) "pass" else r.message, r.checked, r.program, r.found });
        try o.out(aw.writer.buffered());
    } else {
        try o.out(try json_util.stringifyAlloc(a, results.items));
        try o.out("\n");
    }
    return @intFromBool(failed);
}

/// Whole tool entries (`"files"`) in a course.json or plugin.json `requires`, for `platform`.
fn definedTools(a: Allocator, root: std.json.Value, platform: []const u8) ![]const catalog.Tool {
    var out: std.ArrayList(catalog.Tool) = .empty;
    for (json_util.getObjArray(root, "requires") orelse &[_]std.json.Value{}) |item| {
        if (item != .object or item.object.get("files") == null) continue;
        if (try catalog.parseTool(a, item, platform, "file", null)) |t| try out.append(a, t);
    }
    return out.items;
}

/// Archives unpack anywhere; a .dmg needs macOS and an .AppImage runs itself to unpack.
fn canUnpackHere(url: []const u8, platform: []const u8) bool {
    return switch (spec.archiveKind(url) orelse return false) {
        .dmg => builtin.os.tag == .macos,
        .appimage => std.mem.eql(u8, platform, spec.platform_key),
        else => true,
    };
}

fn verifyHeader(a: Allocator, io: std.Io, r: *VerifyResult, t: catalog.Tool, target: spec.ArchiveTarget, out_dir: []const u8, platform: []const u8) !void {
    const is_windows = std.mem.startsWith(u8, platform, "windows");
    const bins: []const []const u8 = if (target.bin.len > 0) target.bin else &.{"."};
    for (t.checks) |c| for (bins) |b| {
        const name = if (is_windows) try std.mem.concat(a, u8, &.{ c.command[0], ".exe" }) else c.command[0];
        const dir = try std.fs.path.join(a, &.{ out_dir, b });
        // macOS file systems ignore case ("blender" runs Blender.app/Contents/MacOS/Blender).
        const file = (if (std.mem.startsWith(u8, platform, "macos")) try findNoCase(a, io, dir, name) else name) orelse continue;
        const path = try std.fs.path.join(a, &.{ dir, file });
        var head: [4096]u8 = undefined;
        const n = readHead(io, path, &head) orelse continue;
        r.program = try std.fs.path.join(a, &.{ b, file });
        r.checked = "header";
        const found = binaryPlatform(head[0..n]) orelse {
            r.message = "not a PE, Mach-O or ELF program";
            return;
        };
        r.found = try std.fmt.allocPrint(a, "{s}-{s}{s}", .{ found.os, found.arch, if (found.universal) " (universal)" else "" });
        const want_os = platform[0..std.mem.indexOfScalar(u8, platform, '-').?];
        const want_arch = platform[want_os.len + 1 ..];
        const arch_ok = if (found.universal) found.hasArch(want_arch) else std.mem.eql(u8, found.arch, want_arch);
        r.ok = std.mem.eql(u8, found.os, want_os) and arch_ok;
        if (!r.ok) r.message = try std.fmt.allocPrint(a, "program is built for {s}, not {s}", .{ r.found, platform });
        return;
    };
    r.message = "the check program is not in the bin folder";
}

/// The entry of `dir` named `name` ignoring case.
fn findNoCase(a: Allocator, io: std.Io, dir: []const u8, name: []const u8) !?[]const u8 {
    var d = std.Io.Dir.cwd().openDir(io, dir, .{ .iterate = true }) catch return null;
    defer d.close(io);
    var it = d.iterate();
    while (try it.next(io)) |e| if (std.ascii.eqlIgnoreCase(e.name, name)) return try a.dupe(u8, e.name);
    return null;
}

fn readHead(io: std.Io, path: []const u8, buf: []u8) ?usize {
    var f = std.Io.Dir.cwd().openFile(io, path, .{}) catch return null;
    defer f.close(io);
    var rbuf: [1]u8 = undefined;
    var rd = f.reader(io, &rbuf);
    return rd.interface.readSliceShort(buf) catch null;
}

pub const BinaryPlatform = struct {
    os: []const u8,
    arch: []const u8,
    universal: bool = false,
    x86_64: bool = false,
    arm64: bool = false,

    fn hasArch(self: BinaryPlatform, arch: []const u8) bool {
        if (std.mem.eql(u8, arch, "x86_64")) return self.x86_64;
        if (std.mem.eql(u8, arch, "arm64")) return self.arm64;
        return false;
    }
};

fn archName(x86: bool, arm: bool) []const u8 {
    if (x86) return "x86_64";
    if (arm) return "arm64";
    return "other";
}

/// OS and architecture from a program's first bytes: PE (Windows), Mach-O thin or universal
/// (macOS) or ELF (Linux). Null when it is none of those.
pub fn binaryPlatform(h: []const u8) ?BinaryPlatform {
    const rd = std.mem.readInt;
    if (h.len >= 0x40 and h[0] == 'M' and h[1] == 'Z') {
        const pe: usize = rd(u32, h[0x3c..][0..4], .little);
        if (pe + 6 > h.len or !std.mem.eql(u8, h[pe..][0..4], "PE\x00\x00")) return null;
        const machine = rd(u16, h[pe + 4 ..][0..2], .little);
        return .{ .os = "windows", .arch = archName(machine == 0x8664, machine == 0xaa64) };
    }
    if (h.len >= 0x14 and std.mem.eql(u8, h[0..4], "\x7fELF")) {
        const little = h[5] == 1;
        const machine = rd(u16, h[0x12..][0..2], if (little) .little else .big);
        return .{ .os = "linux", .arch = archName(machine == 0x3e, machine == 0xb7) };
    }
    if (h.len >= 8 and rd(u32, h[0..4], .little) == 0xfeedfacf) {
        const cpu = rd(u32, h[4..8], .little);
        return .{ .os = "macos", .arch = archName(cpu == 0x01000007, cpu == 0x0100000c) };
    }
    if (h.len >= 8 and rd(u32, h[0..4], .big) == 0xcafebabe) {
        const n = rd(u32, h[4..8], .big);
        if (n == 0 or n > 8 or h.len < 8 + n * 20) return null;
        var bp: BinaryPlatform = .{ .os = "macos", .arch = "universal", .universal = true };
        for (0..n) |i| {
            const cpu = rd(u32, h[8 + i * 20 ..][0..4], .big);
            if (cpu == 0x01000007) bp.x86_64 = true;
            if (cpu == 0x0100000c) bp.arm64 = true;
        }
        return bp;
    }
    return null;
}

test "binary headers name OS and architecture" {
    var pe: [0x100]u8 = @splat(0);
    pe[0] = 'M';
    pe[1] = 'Z';
    std.mem.writeInt(u32, pe[0x3c..][0..4], 0x80, .little);
    @memcpy(pe[0x80..][0..4], "PE\x00\x00");
    std.mem.writeInt(u16, pe[0x84..][0..2], 0xaa64, .little);
    const w = binaryPlatform(&pe).?;
    try std.testing.expectEqualStrings("windows", w.os);
    try std.testing.expectEqualStrings("arm64", w.arch);

    var elf: [0x40]u8 = @splat(0);
    @memcpy(elf[0..4], "\x7fELF");
    elf[5] = 1;
    std.mem.writeInt(u16, elf[0x12..][0..2], 0x3e, .little);
    try std.testing.expectEqualStrings("x86_64", binaryPlatform(&elf).?.arch);

    var macho: [32]u8 = @splat(0);
    std.mem.writeInt(u32, macho[0..4], 0xfeedfacf, .little);
    std.mem.writeInt(u32, macho[4..8], 0x0100000c, .little);
    try std.testing.expectEqualStrings("macos", binaryPlatform(&macho).?.os);
    try std.testing.expectEqualStrings("arm64", binaryPlatform(&macho).?.arch);

    var fat: [48]u8 = @splat(0);
    std.mem.writeInt(u32, fat[0..4], 0xcafebabe, .big);
    std.mem.writeInt(u32, fat[4..8], 2, .big);
    std.mem.writeInt(u32, fat[8..12], 0x01000007, .big);
    std.mem.writeInt(u32, fat[28..32], 0x0100000c, .big);
    const u = binaryPlatform(&fat).?;
    try std.testing.expect(u.universal and u.hasArch("x86_64") and u.hasArch("arm64"));

    try std.testing.expect(binaryPlatform("#!/bin/sh\n") == null);
}
