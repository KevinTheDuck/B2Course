const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

pub const AppConfig = struct {
    courses_dir: []const u8,
    plugins_dir: []const u8,
    sources_dir: []const u8,
    data_dir: []const u8,
    frontend_dist_dir: []const u8,
    host: []const u8 = "127.0.0.1",
    port: u16 = 7420,
    port_explicit: bool = false,
    /// Wait for the port instead of failing at once (set by an update's restart).
    port_wait: bool = false,
    open_browser: bool = false,
    home_dir: []const u8 = "",
    owns_paths: bool = false,

    pub fn initDefaults(gpa: Allocator, io: std.Io, environ_map: *const std.process.Environ.Map) !AppConfig {
        const cwd = try std.process.currentPathAlloc(io, gpa);
        defer gpa.free(cwd);

        const app_root = try resolveAppRoot(gpa, io, cwd);
        defer gpa.free(app_root);

        const courses_dir = try std.fs.path.join(gpa, &.{ app_root, "courses" });
        const plugins_dir = try std.fs.path.join(gpa, &.{ app_root, "plugins" });
        const sources_dir = try std.fs.path.join(gpa, &.{ app_root, "sources" });
        const frontend_dist_dir = try std.fs.path.join(gpa, &.{ app_root, "frontend", "dist" });
        const data_dir = try resolveDefaultDataDir(gpa, environ_map, cwd);
        const home_raw = if (builtin.os.tag == .windows)
            (environ_map.get("USERPROFILE") orelse environ_map.get("HOME") orelse "")
        else
            (environ_map.get("HOME") orelse "");
        const home_dir = try gpa.dupe(u8, home_raw);

        return .{
            .courses_dir = courses_dir,
            .plugins_dir = plugins_dir,
            .sources_dir = sources_dir,
            .data_dir = data_dir,
            .frontend_dist_dir = frontend_dist_dir,
            .home_dir = home_dir,
            .owns_paths = true,
        };
    }

    pub fn deinit(self: *AppConfig, gpa: Allocator) void {
        if (!self.owns_paths) return;
        gpa.free(self.courses_dir);
        gpa.free(self.plugins_dir);
        gpa.free(self.sources_dir);
        gpa.free(self.data_dir);
        gpa.free(self.frontend_dist_dir);
        gpa.free(self.home_dir);
    }

    pub fn ensureDirectories(self: *AppConfig, gpa: Allocator, io: std.Io) !void {
        const cwd = std.Io.Dir.cwd();
        try cwd.createDirPath(io, self.courses_dir);
        try cwd.createDirPath(io, self.plugins_dir);
        try cwd.createDirPath(io, self.sources_dir);
        cwd.createDirPath(io, self.data_dir) catch |err| switch (err) {
            error.ReadOnlyFileSystem, error.AccessDenied => {
                const cwd_path = try std.process.currentPathAlloc(io, gpa);
                defer gpa.free(cwd_path);
                const fallback = try std.fs.path.join(gpa, &.{ cwd_path, ".b2course-data" });
                try cwd.createDirPath(io, fallback);
                if (self.owns_paths) gpa.free(self.data_dir);
                self.data_dir = fallback;
            },
            else => return err,
        };
    }

    pub fn sqlitePath(self: AppConfig, gpa: Allocator) ![:0]u8 {
        return std.fs.path.joinZ(gpa, &.{ self.data_dir, "b2course.db" });
    }
};

fn resolveDefaultDataDir(gpa: Allocator, environ_map: *const std.process.Environ.Map, cwd: []const u8) ![]const u8 {
    if (builtin.os.tag == .windows) {
        if (environ_map.get("APPDATA")) |appdata| {
            return std.fs.path.join(gpa, &.{ appdata, "b2course" });
        }
    } else {
        if (environ_map.get("XDG_DATA_HOME")) |xdg| {
            if (xdg.len > 0) return std.fs.path.join(gpa, &.{ xdg, "b2course" });
        }
        if (environ_map.get("HOME")) |home| {
            if (home.len > 0) return std.fs.path.join(gpa, &.{ home, ".local", "share", "b2course" });
        }
    }
    return std.fs.path.join(gpa, &.{ cwd, ".b2course-data" });
}

fn dirHasBundleAssets(gpa: Allocator, io: std.Io, base: []const u8) bool {
    const cwd = std.Io.Dir.cwd();
    const markers = [_][]const []const u8{
        &.{ base, "frontend", "dist", "index.html" },
        &.{ base, "courses" },
    };
    for (markers) |parts| {
        const probe = std.fs.path.join(gpa, parts) catch continue;
        defer gpa.free(probe);
        if (cwd.access(io, probe, .{})) |_| {
            return true;
        } else |_| {}
    }
    return false;
}

fn resolveAppRoot(gpa: Allocator, io: std.Io, cwd: []const u8) ![]u8 {
    const exe_dir_opt: ?[]u8 = std.process.executableDirPathAlloc(io, gpa) catch null;
    defer if (exe_dir_opt) |d| gpa.free(d);

    // 1. Release layout: the folder the binary lives in (exe_dir/courses, exe_dir/frontend/dist).
    //    Checked first so a release always uses its own folder, wherever it is launched from.
    if (exe_dir_opt) |exe_dir| {
        if (dirHasBundleAssets(gpa, io, exe_dir)) return gpa.dupe(u8, exe_dir);
    }
    // 2. Explicit workspace root in the current working directory (dev builds, test roots).
    if (dirHasBundleAssets(gpa, io, cwd)) return gpa.dupe(u8, cwd);
    // 3. Repo development build layout (backend/zig-out/bin/b2course -> repo root).
    if (exe_dir_opt) |exe_dir| {
        if (std.fs.path.resolve(gpa, &.{ exe_dir, "..", "..", ".." })) |dev_root| {
            if (dirHasBundleAssets(gpa, io, dev_root)) return dev_root;
            gpa.free(dev_root);
        } else |_| {}
    }
    return gpa.dupe(u8, cwd);
}
