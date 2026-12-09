//! Process environment captured once at startup, for building child-process environments.
const std = @import("std");
const Allocator = std.mem.Allocator;

var parent: ?*const std.process.Environ.Map = null;

pub fn set(env: *const std.process.Environ.Map) void {
    @atomicStore(?*const std.process.Environ.Map, &parent, env, .release);
}

pub fn get() ?*const std.process.Environ.Map {
    return @atomicLoad(?*const std.process.Environ.Map, &parent, .acquire);
}

/// Copy of the parent environment (empty map if unknown). Caller owns it (`deinit`).
pub fn cloneAlloc(gpa: Allocator) !std.process.Environ.Map {
    var m = std.process.Environ.Map.init(gpa);
    errdefer m.deinit();
    if (get()) |p| for (p.keys(), p.values()) |k, v| try m.put(k, v);
    return m;
}

/// Clones `raw` and strips AppImage runtime variables rooted in `$APPDIR` so host and managed
/// tools (`git`, `python3`, `pdftotext`, CLIs) never load bundled AppImage shared libraries or Python stdlib.
pub fn initSanitized(gpa: Allocator, raw: *const std.process.Environ.Map) !std.process.Environ.Map {
    var m = std.process.Environ.Map.init(gpa);
    errdefer m.deinit();
    for (raw.keys(), raw.values()) |k, v| try m.put(k, v);
    try sanitizeAppImageMap(gpa, &m);
    return m;
}

const colon_list_vars = [_][]const u8{
    "LD_LIBRARY_PATH",
    "PATH",
    "XDG_DATA_DIRS",
    "PYTHONPATH",
    "GI_TYPELIB_PATH",
    "QT_PLUGIN_PATH",
    "GTK_PATH",
};

const single_path_vars = [_][]const u8{
    "PYTHONHOME",
    "GTK_DATA_PREFIX",
    "GTK_EXE_PREFIX",
    "GTK_IM_MODULE_FILE",
    "GDK_PIXBUF_MODULE_FILE",
    "GIO_MODULE_DIR",
    "GSETTINGS_SCHEMA_DIR",
    "PERLLIB",
    "GCONV_PATH",
    "TCL_LIBRARY",
    "TK_LIBRARY",
};

const appimage_only_vars = [_][]const u8{
    "APPDIR",
    "APPIMAGE",
    "ARGV0",
    "OWD",
    "APPIMAGE_EXTRACT_AND_RUN",
};

fn isInAppDir(entry: []const u8, appdir: []const u8) bool {
    if (entry.len < appdir.len) return false;
    if (!std.mem.startsWith(u8, entry, appdir)) return false;
    return entry.len == appdir.len or entry[appdir.len] == '/';
}

/// Strips AppImage-injected library/Python/GTK overrides from `env` in place when `APPDIR` is set.
pub fn sanitizeAppImageMap(gpa: Allocator, env: *std.process.Environ.Map) !void {
    const raw_appdir = env.get("APPDIR") orelse return;
    const appdir = std.mem.trimEnd(u8, raw_appdir, "/");
    if (appdir.len == 0) return;

    // Duplicate `appdir` because removing "APPDIR" invalidates slices pointing into `env`.
    const appdir_copy = try gpa.dupe(u8, appdir);
    defer gpa.free(appdir_copy);

    if (env.get("APPIMAGE")) |appimage| {
        if (appimage.len > 0) {
            const copy = try gpa.dupe(u8, appimage);
            defer gpa.free(copy);
            try env.put("B2COURSE_APPIMAGE", copy);
        }
    }

    for (colon_list_vars) |key| {
        const val = env.get(key) orelse continue;
        var kept: std.ArrayList(u8) = .empty;
        defer kept.deinit(gpa);
        var it = std.mem.splitScalar(u8, val, ':');
        var had_appdir = false;
        while (it.next()) |seg| {
            if (isInAppDir(seg, appdir_copy)) {
                had_appdir = true;
                continue;
            }
            if (seg.len == 0) continue;
            if (kept.items.len > 0) try kept.append(gpa, ':');
            try kept.appendSlice(gpa, seg);
        }
        if (had_appdir or val.len == 0) {
            if (kept.items.len == 0) {
                _ = env.swapRemove(key);
            } else {
                try env.put(key, kept.items);
            }
        }
    }

    if (env.get("LD_PRELOAD")) |val| {
        var kept: std.ArrayList(u8) = .empty;
        defer kept.deinit(gpa);
        var it = std.mem.tokenizeAny(u8, val, " \t:");
        var had_appdir = false;
        while (it.next()) |seg| {
            if (isInAppDir(seg, appdir_copy)) {
                had_appdir = true;
                continue;
            }
            if (kept.items.len > 0) try kept.append(gpa, ' ');
            try kept.appendSlice(gpa, seg);
        }
        if (had_appdir) {
            if (kept.items.len == 0) {
                _ = env.swapRemove("LD_PRELOAD");
            } else {
                try env.put("LD_PRELOAD", kept.items);
            }
        }
    }

    for (single_path_vars) |key| {
        const val = env.get(key) orelse continue;
        if (isInAppDir(val, appdir_copy)) {
            _ = env.swapRemove(key);
        }
    }

    for (appimage_only_vars) |key| {
        _ = env.swapRemove(key);
    }
}

test "sanitizeAppImageMap strips APPDIR paths while preserving host entries" {
    const gpa = std.testing.allocator;
    var env = std.process.Environ.Map.init(gpa);
    defer env.deinit();
    try env.put("APPDIR", "/tmp/.mount_b2courXYZ/");
    try env.put("APPIMAGE", "/home/user/.local/bin/b2course");
    try env.put("LD_LIBRARY_PATH", "/tmp/.mount_b2courXYZ/usr/lib/:/opt/cuda/lib64:");
    try env.put("PATH", "/tmp/.mount_b2courXYZ/usr/bin/:/usr/local/bin:/usr/bin");
    try env.put("PYTHONHOME", "/tmp/.mount_b2courXYZ/usr/");
    try env.put("PYTHONPATH", "/tmp/.mount_b2courXYZ/usr/share/pyshared/:");
    try env.put("GTK_EXE_PREFIX", "/tmp/.mount_b2courXYZ/usr");
    try env.put("HOME", "/home/user");

    try sanitizeAppImageMap(gpa, &env);

    try std.testing.expect(env.get("APPDIR") == null);
    try std.testing.expect(env.get("APPIMAGE") == null);
    try std.testing.expectEqualStrings("/home/user/.local/bin/b2course", env.get("B2COURSE_APPIMAGE").?);
    try std.testing.expectEqualStrings("/opt/cuda/lib64", env.get("LD_LIBRARY_PATH").?);
    try std.testing.expectEqualStrings("/usr/local/bin:/usr/bin", env.get("PATH").?);
    try std.testing.expect(env.get("PYTHONHOME") == null);
    try std.testing.expect(env.get("PYTHONPATH") == null);
    try std.testing.expect(env.get("GTK_EXE_PREFIX") == null);
    try std.testing.expectEqualStrings("/home/user", env.get("HOME").?);
}

test "sanitizeAppImageMap removes LD_LIBRARY_PATH when only APPDIR entries existed" {
    const gpa = std.testing.allocator;
    var env = std.process.Environ.Map.init(gpa);
    defer env.deinit();
    try env.put("APPDIR", "/tmp/.mount_abc");
    try env.put("LD_LIBRARY_PATH", "/tmp/.mount_abc/usr/lib:");
    try env.put("LD_PRELOAD", "/tmp/.mount_abc/usr/lib/preload.so /usr/lib/other.so");
    try sanitizeAppImageMap(gpa, &env);

    try std.testing.expect(env.get("LD_LIBRARY_PATH") == null);
    try std.testing.expectEqualStrings("/usr/lib/other.so", env.get("LD_PRELOAD").?);
}

test "sanitizeAppImageMap is a no-op without APPDIR" {
    const gpa = std.testing.allocator;
    var env = std.process.Environ.Map.init(gpa);
    defer env.deinit();
    try env.put("PATH", "/usr/bin:/bin");
    try env.put("PYTHONHOME", "/custom/py");
    try sanitizeAppImageMap(gpa, &env);

    try std.testing.expectEqualStrings("/usr/bin:/bin", env.get("PATH").?);
    try std.testing.expectEqualStrings("/custom/py", env.get("PYTHONHOME").?);
}
