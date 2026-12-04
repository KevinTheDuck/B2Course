const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const process_runner = @import("process_runner.zig");

/// Cross-platform .b2c zip packer/unpacker.
/// Uses Python's standard-library zipfile when available, falling back to zip/unzip.
pub fn packDirectoryToZip(
    gpa: Allocator,
    io: std.Io,
    source_dir: []const u8,
    output_zip_path: []const u8,
) !void {
    const py_cmd = if (builtin.os.tag == .windows) "python" else "python3";
    const script =
        "import os, sys, zipfile\n" ++
        "src, out = sys.argv[1], sys.argv[2]\n" ++
        "os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)\n" ++
        "with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as zf:\n" ++
        "    for root, dirs, files in os.walk(src):\n" ++
        "        dirs[:] = [d for d in dirs if d != '.git']\n" ++
        "        for f in files:\n" ++
        "            full = os.path.join(root, f)\n" ++
        "            rel = os.path.relpath(full, src)\n" ++
        "            zf.write(full, rel)\n";

    var res = try process_runner.runCapture(
        gpa,
        io,
        &.{ py_cmd, "-c", script, source_dir, output_zip_path },
        null,
        60_000,
        1024 * 1024,
    );
    defer res.deinit(gpa);
    if (res.exit_code != 0) return error.ZipPackFailed;
}

pub fn unpackZipToDirectory(
    gpa: Allocator,
    io: std.Io,
    zip_path: []const u8,
    dest_dir: []const u8,
) !void {
    const py_cmd = if (builtin.os.tag == .windows) "python" else "python3";
    const script =
        "import os, sys, zipfile\n" ++
        "zp, dst = sys.argv[1], sys.argv[2]\n" ++
        "os.makedirs(dst, exist_ok=True)\n" ++
        "abs_dst = os.path.abspath(dst)\n" ++
        "with zipfile.ZipFile(zp, 'r') as zf:\n" ++
        "    for m in zf.infolist():\n" ++
        "        target = os.path.abspath(os.path.join(abs_dst, m.filename))\n" ++
        "        if not (target == abs_dst or target.startswith(abs_dst + os.sep)):\n" ++
        "            raise RuntimeError('Unsafe zip path: ' + m.filename)\n" ++
        "    zf.extractall(abs_dst)\n";

    var res = try process_runner.runCapture(
        gpa,
        io,
        &.{ py_cmd, "-c", script, zip_path, dest_dir },
        null,
        60_000,
        1024 * 1024,
    );
    defer res.deinit(gpa);
    if (res.exit_code != 0) return error.ZipUnpackFailed;
}
