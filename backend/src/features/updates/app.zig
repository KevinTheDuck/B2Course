//! App updates from GitHub Releases.
//!
//! Checking reads where `<releases>/latest` redirects to (no GitHub API, so no rate limit) and
//! compares that tag with this build's version. What can happen next depends on how B2Course runs:
//!   - portable (the unpacked download, with start.sh / start.bat / start.command next to the
//!     binary): the release's archive for this platform is downloaded, checked against the
//!     release's SHA256SUMS, unpacked next to the app and swapped in. The courses/ and sources/
//!     folders and plugins that didn't come with B2Course stay as they are; learners' data lives
//!     in the data folder anyway. Then the app restarts itself on the same port.
//!   - desktop (an installer put it there, so the package manager owns the files): the update is
//!     shown with a link to the release.
//!   - source (a checkout built with zig build): the update is shown; pull and rebuild.
//!
//! B2COURSE_RELEASES_URL points the updater at another releases folder (for testing, a loopback
//! http server laid out like GitHub's: <base>/latest redirecting to <base>/tag/v<x>, and files at
//! <base>/download/v<x>/<name>).
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");
const core_environ = @import("../../core/environ.zig");
const spec = @import("../deps/spec.zig");
const install = @import("../deps/install.zig");

pub const releases_url = "https://github.com/KevinTheDuck/B2Course/releases";
pub const releases_env = "B2COURSE_RELEASES_URL";
pub const max_age_s: i64 = 6 * 60 * 60;

pub const InstallKind = enum { portable, desktop, source };

/// This build's name in release file names, or null for a platform without downloads.
pub const target_name: ?[]const u8 = switch (builtin.os.tag) {
    .linux => switch (builtin.cpu.arch) {
        .x86_64 => "linux-x86_64",
        .aarch64 => "linux-arm64",
        else => null,
    },
    .windows => if (builtin.cpu.arch == .x86_64) "windows-x86_64" else null,
    .macos => switch (builtin.cpu.arch) {
        .x86_64 => "macos-x86_64",
        .aarch64 => "macos-arm64",
        else => null,
    },
    else => null,
};
const archive_ext = if (builtin.os.tag == .windows) "zip" else "tar.gz";
const exe_name = if (builtin.os.tag == .windows) "b2course.exe" else "b2course";
const start_scripts = [_][]const u8{ "start.sh", "start.bat", "start.command" };
/// Folders of a portable install that hold the user's things, never replaced.
const kept_folders = [_][]const u8{ "courses", "sources" };
const staging_name = ".update";
const old_name = ".update-old";

// ---- versions ----

pub const Version = struct {
    major: u32,
    minor: u32,
    patch: u32,

    fn order(a: Version, b: Version) std.math.Order {
        if (a.major != b.major) return std.math.order(a.major, b.major);
        if (a.minor != b.minor) return std.math.order(a.minor, b.minor);
        return std.math.order(a.patch, b.patch);
    }
};

/// "v0.3.2", "0.3.2" or "0.3.2-rc1" (the suffix is ignored).
pub fn parseVersion(text: []const u8) ?Version {
    var s = text;
    if (s.len > 0 and (s[0] == 'v' or s[0] == 'V')) s = s[1..];
    if (std.mem.indexOfAny(u8, s, "-+")) |i| s = s[0..i];
    var it = std.mem.splitScalar(u8, s, '.');
    var parts: [3]u32 = undefined;
    for (&parts) |*p| p.* = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null;
    if (it.next() != null) return null;
    return .{ .major = parts[0], .minor = parts[1], .patch = parts[2] };
}

pub fn isNewer(latest: []const u8, current: []const u8) bool {
    const l = parseVersion(latest) orelse return false;
    const c = parseVersion(current) orelse return false;
    return l.order(c) == .gt;
}

// ---- where and how this copy runs ----

pub const Install = struct { kind: InstallKind, dir: []const u8 };

pub fn detect(a: Allocator, io: std.Io) !Install {
    const dir = try std.process.executableDirPathAlloc(io, a);
    const norm = try a.dupe(u8, dir);
    std.mem.replaceScalar(u8, norm, '\\', '/');
    if (std.mem.endsWith(u8, norm, "/zig-out/bin")) return .{ .kind = .source, .dir = dir };
    for (start_scripts) |name| {
        const p = try std.fs.path.join(a, &.{ dir, name });
        if (exists(io, p)) return .{ .kind = .portable, .dir = dir };
    }
    return .{ .kind = .desktop, .dir = dir };
}

/// Where this copy was found when the process started. After an update the running binary itself
/// sits in .update-old/, so the folder can't be worked out from it again.
var startup_install: ?Install = null;

/// Records where this copy runs. Called once by main, before the server starts.
pub fn init(io: std.Io) void {
    const found = detect(std.heap.page_allocator, io) catch return;
    startup_install = found;
}

fn installFolder(a: Allocator, io: std.Io) !Install {
    return startup_install orelse detect(a, io);
}

fn exists(io: std.Io, path: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return true;
}

fn canWrite(a: Allocator, io: std.Io, dir: []const u8) bool {
    const p = std.fs.path.join(a, &.{ dir, ".b2course-write-test" }) catch return false;
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = "" }) catch return false;
    std.Io.Dir.cwd().deleteFile(io, p) catch {};
    return true;
}

fn releasesBase() []const u8 {
    if (core_environ.get()) |env| if (env.get(releases_env)) |v| {
        const t = std.mem.trimEnd(u8, v, "/");
        if (t.len > 0) return t;
    };
    return releases_url;
}

// ---- state shared by the checks, the install job and the restart ----

var mutex: std.Io.Mutex = .init;
/// One network check at a time.
var check_mutex: std.Io.Mutex = .init;
var latest_buf: [32]u8 = undefined;
var latest_len: usize = 0;
var checked_at: i64 = 0;
var error_buf: [256]u8 = undefined;
var error_len: usize = 0;
/// The version installed by an update, waiting for a restart ("" when none).
var installed_buf: [32]u8 = undefined;
var installed_len: usize = 0;
var job_id: u32 = 0;
/// The command line this process started with (for the restart). Set once by main.
var saved_args: []const []const u8 = &.{};

pub fn rememberArgs(args: []const []const u8) void {
    saved_args = args;
}

fn setBuf(buf: []u8, len: *usize, text: []const u8) void {
    const n = @min(buf.len, text.len);
    @memcpy(buf[0..n], text[0..n]);
    len.* = n;
}

fn nowSeconds(io: std.Io) i64 {
    return @intCast(@divTrunc(std.Io.Timestamp.now(io, .real).toMilliseconds(), 1000));
}

/// Asks GitHub for the newest release (at most every `max_age_s` unless `refresh`), then describes
/// the update as JSON. `current` is this build's version.
pub fn statusJson(a: Allocator, io: std.Io, current: []const u8, refresh: bool) ![]const u8 {
    const now = nowSeconds(io);
    mutex.lockUncancelable(io);
    const stale = refresh or checked_at == 0 or now - checked_at >= max_age_s;
    mutex.unlock(io);
    if (stale) {
        check_mutex.lockUncancelable(io);
        defer check_mutex.unlock(io);
        const result: anyerror![]const u8 = fetchLatestTag(a, io);
        mutex.lockUncancelable(io);
        defer mutex.unlock(io);
        checked_at = nowSeconds(io);
        if (result) |tag| {
            setBuf(&latest_buf, &latest_len, tag);
            error_len = 0;
        } else |err| setBuf(&error_buf, &error_len, switch (err) {
            error.NoRelease => "Couldn't check for updates.",
            error.UnknownHostName, error.ConnectionRefused, error.NetworkUnreachable, error.ConnectionTimedOut => "Couldn't check for updates. Check your internet connection.",
            error.TlsInitializationFailed, error.CertificateBundleLoadFailure => "Couldn't check for updates. Check your internet connection.",
            else => "Couldn't check for updates.",
        });
    }

    const where = try installFolder(a, io);
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    const latest = latest_buf[0..latest_len];
    const latest_version = if (latest.len > 0 and (latest[0] == 'v' or latest[0] == 'V')) latest[1..] else latest;
    const installed = installed_buf[0..installed_len];
    const available = isNewer(latest, current) and !std.mem.eql(u8, latest_version, installed);
    const can_install = where.kind == .portable and target_name != null and canWrite(a, io, where.dir);

    var aw: std.Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.writeAll("{\"current\":");
    try json_util.writeJsonString(w, current);
    try w.writeAll(",\"latest\":");
    try json_util.writeJsonString(w, latest_version);
    try w.print(",\"available\":{},\"install_kind\":\"{s}\",\"can_install\":{},\"platform\":", .{ available, @tagName(where.kind), can_install });
    try json_util.writeJsonString(w, target_name orelse "");
    try w.writeAll(",\"release_url\":");
    if (latest.len > 0)
        try json_util.writeJsonString(w, try std.fmt.allocPrint(a, "{s}/tag/{s}", .{ releasesBase(), latest }))
    else
        try json_util.writeJsonString(w, releasesBase());
    try w.print(",\"checked_at\":{d},\"error\":", .{checked_at});
    try json_util.writeJsonString(w, error_buf[0..error_len]);
    try w.writeAll(",\"installed\":");
    try json_util.writeJsonString(w, installed);
    try w.print(",\"job_id\":{d}}}", .{job_id});
    return aw.writer.buffered();
}

fn isTagChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '.' or c == '-' or c == '_' or c == '+';
}

/// The tag `<releases>/latest` redirects to.
fn fetchLatestTag(a: Allocator, io: std.Io) ![]const u8 {
    var client: std.http.Client = .{ .allocator = a, .io = io };
    defer client.deinit();
    const url = try std.fmt.allocPrint(a, "{s}/latest", .{releasesBase()});
    if (!spec.isAllowedDownloadUrl(url)) return error.UrlNotAllowed;
    var req = try client.request(.GET, try std.Uri.parse(url), .{
        .redirect_behavior = .unhandled,
        .headers = .{ .accept_encoding = .{ .override = "identity" }, .user_agent = .{ .override = "B2Course" } },
    });
    defer req.deinit();
    try req.sendBodiless();
    var head_buf: [16 * 1024]u8 = undefined;
    const response = try req.receiveHead(&head_buf);
    if (response.head.status == .not_found) return error.NoRelease;
    if (response.head.status.class() != .redirect) return error.HttpStatus;
    var it = response.head.iterateHeaders();
    while (it.next()) |h| if (std.ascii.eqlIgnoreCase(h.name, "location")) {
        const at = std.mem.lastIndexOf(u8, h.value, "/tag/") orelse return error.NoRelease;
        var tag = h.value[at + "/tag/".len ..];
        if (std.mem.indexOfAny(u8, tag, "?#/")) |i| tag = tag[0..i];
        if (tag.len == 0 or tag.len > latest_buf.len) return error.NoRelease;
        for (tag) |c| if (!isTagChar(c)) return error.NoRelease;
        return try a.dupe(u8, tag);
    };
    return error.NoRelease;
}

/// A small file (SHA256SUMS), following redirects.
fn fetchSmall(a: Allocator, io: std.Io, url: []const u8, max: usize) ![]u8 {
    if (!spec.isAllowedDownloadUrl(url)) return error.UrlNotAllowed;
    var client: std.http.Client = .{ .allocator = a, .io = io };
    defer client.deinit();
    var req = try client.request(.GET, try std.Uri.parse(url), .{
        .redirect_behavior = .init(8),
        .headers = .{ .accept_encoding = .{ .override = "identity" }, .user_agent = .{ .override = "B2Course" } },
    });
    defer req.deinit();
    try req.sendBodiless();
    var head_buf: [16 * 1024]u8 = undefined;
    var response = try req.receiveHead(&head_buf);
    if (response.head.status != .ok) return error.HttpStatus;
    var transfer_buf: [64]u8 = undefined;
    const body = response.reader(&transfer_buf);
    return body.allocRemaining(a, .limited(max)) catch |err| switch (err) {
        error.ReadFailed => return response.bodyErr() orelse error.ReadFailed,
        else => |e| return e,
    };
}

/// The checksum `sums` (sha256sum output) lists for `name`.
pub fn sha256For(sums: []const u8, name: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, sums, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        const sp = std.mem.indexOfAny(u8, line, " \t") orelse continue;
        const hex = line[0..sp];
        var file = std.mem.trimStart(u8, line[sp..], " \t");
        if (file.len > 0 and file[0] == '*') file = file[1..];
        if (hex.len != 64 or !std.mem.eql(u8, file, name)) continue;
        for (hex) |c| if (!std.ascii.isHex(c)) return null;
        return hex;
    }
    return null;
}

// ---- install (portable) ----

pub const StartError = error{ NotPortable, NoUpdate, NotWritable, UnsupportedPlatform, AlreadyInstalled };

/// Starts downloading and installing the newest release in the background; returns the job id
/// (the running one when an install is already going).
pub fn startInstall(gpa: Allocator, io: std.Io, current: []const u8) !u32 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const where = try installFolder(a, io);
    if (where.kind != .portable) return error.NotPortable;
    if (target_name == null) return error.UnsupportedPlatform;
    if (!canWrite(a, io, where.dir)) return error.NotWritable;

    mutex.lockUncancelable(io);
    const tag = try a.dupe(u8, latest_buf[0..latest_len]);
    const already = installed_len > 0;
    mutex.unlock(io);
    if (already) return error.AlreadyInstalled;
    if (!isNewer(tag, current)) return error.NoUpdate;

    const begun = try install.beginJob(io, "b2course", 0);
    if (!begun.new) return begun.id;
    mutex.lockUncancelable(io);
    job_id = begun.id;
    mutex.unlock(io);

    const work = try gpa.create(Work);
    work.* = .{ .gpa = gpa, .io = io, .job_id = begun.id, .arena = .init(gpa), .tag = undefined, .dir = undefined };
    work.tag = work.arena.allocator().dupe(u8, tag) catch |err| {
        work.arena.deinit();
        gpa.destroy(work);
        install.endJob(io, begun.id, .failed, "Out of memory");
        return err;
    };
    work.dir = try work.arena.allocator().dupe(u8, where.dir);
    const t = std.Thread.spawn(.{}, runInstall, .{work}) catch |err| {
        work.arena.deinit();
        gpa.destroy(work);
        install.endJob(io, begun.id, .failed, "Could not start the update thread");
        return err;
    };
    t.detach();
    return begun.id;
}

const Work = struct {
    gpa: Allocator,
    io: std.Io,
    job_id: u32,
    arena: std.heap.ArenaAllocator,
    tag: []const u8,
    dir: []const u8,
};

fn runInstall(work: *Work) void {
    defer {
        const gpa = work.gpa;
        work.arena.deinit();
        gpa.destroy(work);
    }
    const a = work.arena.allocator();
    const version = if (work.tag[0] == 'v' or work.tag[0] == 'V') work.tag[1..] else work.tag;
    installRelease(a, work.io, work.job_id, work.tag, version, work.dir) catch |err| {
        std.log.warn("update to {s} failed: {s}", .{ version, @errorName(err) });
        const msg: []const u8 = switch (err) {
            error.NoDownloadForPlatform => "There's no download for this computer.",
            error.PackageIncomplete => "The download was incomplete. Nothing was changed; try again.",
            error.SwapFailed => "Couldn't update B2Course's files. Close other programs using them and try again.",
            else => install.errorText(err),
        };
        install.endJob(work.io, work.job_id, .failed, msg);
        return;
    };
    mutex.lockUncancelable(work.io);
    setBuf(&installed_buf, &installed_len, version);
    mutex.unlock(work.io);
    const msg = std.fmt.allocPrint(a, "B2Course {s} is ready. Restart to finish updating.", .{version}) catch "Ready. Restart to finish updating.";
    install.endJob(work.io, work.job_id, .done, msg);
}

fn installRelease(a: Allocator, io: std.Io, id: u32, tag: []const u8, version: []const u8, install_dir: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    const pkg = try std.fmt.allocPrint(a, "b2course-{s}-{s}", .{ version, target_name.? });
    const asset = try std.fmt.allocPrint(a, "{s}.{s}", .{ pkg, archive_ext });
    const base = try std.fmt.allocPrint(a, "{s}/download/{s}", .{ releasesBase(), tag });

    const sums = try fetchSmall(a, io, try std.fmt.allocPrint(a, "{s}/SHA256SUMS", .{base}), 256 * 1024);
    const sha = sha256For(sums, asset) orelse return error.NoDownloadForPlatform;
    const target: spec.ArchiveTarget = .{
        .url = try std.fmt.allocPrint(a, "{s}/{s}", .{ base, asset }),
        .sha256 = try std.ascii.allocLowerString(a, sha),
        .bin = try a.dupe([]const u8, &.{pkg}),
    };

    // Unpacked inside the install folder, so the swap is a rename on the same drive.
    const staging = try std.fs.path.join(a, &.{ install_dir, staging_name });
    cwd.deleteTree(io, staging) catch {};
    try cwd.createDirPath(io, staging);
    defer cwd.deleteTree(io, staging) catch {};
    const out = try install.fetchAndUnpack(a, io, id, "b2course", target, staging, .unpack);
    const new_root = try std.fs.path.join(a, &.{ out, pkg });
    for ([_][]const u8{ exe_name, "frontend/dist/index.html" }) |must| {
        if (!exists(io, try std.fs.path.join(a, &.{ new_root, must }))) return error.PackageIncomplete;
    }
    try swapIn(a, io, install_dir, new_root);
    install.discardDownload(a, io, target);
}

const Move = struct { dst: []const u8, src: []const u8, backup: ?[]const u8 };

/// Moves everything in `new_root` into `install_dir`, the replaced items into `.update-old/`
/// (deleted on the next start). Plugins are replaced one by one, so plugins a course installed stay.
/// On failure every move is undone.
pub fn swapIn(a: Allocator, io: std.Io, install_dir: []const u8, new_root: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    const old_root = try std.fs.path.join(a, &.{ install_dir, old_name });
    cwd.deleteTree(io, old_root) catch {};
    try cwd.createDirPath(io, old_root);

    var moves: std.ArrayList(Move) = .empty;
    errdefer {
        var i = moves.items.len;
        while (i > 0) {
            i -= 1;
            const m = moves.items[i];
            renameRetry(io, m.dst, m.src) catch {};
            if (m.backup) |b| renameRetry(io, b, m.dst) catch {};
        }
    }

    var dir = try cwd.openDir(io, new_root, .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        const name = try a.dupe(u8, e.name);
        var kept = false;
        for (kept_folders) |k| kept = kept or std.mem.eql(u8, name, k);
        if (kept) continue;
        if (std.mem.eql(u8, name, "plugins") and e.kind == .directory) {
            const from = try std.fs.path.join(a, &.{ new_root, "plugins" });
            const to = try std.fs.path.join(a, &.{ install_dir, "plugins" });
            const backup = try std.fs.path.join(a, &.{ old_root, "plugins" });
            try cwd.createDirPath(io, to);
            try cwd.createDirPath(io, backup);
            var pd = try cwd.openDir(io, from, .{ .iterate = true });
            defer pd.close(io);
            var pit = pd.iterate();
            while (try pit.next(io)) |p| {
                try replaceOne(a, io, &moves, try std.fs.path.join(a, &.{ from, p.name }), try std.fs.path.join(a, &.{ to, p.name }), try std.fs.path.join(a, &.{ backup, p.name }));
            }
            continue;
        }
        try replaceOne(a, io, &moves, try std.fs.path.join(a, &.{ new_root, name }), try std.fs.path.join(a, &.{ install_dir, name }), try std.fs.path.join(a, &.{ old_root, name }));
    }
}

fn replaceOne(a: Allocator, io: std.Io, moves: *std.ArrayList(Move), src: []const u8, dst: []const u8, backup: []const u8) !void {
    var moved_old = false;
    if (exists(io, dst)) {
        renameRetry(io, dst, backup) catch return error.SwapFailed;
        moved_old = true;
    }
    renameRetry(io, src, dst) catch {
        if (moved_old) renameRetry(io, backup, dst) catch {};
        return error.SwapFailed;
    };
    try moves.append(a, .{ .dst = dst, .src = src, .backup = if (moved_old) backup else null });
}

/// Windows refuses to rename a folder while a file in it is open (the server may be sending one).
fn renameRetry(io: std.Io, from: []const u8, to: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    var tries: usize = 0;
    while (true) : (tries += 1) {
        cwd.rename(from, cwd, to, io) catch |err| {
            if (tries >= 20) return err;
            io.sleep(std.Io.Duration.fromMilliseconds(150), .awake) catch return err;
            continue;
        };
        return;
    }
}

/// Removes what an earlier update left behind. Called when the server starts.
pub fn cleanUp(a: Allocator, io: std.Io) void {
    const where = installFolder(a, io) catch return;
    if (where.kind != .portable) return;
    for ([_][]const u8{ old_name, staging_name }) |name| {
        const p = std.fs.path.join(a, &.{ where.dir, name }) catch continue;
        std.Io.Dir.cwd().deleteTree(io, p) catch {};
    }
}

// ---- restart ----

/// Path options carried over to the restarted process.
const kept_options = [_][]const u8{ "--host", "--courses-dir", "--plugins-dir", "--sources-dir", "--data-dir", "--frontend-dir" };

/// `<exe> serve <the same folders> --port <port> --no-open --restarted`.
pub fn restartArgv(a: Allocator, exe: []const u8, args: []const []const u8, port: u16) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    try out.appendSlice(a, &.{ exe, "serve" });
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        for (kept_options) |opt| if (std.mem.eql(u8, args[i], opt) and i + 1 < args.len) {
            try out.appendSlice(a, &.{ args[i], args[i + 1] });
            i += 1;
            break;
        };
        if (i < args.len and std.mem.eql(u8, args[i], "--port")) i += 1;
    }
    try out.appendSlice(a, &.{ "--port", try std.fmt.allocPrint(a, "{d}", .{port}), "--no-open", "--restarted" });
    return out.items;
}

pub fn pendingRestart(io: std.Io) bool {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    return installed_len > 0;
}

/// Restarts into the installed update shortly after the caller has answered the request.
pub fn restartSoon(gpa: Allocator, io: std.Io, port: u16) !void {
    const t = try std.Thread.spawn(.{}, restartNow, .{ gpa, io, port });
    t.detach();
}

fn restartNow(gpa: Allocator, io: std.Io, port: u16) void {
    io.sleep(std.Io.Duration.fromMilliseconds(400), .awake) catch {};
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const where = installFolder(a, io) catch return;
    const exe = std.fs.path.join(a, &.{ where.dir, exe_name }) catch return;
    const argv = restartArgv(a, exe, saved_args, port) catch return;
    if (builtin.os.tag == .windows) {
        // No exec on Windows: start the new copy in this console and leave; it waits for the port.
        _ = std.process.spawn(io, .{ .argv = argv }) catch |err| {
            std.log.err("restart failed: {s}", .{@errorName(err)});
            return;
        };
        std.process.exit(0);
    }
    // Same process, terminal and port; the listening socket closes on exec.
    const err = std.process.replace(io, .{ .argv = argv });
    std.log.err("restart failed: {s}", .{@errorName(err)});
}

test "versions" {
    try std.testing.expect(isNewer("v0.3.3", "0.3.2"));
    try std.testing.expect(isNewer("1.0.0", "0.9.12"));
    try std.testing.expect(!isNewer("v0.3.2", "0.3.2"));
    try std.testing.expect(!isNewer("v0.3.1", "0.3.2"));
    try std.testing.expect(!isNewer("nightly", "0.3.2"));
    try std.testing.expect(isNewer("v0.4.0-rc1", "0.3.9"));
}

test "checksum lines" {
    const sha = "abababababababababababababababababababababababababababababababab";
    const sums = sha ++ "  b2course-0.3.3-linux-x86_64.tar.gz\n" ++ "cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd *b2course-0.3.3-windows-x86_64.zip\r\n";
    try std.testing.expectEqualStrings(sha, sha256For(sums, "b2course-0.3.3-linux-x86_64.tar.gz").?);
    try std.testing.expectEqualStrings("cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd", sha256For(sums, "b2course-0.3.3-windows-x86_64.zip").?);
    try std.testing.expect(sha256For(sums, "b2course-0.3.3-macos-arm64.tar.gz") == null);
}

test "restart command keeps the folders and the port" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const argv = try restartArgv(arena.allocator(), "/app/b2course", &.{ "b2course", "serve", "--open", "--data-dir", "/d", "--port", "7420", "--plugins-dir", "/p" }, 7421);
    const want = [_][]const u8{ "/app/b2course", "serve", "--data-dir", "/d", "--plugins-dir", "/p", "--port", "7421", "--no-open", "--restarted" };
    try std.testing.expectEqual(want.len, argv.len);
    for (want, argv) |w, g| try std.testing.expectEqualStrings(w, g);
}

test "swap keeps courses and course-installed plugins, replaces the rest" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const files = [_][2][]const u8{
        .{ "app/b2course", "old" },
        .{ "app/frontend/dist/index.html", "old" },
        .{ "app/plugins/cpp-runner/plugin.json", "old" },
        .{ "app/plugins/from-a-course/plugin.json", "mine" },
        .{ "app/courses/my-course/course.json", "mine" },
        .{ "new/b2course", "new" },
        .{ "new/frontend/dist/index.html", "new" },
        .{ "new/plugins/cpp-runner/plugin.json", "new" },
        .{ "new/courses/.keep", "" },
        .{ "new/HOW_TO_START.txt", "new" },
    };
    for (files) |f| {
        if (std.fs.path.dirname(f[0])) |d| try tmp.dir.createDirPath(io, d);
        try tmp.dir.writeFile(io, .{ .sub_path = f[0], .data = f[1] });
    }
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    try swapIn(a, io, try std.fs.path.join(a, &.{ root, "app" }), try std.fs.path.join(a, &.{ root, "new" }));
    const expect = [_][2][]const u8{
        .{ "app/b2course", "new" },
        .{ "app/frontend/dist/index.html", "new" },
        .{ "app/plugins/cpp-runner/plugin.json", "new" },
        .{ "app/plugins/from-a-course/plugin.json", "mine" },
        .{ "app/courses/my-course/course.json", "mine" },
        .{ "app/HOW_TO_START.txt", "new" },
        .{ "app/.update-old/b2course", "old" },
    };
    for (expect) |f| try std.testing.expectEqualStrings(f[1], try tmp.dir.readFileAlloc(io, f[0], a, .limited(64)));
}
