//! .b2c bundles are plain zip files. Packing and unpacking are done in-process (no Python, no
//! zip/unzip tools), so import/export works on every OS out of the box.
//!
//! Writer: deflate (or store when that is smaller), forward-slash paths, `.git` skipped, fixed
//! timestamps so the same course always produces the same bundle. No zip64: bundles are capped
//! well below 4 GiB / 65k files.
//! Reader: `std.zip`, which rejects absolute paths and `..` components.
const std = @import("std");
const Allocator = std.mem.Allocator;
const flate = std.compress.flate;

const max_file_bytes = 256 * 1024 * 1024;
const max_entries = 60_000;
/// 1980-01-01 00:00 in DOS format (the zip epoch): deterministic output.
const dos_date: u16 = (0 << 9) | (1 << 5) | 1;
const dos_time: u16 = 0;

const CentralEntry = struct {
    name: []u8,
    method: u16,
    crc: u32,
    csize: u32,
    usize_: u32,
    offset: u32,
};

fn deflate(gpa: Allocator, data: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = try .initCapacity(gpa, @max(64, data.len / 2));
    errdefer out.deinit();
    const window = try gpa.alloc(u8, flate.max_window_len);
    defer gpa.free(window);
    const c = try gpa.create(flate.Compress);
    defer gpa.destroy(c);
    c.* = try flate.Compress.init(&out.writer, window, .raw, .default);
    try c.writer.writeAll(data);
    try c.finish();
    return out.toOwnedSlice();
}

/// Zips every file under `source_dir` (skipping `.git`) into `output_zip_path`.
pub fn packDirectoryToZip(gpa: Allocator, io: std.Io, source_dir: []const u8, output_zip_path: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(output_zip_path)) |parent| try cwd.createDirPath(io, parent);

    var src = try cwd.openDir(io, source_dir, .{ .iterate = true });
    defer src.close(io);

    // Collect paths first so the archive order is stable (sorted) on every OS.
    var paths: std.ArrayList([]u8) = .empty;
    defer {
        for (paths.items) |p| gpa.free(p);
        paths.deinit(gpa);
    }
    {
        var walker = try src.walkSelectively(gpa);
        defer walker.deinit();
        while (try walker.next(io)) |e| {
            switch (e.kind) {
                .directory => if (!std.mem.eql(u8, e.basename, ".git")) try walker.enter(io, e),
                .file => {
                    if (paths.items.len >= max_entries) return error.ZipTooManyFiles;
                    const p = try gpa.dupe(u8, e.path);
                    std.mem.replaceScalar(u8, p, '\\', '/');
                    try paths.append(gpa, p);
                },
                else => {},
            }
        }
    }
    std.mem.sort([]u8, paths.items, {}, struct {
        fn lt(_: void, a: []u8, b: []u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lt);

    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const w = &out.writer;

    var central: std.ArrayList(CentralEntry) = .empty;
    defer {
        for (central.items) |e| gpa.free(e.name);
        central.deinit(gpa);
    }

    for (paths.items) |rel| {
        const data = try src.readFileAlloc(io, rel, gpa, .limited(max_file_bytes));
        defer gpa.free(data);
        const crc = std.hash.Crc32.hash(data);
        const packed_data = try deflate(gpa, data);
        defer gpa.free(packed_data);
        const use_deflate = packed_data.len < data.len;
        const body = if (use_deflate) packed_data else data;
        const method: u16 = if (use_deflate) 8 else 0;

        const offset = out.writer.end;
        if (offset + body.len + rel.len + 64 > std.math.maxInt(u32)) return error.ZipTooLarge;

        try w.writeAll(&std.zip.local_file_header_sig);
        try w.writeInt(u16, 20, .little); // version needed
        try w.writeInt(u16, 0x0800, .little); // flags: UTF-8 names
        try w.writeInt(u16, method, .little);
        try w.writeInt(u16, dos_time, .little);
        try w.writeInt(u16, dos_date, .little);
        try w.writeInt(u32, crc, .little);
        try w.writeInt(u32, @intCast(body.len), .little);
        try w.writeInt(u32, @intCast(data.len), .little);
        try w.writeInt(u16, @intCast(rel.len), .little);
        try w.writeInt(u16, 0, .little); // extra len
        try w.writeAll(rel);
        try w.writeAll(body);

        try central.append(gpa, .{
            .name = try gpa.dupe(u8, rel),
            .method = method,
            .crc = crc,
            .csize = @intCast(body.len),
            .usize_ = @intCast(data.len),
            .offset = @intCast(offset),
        });
    }

    const cd_start = out.writer.end;
    for (central.items) |e| {
        try w.writeAll(&std.zip.central_file_header_sig);
        try w.writeInt(u16, 20, .little); // version made by
        try w.writeInt(u16, 20, .little); // version needed
        try w.writeInt(u16, 0x0800, .little);
        try w.writeInt(u16, e.method, .little);
        try w.writeInt(u16, dos_time, .little);
        try w.writeInt(u16, dos_date, .little);
        try w.writeInt(u32, e.crc, .little);
        try w.writeInt(u32, e.csize, .little);
        try w.writeInt(u32, e.usize_, .little);
        try w.writeInt(u16, @intCast(e.name.len), .little);
        try w.writeInt(u16, 0, .little); // extra
        try w.writeInt(u16, 0, .little); // comment
        try w.writeInt(u16, 0, .little); // disk number
        try w.writeInt(u16, 0, .little); // internal attrs
        try w.writeInt(u32, 0, .little); // external attrs
        try w.writeInt(u32, e.offset, .little);
        try w.writeAll(e.name);
    }
    const cd_size = out.writer.end - cd_start;
    if (cd_start + cd_size > std.math.maxInt(u32)) return error.ZipTooLarge;

    try w.writeAll(&std.zip.end_record_sig);
    try w.writeInt(u16, 0, .little); // disk
    try w.writeInt(u16, 0, .little); // disk with CD
    try w.writeInt(u16, @intCast(central.items.len), .little);
    try w.writeInt(u16, @intCast(central.items.len), .little);
    try w.writeInt(u32, @intCast(cd_size), .little);
    try w.writeInt(u32, @intCast(cd_start), .little);
    try w.writeInt(u16, 0, .little); // comment len

    try cwd.writeFile(io, .{ .sub_path = output_zip_path, .data = out.writer.buffered() });
}

/// Extracts `zip_path` into `dest_dir` (created if needed). Entries with absolute paths or `..`
/// are rejected by `std.zip`.
pub fn unpackZipToDirectory(gpa: Allocator, io: std.Io, zip_path: []const u8, dest_dir: []const u8) !void {
    _ = gpa;
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, dest_dir);
    var dest = try cwd.openDir(io, dest_dir, .{});
    defer dest.close(io);

    var file = try cwd.openFile(io, zip_path, .{});
    defer file.close(io);
    var buf: [16 * 1024]u8 = undefined;
    var reader = file.reader(io, &buf);
    std.zip.extract(dest, &reader, .{ .allow_backslashes = true }) catch |err| switch (err) {
        error.ZipBadFilename => return error.UnsafeZipPath,
        else => return error.ZipUnpackFailed,
    };
}

test "zip round trip: pack then unpack restores every file" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(root);

    const src = try std.fs.path.join(gpa, &.{ root, "src" });
    defer gpa.free(src);
    const files = [_]struct { p: []const u8, d: []const u8 }{
        .{ .p = "course.json", .d = "{\"id\":\"demo\"}" },
        .{ .p = "chapters/01/lesson.md", .d = "# Hello\nThe same line again and again compresses well. The same line again and again compresses well. The same line again and again compresses well.\n" },
        .{ .p = "plugins/x/backend/run.py", .d = "print('hi')\n" },
        .{ .p = "empty.txt", .d = "" },
    };
    for (files) |f| {
        const full = try std.fs.path.join(gpa, &.{ src, f.p });
        defer gpa.free(full);
        try std.Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(full).?);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = full, .data = f.d });
    }
    const git_file = try std.fs.path.join(gpa, &.{ src, ".git", "HEAD" });
    defer gpa.free(git_file);
    try std.Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(git_file).?);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = git_file, .data = "ref" });

    const zip = try std.fs.path.join(gpa, &.{ root, "out", "demo.b2c" });
    defer gpa.free(zip);
    try packDirectoryToZip(gpa, io, src, zip);

    const dst = try std.fs.path.join(gpa, &.{ root, "dst" });
    defer gpa.free(dst);
    try unpackZipToDirectory(gpa, io, zip, dst);

    for (files) |f| {
        const full = try std.fs.path.join(gpa, &.{ dst, f.p });
        defer gpa.free(full);
        const got = try std.Io.Dir.cwd().readFileAlloc(io, full, gpa, .limited(1 << 20));
        defer gpa.free(got);
        try std.testing.expectEqualStrings(f.d, got);
    }
    const no_git = try std.fs.path.join(gpa, &.{ dst, ".git" });
    defer gpa.free(no_git);
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(io, no_git, .{}));
}
