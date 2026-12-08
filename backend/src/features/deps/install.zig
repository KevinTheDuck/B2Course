//! Installs a tool's portable build: download (https, or loopback http), verify the pinned
//! sha256, unpack into `<data>/deps/<id>-<version>/`, and record it in installed.json. Runs on a
//! background thread; the UI polls the job for progress.
//!
//! Formats: .tar.gz / .tgz / .tar.xz / .zip anywhere; .dmg on macOS (mounted read-only with
//! hdiutil, its bundles copied out, then detached: no admin rights); .AppImage on Linux (unpacked
//! with its own --appimage-extract, so FUSE is not needed, plus `bin/<id>` pointing at AppRun).
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const zip_util = @import("../../core/zip_util.zig");
const process_runner = @import("../../core/process_runner.zig");
const xz = @import("../../core/xz.zig");
const spec = @import("spec.zig");
const runtime = @import("runtime.zig");

pub const max_download_bytes: u64 = 2 * 1024 * 1024 * 1024;

pub const State = enum { running, done, failed };
pub const Phase = enum { starting, download, verify, extract, finish };

pub const Job = struct {
    id: u32 = 0,
    dep_id_buf: [64]u8 = undefined,
    dep_id_len: usize = 0,
    state: State = .running,
    phase: Phase = .starting,
    received: u64 = 0,
    total: u64 = 0,
    message_buf: [512]u8 = undefined,
    message_len: usize = 0,

    pub fn depId(self: *const Job) []const u8 {
        return self.dep_id_buf[0..self.dep_id_len];
    }
    pub fn message(self: *const Job) []const u8 {
        return self.message_buf[0..self.message_len];
    }
};

const max_jobs = 16;
var jobs: [max_jobs]Job = @splat(.{});
var next_job_id: u32 = 1;
var jobs_mutex: std.Io.Mutex = .init;

fn setMessage(job: *Job, msg: []const u8) void {
    const n = @min(msg.len, job.message_buf.len);
    @memcpy(job.message_buf[0..n], msg[0..n]);
    job.message_len = n;
}

/// Snapshot of a job (null when unknown or already recycled).
pub fn getJob(io: std.Io, id: u32) ?Job {
    jobs_mutex.lockUncancelable(io);
    defer jobs_mutex.unlock(io);
    for (&jobs) |*j| if (j.id == id) return j.*;
    return null;
}

/// The running job for a dependency, if any (one install per dependency at a time).
fn runningFor(dep_id: []const u8) ?u32 {
    for (&jobs) |*j| if (j.id != 0 and j.state == .running and std.mem.eql(u8, j.depId(), dep_id)) return j.id;
    return null;
}

const Work = struct {
    gpa: Allocator,
    io: std.Io,
    job_id: u32,
    arena: std.heap.ArenaAllocator,
    dep_id: []const u8,
    version: []const u8,
    target: spec.ArchiveTarget,
    env: []const runtime.EnvVar,
};

/// Starts installing `target` for `dep_id` in the background and returns the job id. If the
/// same dependency is already being installed, returns that job instead.
pub fn start(gpa: Allocator, io: std.Io, dep_id: []const u8, version: []const u8, target: spec.ArchiveTarget, env: []const runtime.EnvVar) !u32 {
    if (!spec.isSafeDepId(dep_id) or !spec.isSafeDepId(version)) return error.InvalidId;

    jobs_mutex.lockUncancelable(io);
    if (runningFor(dep_id)) |id| {
        jobs_mutex.unlock(io);
        return id;
    }
    // Reuse a free slot, else the oldest finished one.
    var slot: ?*Job = null;
    for (&jobs) |*j| if (j.id == 0) {
        slot = j;
        break;
    };
    if (slot == null) {
        var oldest: u32 = std.math.maxInt(u32);
        for (&jobs) |*j| if (j.state != .running and j.id < oldest) {
            oldest = j.id;
            slot = j;
        };
    }
    const job = slot orelse {
        jobs_mutex.unlock(io);
        return error.TooManyInstalls;
    };
    const id = next_job_id;
    next_job_id += 1;
    job.* = .{ .id = id, .total = target.size };
    @memcpy(job.dep_id_buf[0..dep_id.len], dep_id);
    job.dep_id_len = dep_id.len;
    jobs_mutex.unlock(io);

    const work = try gpa.create(Work);
    work.* = .{ .gpa = gpa, .io = io, .job_id = id, .arena = .init(gpa), .dep_id = undefined, .version = undefined, .target = undefined, .env = undefined };
    const a = work.arena.allocator();
    work.dep_id = try a.dupe(u8, dep_id);
    work.version = try a.dupe(u8, version);
    var bins: std.ArrayList([]const u8) = .empty;
    for (target.bin) |b| try bins.append(a, try a.dupe(u8, b));
    work.target = .{ .url = try a.dupe(u8, target.url), .sha256 = try a.dupe(u8, target.sha256), .size = target.size, .bin = bins.items };
    var vars: std.ArrayList(runtime.EnvVar) = .empty;
    for (env) |e| try vars.append(a, .{ .name = try a.dupe(u8, e.name), .value = try a.dupe(u8, e.value) });
    work.env = vars.items;

    const t = std.Thread.spawn(.{}, runWork, .{work}) catch |err| {
        work.arena.deinit();
        gpa.destroy(work);
        finish(io, id, .failed, "Could not start the installer thread");
        return err;
    };
    t.detach();
    return id;
}

fn update(io: std.Io, id: u32, phase: Phase, received: ?u64, total: ?u64) void {
    jobs_mutex.lockUncancelable(io);
    defer jobs_mutex.unlock(io);
    for (&jobs) |*j| if (j.id == id) {
        j.phase = phase;
        if (received) |r| j.received = r;
        if (total) |t| j.total = t;
    };
}

fn finish(io: std.Io, id: u32, state: State, msg: []const u8) void {
    jobs_mutex.lockUncancelable(io);
    defer jobs_mutex.unlock(io);
    for (&jobs) |*j| if (j.id == id) {
        j.state = state;
        j.phase = .finish;
        setMessage(j, msg);
    };
}

fn runWork(work: *Work) void {
    defer {
        const gpa = work.gpa;
        work.arena.deinit();
        gpa.destroy(work);
    }
    const a = work.arena.allocator();
    installArchive(a, work.io, work.job_id, work.dep_id, work.version, work.target, work.env) catch |err| {
        const msg = std.fmt.allocPrint(a, "{s}", .{describeError(err)}) catch "Install failed";
        finish(work.io, work.job_id, .failed, msg);
        return;
    };
    const msg = std.fmt.allocPrint(a, "Installed {s} {s}", .{ work.dep_id, work.version }) catch "Installed";
    finish(work.io, work.job_id, .done, msg);
}

fn describeError(err: anyerror) []const u8 {
    return switch (err) {
        error.ChecksumMismatch => "The download does not match its pinned SHA-256 checksum, so it was discarded.",
        error.DownloadTooLarge => "The download is larger than allowed.",
        error.HttpStatus => "The download server refused the request.",
        error.UnsupportedArchive => "Unsupported file type (use .tar.gz, .tgz, .tar.xz, .zip, .dmg or .AppImage).",
        error.BinFolderMissing => "The archive unpacked, but its bin folder was not where the recipe says.",
        error.DmgNeedsMacos => "A .dmg can only be unpacked on macOS.",
        error.DmgAttachFailed => "macOS could not open the .dmg (hdiutil attach failed).",
        error.CopyFailed => "Copying the app out of the .dmg failed.",
        error.AppImageNeedsLinux => "An .AppImage can only be unpacked on Linux.",
        error.AppImageExtractFailed => "The AppImage could not unpack itself (--appimage-extract failed).",
        error.CorruptXz, error.TruncatedXz, error.NotXz => "The .tar.xz file is damaged.",
        error.XzDictionaryTooLarge, error.UnsupportedXzOptions => "The .tar.xz file uses xz settings B2Course does not support.",
        error.TarUnsupportedHeader => "The archive contains an entry type B2Course cannot unpack (for example a hard link).",
        error.UrlNotAllowed => "Only https downloads are allowed.",
        error.UnknownHostName, error.ConnectionRefused, error.NetworkUnreachable, error.ConnectionTimedOut => "Could not reach the download server. Check your internet connection.",
        error.TlsInitializationFailed, error.CertificateBundleLoadFailure => "Secure connection failed (TLS / certificates).",
        else => @errorName(err),
    };
}

const ArchiveKind = spec.ArchiveKind;
const archiveKind = spec.archiveKind;

pub fn installArchive(a: Allocator, io: std.Io, job_id: u32, dep_id: []const u8, version: []const u8, target: spec.ArchiveTarget, env: []const runtime.EnvVar) !void {
    const cwd = std.Io.Dir.cwd();
    const deps_dir = try runtime.depsDirAlloc(a);
    try cwd.createDirPath(io, deps_dir);

    var rnd: [6]u8 = undefined;
    io.random(&rnd);
    const work_name = try std.fmt.allocPrint(a, ".work-{s}-{x}", .{ dep_id, rnd });
    const work_dir = try std.fs.path.join(a, &.{ deps_dir, work_name });
    try cwd.createDirPath(io, work_dir);
    defer cwd.deleteTree(io, work_dir) catch {};

    const out_dir = try fetchAndUnpack(a, io, job_id, dep_id, target, work_dir, .unpack);

    // Move into place and record it.
    const final_name = try std.fmt.allocPrint(a, "{s}-{s}", .{ dep_id, version });
    const final_dir = try std.fs.path.join(a, &.{ deps_dir, final_name });
    runtime.lock(io);
    defer runtime.unlock(io);
    cwd.deleteTree(io, final_dir) catch {};
    try cwd.rename(out_dir, cwd, final_dir, io);

    const list = try runtime.loadInstalled(a, io);
    var next: std.ArrayList(runtime.Installed) = .empty;
    for (list) |d| {
        if (std.mem.eql(u8, d.id, dep_id)) {
            if (!std.mem.eql(u8, d.dir, final_name)) {
                const old = try std.fs.path.join(a, &.{ deps_dir, d.dir });
                cwd.deleteTree(io, old) catch {};
            }
            continue;
        }
        try next.append(a, d);
    }
    try next.append(a, .{ .id = dep_id, .version = version, .dir = final_name, .bin = target.bin, .env = env });
    try runtime.saveInstalled(a, io, next.items);
    runtime.invalidate();
}

pub const Unpack = enum {
    /// Unpack and confirm the bin folders exist.
    unpack,
    /// Download and verify the checksum only (a format this OS cannot unpack).
    verify_only,
};

/// Downloads `target` into `work_dir`, verifies its sha256 and (with `.unpack`) unpacks it into
/// `<work_dir>/out`, confirming every bin folder exists. Returns the out folder.
pub fn fetchAndUnpack(a: Allocator, io: std.Io, job_id: u32, dep_id: []const u8, target: spec.ArchiveTarget, work_dir: []const u8, mode: Unpack) ![]const u8 {
    if (!spec.isAllowedDownloadUrl(target.url)) return error.UrlNotAllowed;
    const kind = archiveKind(target.url) orelse return error.UnsupportedArchive;
    const cwd = std.Io.Dir.cwd();

    // 1. download + hash
    const archive_path = try std.fs.path.join(a, &.{ work_dir, "download" });
    update(io, job_id, .download, 0, null);
    const digest = try download(a, io, job_id, target.url, archive_path, target.size);
    update(io, job_id, .verify, null, null);
    const hex = std.fmt.bytesToHex(digest, .lower);
    if (!std.mem.eql(u8, &hex, target.sha256)) return error.ChecksumMismatch;

    // 2. unpack
    const out_dir = try std.fs.path.join(a, &.{ work_dir, "out" });
    try cwd.createDirPath(io, out_dir);
    if (mode == .verify_only) return out_dir;
    update(io, job_id, .extract, null, null);
    switch (kind) {
        .zip => try zip_util.unpackZipToDirectory(a, io, archive_path, out_dir),
        .tar_gz, .tar_xz => try untar(a, io, archive_path, out_dir, kind),
        .dmg => try unpackDmg(a, io, archive_path, out_dir, work_dir),
        .appimage => try unpackAppImage(a, io, archive_path, out_dir, dep_id),
    }
    for (target.bin) |b| {
        const p = try std.fs.path.join(a, &.{ out_dir, b });
        var d = cwd.openDir(io, p, .{ .iterate = true }) catch return error.BinFolderMissing;
        defer d.close(io);
        // Zip archives carry no Unix permissions: make the programs in bin folders runnable.
        if (kind == .zip and std.Io.File.Permissions.has_executable_bit) {
            var it = d.iterate();
            while (try it.next(io)) |e| {
                if (e.kind != .file) continue;
                d.setFilePermissions(io, e.name, @fromBackingInt(@intCast(0o755)), .{}) catch {};
            }
        }
    }
    return out_dir;
}

/// Mounts the image read-only and out of sight, copies its top-level bundles and folders (not the
/// "Applications" shortcut or hidden files) with `ditto`, and detaches it. No admin rights.
fn unpackDmg(a: Allocator, io: std.Io, image: []const u8, out_dir: []const u8, work_dir: []const u8) !void {
    if (builtin.os.tag != .macos) return error.DmgNeedsMacos;
    const cwd = std.Io.Dir.cwd();
    const mnt = try std.fs.path.join(a, &.{ work_dir, "mnt" });
    try cwd.createDirPath(io, mnt);
    var attach = try process_runner.runCapture(a, io, &.{ "hdiutil", "attach", "-nobrowse", "-readonly", "-noautoopen", "-noverify", "-mountpoint", mnt, image }, null, 300_000, 64 * 1024);
    defer attach.deinit(a);
    if (attach.timed_out or attach.exit_code != 0) return error.DmgAttachFailed;
    defer {
        var det = process_runner.runCapture(a, io, &.{ "hdiutil", "detach", mnt, "-force" }, null, 60_000, 64 * 1024) catch null;
        if (det) |*d| d.deinit(a);
    }

    var dir = try cwd.openDir(io, mnt, .{ .iterate = true });
    defer dir.close(io);
    var copied: usize = 0;
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (e.name.len == 0 or e.name[0] == '.' or e.kind == .sym_link) continue;
        const from = try std.fs.path.join(a, &.{ mnt, e.name });
        const to = try std.fs.path.join(a, &.{ out_dir, e.name });
        var cp = try process_runner.runCapture(a, io, &.{ "ditto", from, to }, null, 0, 64 * 1024);
        defer cp.deinit(a);
        if (cp.exit_code != 0) return error.CopyFailed;
        copied += 1;
    }
    if (copied == 0) return error.CopyFailed;
}

/// Runs the AppImage's own `--appimage-extract` in the out folder (giving `squashfs-root/`), then
/// adds `bin/<id>` pointing at its AppRun, so the program runs without FUSE and starts fast.
fn unpackAppImage(a: Allocator, io: std.Io, file: []const u8, out_dir: []const u8, dep_id: []const u8) !void {
    if (builtin.os.tag != .linux) return error.AppImageNeedsLinux;
    const cwd = std.Io.Dir.cwd();
    try cwd.setFilePermissions(io, file, @fromBackingInt(@intCast(0o755)), .{});
    var res = try process_runner.runCapture(a, io, &.{ file, "--appimage-extract" }, out_dir, 600_000, 64 * 1024);
    defer res.deinit(a);
    if (res.timed_out or res.exit_code != 0) return error.AppImageExtractFailed;
    const bin_dir = try std.fs.path.join(a, &.{ out_dir, "bin" });
    try cwd.createDirPath(io, bin_dir);
    var bin = try cwd.openDir(io, bin_dir, .{});
    defer bin.close(io);
    try bin.symLink(io, "../squashfs-root/AppRun", dep_id, .{});
}

/// Removes a managed install. Returns false when it was not installed.
pub fn remove(a: Allocator, io: std.Io, dep_id: []const u8) !bool {
    runtime.lock(io);
    defer runtime.unlock(io);
    const deps_dir = try runtime.depsDirAlloc(a);
    const list = try runtime.loadInstalled(a, io);
    var next: std.ArrayList(runtime.Installed) = .empty;
    var found = false;
    for (list) |d| {
        if (std.mem.eql(u8, d.id, dep_id)) {
            found = true;
            const p = try std.fs.path.join(a, &.{ deps_dir, d.dir });
            std.Io.Dir.cwd().deleteTree(io, p) catch {};
            continue;
        }
        try next.append(a, d);
    }
    if (found) try runtime.saveInstalled(a, io, next.items);
    runtime.invalidate();
    return found;
}

fn download(a: Allocator, io: std.Io, job_id: u32, url: []const u8, dest: []const u8, expected_size: u64) ![32]u8 {
    var client: std.http.Client = .{ .allocator = a, .io = io };
    defer client.deinit();

    const uri = try std.Uri.parse(url);
    var req = try client.request(.GET, uri, .{
        .redirect_behavior = @fromBackingInt(@intCast(8)),
        .headers = .{ .accept_encoding = .{ .override = "identity" }, .user_agent = .{ .override = "B2Course" } },
    });
    defer req.deinit();
    try req.sendBodiless();
    var redirect_buf: [8 * 1024]u8 = undefined;
    var response = try req.receiveHead(&redirect_buf);
    if (response.head.status != .ok) return error.HttpStatus;
    const total: u64 = response.head.content_length orelse expected_size;
    if (total > max_download_bytes) return error.DownloadTooLarge;
    update(io, job_id, .download, 0, total);

    var file = try std.Io.Dir.cwd().createFile(io, dest, .{});
    defer file.close(io);
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var transfer_buf: [64]u8 = undefined;
    const body = response.reader(&transfer_buf);
    var chunk: [64 * 1024]u8 = undefined;
    var received: u64 = 0;
    var last_report: u64 = 0;
    while (true) {
        const n = body.readSliceShort(&chunk) catch |err| switch (err) {
            error.ReadFailed => return response.bodyErr() orelse error.ReadFailed,
        };
        if (n == 0) break;
        received += n;
        if (received > max_download_bytes) return error.DownloadTooLarge;
        hasher.update(chunk[0..n]);
        try file.writeStreamingAll(io, chunk[0..n]);
        if (received - last_report >= 256 * 1024) {
            update(io, job_id, .download, received, null);
            last_report = received;
        }
    }
    update(io, job_id, .download, received, null);
    return hasher.finalResult();
}

fn untar(a: Allocator, io: std.Io, archive_path: []const u8, out_dir: []const u8, kind: ArchiveKind) !void {
    const cwd = std.Io.Dir.cwd();
    var file = try cwd.openFile(io, archive_path, .{});
    defer file.close(io);
    var file_buf: [64 * 1024]u8 = undefined;
    var fr = file.reader(io, &file_buf);
    var dest = try cwd.openDir(io, out_dir, .{});
    defer dest.close(io);

    switch (kind) {
        .tar_gz => {
            var window: [std.compress.flate.max_window_len]u8 = undefined;
            var gz: std.compress.flate.Decompress = .init(&fr.interface, .gzip, &window);
            try std.tar.extract(io, dest, &gz.reader, .{ .mode_mode = .executable_bit_only });
        },
        .tar_xz => {
            const buf = try a.alloc(u8, 64 * 1024);
            var d = try xz.Decompress.init(&fr.interface, buf, xz.default_dict_max);
            defer d.deinit();
            std.tar.extract(io, dest, &d.reader, .{ .mode_mode = .executable_bit_only }) catch |e| {
                if (e == error.ReadFailed) if (d.err) |de| return de;
                return e;
            };
        },
        else => unreachable,
    }
}

test "archive kind from url" {
    try std.testing.expectEqual(ArchiveKind.tar_gz, archiveKind("https://x/y/cpython-3.12%2B1-install_only.tar.gz").?);
    try std.testing.expectEqual(ArchiveKind.zip, archiveKind("https://go.dev/dl/go1.27.4.windows-amd64.zip?x=1").?);
    try std.testing.expectEqual(ArchiveKind.tar_xz, archiveKind("https://x/node.tar.xz").?);
    try std.testing.expectEqual(ArchiveKind.dmg, archiveKind("https://x/blender-4.5.17-macos-arm64.dmg").?);
    try std.testing.expectEqual(ArchiveKind.appimage, archiveKind("https://x/krita-5.2.6-x86_64.AppImage").?);
    try std.testing.expect(archiveKind("https://x/setup.exe") == null);
}
