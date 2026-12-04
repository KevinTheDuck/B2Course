//! Courses carry the plugins they need, so a course works on any B2Course install.
//!
//! - Export / authoring: every plugin a course needs (course.json `plugins` plus
//!   `environment.runner`) is copied from the app's plugins folder into `<course>/plugins/<id>/`.
//!   That folder travels with the course in a .b2c bundle or a git repo.
//! - Import: each carried plugin the course needs and this install doesn't have yet is copied into
//!   the app's plugins folder. Plugins that are already installed are left alone (never overwritten).
const std = @import("std");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");
const manifest = @import("manifest.zig");
const registry = @import("registry.zig");

/// Folder inside a course that holds its carried plugins.
pub const CARRIED_DIR = "plugins";

fn isSafeId(id: []const u8) bool {
    if (id.len == 0 or id.len > 128) return false;
    if (id[0] == '.') return false;
    for (id) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.')) return false;
    }
    return std.mem.indexOf(u8, id, "..") == null;
}

/// Plugin ids a course needs: course.json `plugins` plus `environment.runner`. Caller frees.
pub fn neededIdsAlloc(gpa: Allocator, io: std.Io, course_dir: []const u8) ![][]u8 {
    const path = try std.fs.path.join(gpa, &.{ course_dir, "course.json" });
    defer gpa.free(path);
    const raw = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(4 * 1024 * 1024));
    defer gpa.free(raw);
    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
    defer parsed.deinit();

    var out: std.ArrayList([]u8) = .empty;
    errdefer freeIds(gpa, out.items);
    errdefer out.deinit(gpa);

    const add = struct {
        fn f(g: Allocator, list: *std.ArrayList([]u8), id: []const u8) !void {
            if (!isSafeId(id)) return;
            for (list.items) |x| if (std.mem.eql(u8, x, id)) return;
            try list.append(g, try g.dupe(u8, id));
        }
    }.f;
    for (json_util.getObjArray(parsed.value, "plugins") orelse &.{}) |p| {
        if (p == .string) try add(gpa, &out, p.string);
    }
    if (parsed.value == .object) {
        if (parsed.value.object.get("environment")) |env| {
            if (json_util.getObjString(env, "runner")) |r| try add(gpa, &out, r);
        }
    }
    return out.toOwnedSlice(gpa);
}

pub fn freeIds(gpa: Allocator, ids: []const []u8) void {
    for (ids) |id| gpa.free(id);
}

/// Copies a plugin folder, skipping hidden entries and caches (`.git`, `__pycache__`, `node_modules`).
fn copyPluginTree(gpa: Allocator, io: std.Io, src: []const u8, dst: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, dst);
    var sdir = try cwd.openDir(io, src, .{ .iterate = true });
    defer sdir.close(io);
    var it = sdir.iterate();
    while (try it.next(io)) |e| {
        if (e.name.len == 0 or e.name[0] == '.') continue;
        if (std.mem.eql(u8, e.name, "__pycache__") or std.mem.eql(u8, e.name, "node_modules")) continue;
        const s = try std.fs.path.join(gpa, &.{ src, e.name });
        defer gpa.free(s);
        const d = try std.fs.path.join(gpa, &.{ dst, e.name });
        defer gpa.free(d);
        switch (e.kind) {
            .directory => try copyPluginTree(gpa, io, s, d),
            .file => {
                const data = try cwd.readFileAlloc(io, s, gpa, .limited(32 * 1024 * 1024));
                defer gpa.free(data);
                try cwd.writeFile(io, .{ .sub_path = d, .data = data });
            },
            else => {},
        }
    }
}

/// Refreshes `<course>/plugins/` with a copy of every needed plugin installed in `plugins_dir`.
/// Plugins the course needs but this install doesn't have keep whatever copy the course already
/// carries. Carried plugins the course no longer needs are removed. Returns how many were copied.
pub fn vendorIntoCourse(gpa: Allocator, io: std.Io, plugins_dir: []const u8, course_dir: []const u8) !usize {
    const ids = try neededIdsAlloc(gpa, io, course_dir);
    defer {
        freeIds(gpa, ids);
        gpa.free(ids);
    }
    var reg = try registry.PluginRegistry.load(gpa, io, plugins_dir);
    defer reg.deinit(gpa);

    const carried_root = try std.fs.path.join(gpa, &.{ course_dir, CARRIED_DIR });
    defer gpa.free(carried_root);
    const cwd = std.Io.Dir.cwd();

    // Drop carried plugins the course no longer uses.
    if (cwd.openDir(io, carried_root, .{ .iterate = true })) |dir_const| {
        var dir = dir_const;
        defer dir.close(io);
        var stale: std.ArrayList([]u8) = .empty;
        defer {
            freeIds(gpa, stale.items);
            stale.deinit(gpa);
        }
        var it = dir.iterate();
        while (try it.next(io)) |e| {
            if (e.kind != .directory) continue;
            var needed = false;
            for (ids) |id| if (std.mem.eql(u8, id, e.name)) {
                needed = true;
                break;
            };
            if (!needed) try stale.append(gpa, try gpa.dupe(u8, e.name));
        }
        for (stale.items) |name| {
            const p = try std.fs.path.join(gpa, &.{ carried_root, name });
            defer gpa.free(p);
            cwd.deleteTree(io, p) catch {};
        }
    } else |_| {}

    var copied: usize = 0;
    for (ids) |id| {
        const plug = reg.findById(id) orelse continue;
        const dst = try std.fs.path.join(gpa, &.{ carried_root, id });
        defer gpa.free(dst);
        cwd.deleteTree(io, dst) catch {};
        try copyPluginTree(gpa, io, plug.dir_path, dst);
        copied += 1;
    }
    return copied;
}

pub const InstallReport = struct {
    /// Carried plugins copied into this install.
    installed: [][]u8 = &.{},
    /// Needed plugins that are neither installed nor carried by the course.
    missing: [][]u8 = &.{},

    pub fn deinit(self: *InstallReport, gpa: Allocator) void {
        freeIds(gpa, self.installed);
        gpa.free(self.installed);
        freeIds(gpa, self.missing);
        gpa.free(self.missing);
    }

    pub fn writeJsonFields(self: InstallReport, w: *std.Io.Writer) !void {
        try w.writeAll("\"installed_plugins\":[");
        for (self.installed, 0..) |id, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, id);
        }
        try w.writeAll("],\"missing_plugins\":[");
        for (self.missing, 0..) |id, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, id);
        }
        try w.writeByte(']');
    }
};

/// Installs the plugins a course carries that this install is missing. A carried plugin is only
/// installed when the course needs it and its plugin.json `id` matches its folder name.
pub fn installFromCourse(gpa: Allocator, io: std.Io, plugins_dir: []const u8, course_dir: []const u8) !InstallReport {
    const ids = try neededIdsAlloc(gpa, io, course_dir);
    defer {
        freeIds(gpa, ids);
        gpa.free(ids);
    }
    var reg = try registry.PluginRegistry.load(gpa, io, plugins_dir);
    defer reg.deinit(gpa);

    var installed: std.ArrayList([]u8) = .empty;
    errdefer {
        freeIds(gpa, installed.items);
        installed.deinit(gpa);
    }
    var missing: std.ArrayList([]u8) = .empty;
    errdefer {
        freeIds(gpa, missing.items);
        missing.deinit(gpa);
    }

    const cwd = std.Io.Dir.cwd();
    for (ids) |id| {
        if (reg.findById(id) != null) continue;

        const src = try std.fs.path.join(gpa, &.{ course_dir, CARRIED_DIR, id });
        defer gpa.free(src);
        const ok = blk: {
            var m = manifest.PluginManifest.loadFromFile(gpa, io, src) catch break :blk false;
            defer m.deinit(gpa);
            break :blk std.mem.eql(u8, m.id, id);
        };
        if (!ok) {
            try missing.append(gpa, try gpa.dupe(u8, id));
            continue;
        }

        // Target folder is free: the registry has no plugin with this id. A leftover folder without
        // a valid plugin.json would be shadowed, so install next to it under a suffixed name.
        var dst = try std.fs.path.join(gpa, &.{ plugins_dir, id });
        defer gpa.free(dst);
        var n: usize = 2;
        while (true) : (n += 1) {
            var d = cwd.openDir(io, dst, .{}) catch break;
            d.close(io);
            gpa.free(dst);
            const name = try std.fmt.allocPrint(gpa, "{s}-{d}", .{ id, n });
            defer gpa.free(name);
            dst = try std.fs.path.join(gpa, &.{ plugins_dir, name });
        }
        copyPluginTree(gpa, io, src, dst) catch {
            cwd.deleteTree(io, dst) catch {};
            try missing.append(gpa, try gpa.dupe(u8, id));
            continue;
        };
        try installed.append(gpa, try gpa.dupe(u8, id));
    }

    return .{ .installed = try installed.toOwnedSlice(gpa), .missing = try missing.toOwnedSlice(gpa) };
}

test "carried plugins: vendor on export, install on import" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(root);

    const author_plugins = try std.fs.path.join(gpa, &.{ root, "author-plugins" });
    defer gpa.free(author_plugins);
    const learner_plugins = try std.fs.path.join(gpa, &.{ root, "learner-plugins" });
    defer gpa.free(learner_plugins);
    const course = try std.fs.path.join(gpa, &.{ root, "course" });
    defer gpa.free(course);

    const cwd = std.Io.Dir.cwd();
    const w = struct {
        fn f(g: Allocator, i: std.Io, parts: []const []const u8, data: []const u8) !void {
            const p = try std.fs.path.join(g, parts);
            defer g.free(p);
            try std.Io.Dir.cwd().createDirPath(i, std.fs.path.dirname(p).?);
            try std.Io.Dir.cwd().writeFile(i, .{ .sub_path = p, .data = data });
        }
    }.f;
    try w(gpa, io, &.{ author_plugins, "py-runner", "plugin.json" }, "{\"id\":\"py-runner\",\"name\":\"Py\",\"capabilities\":[\"runner\"]}");
    try w(gpa, io, &.{ author_plugins, "py-runner", "backend", "run.py" }, "print(1)\n");
    try w(gpa, io, &.{ author_plugins, "py-runner", "__pycache__", "x.pyc" }, "junk");
    try w(gpa, io, &.{ author_plugins, "unused", "plugin.json" }, "{\"id\":\"unused\",\"name\":\"U\",\"capabilities\":[]}");
    try w(gpa, io, &.{ course, "course.json" }, "{\"id\":\"c\",\"plugins\":[\"py-runner\",\"not-anywhere\"],\"environment\":{\"runner\":\"py-runner\"}}");
    try w(gpa, io, &.{ course, "plugins", "old-plugin", "plugin.json" }, "{\"id\":\"old-plugin\"}");
    try cwd.createDirPath(io, learner_plugins);

    try std.testing.expectEqual(@as(usize, 1), try vendorIntoCourse(gpa, io, author_plugins, course));
    const carried = try std.fs.path.join(gpa, &.{ course, "plugins", "py-runner", "backend", "run.py" });
    defer gpa.free(carried);
    try cwd.access(io, carried, .{});
    const cache = try std.fs.path.join(gpa, &.{ course, "plugins", "py-runner", "__pycache__" });
    defer gpa.free(cache);
    try std.testing.expectError(error.FileNotFound, cwd.access(io, cache, .{}));
    const stale = try std.fs.path.join(gpa, &.{ course, "plugins", "old-plugin" });
    defer gpa.free(stale);
    try std.testing.expectError(error.FileNotFound, cwd.access(io, stale, .{}));

    var rep = try installFromCourse(gpa, io, learner_plugins, course);
    defer rep.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), rep.installed.len);
    try std.testing.expectEqualStrings("py-runner", rep.installed[0]);
    try std.testing.expectEqual(@as(usize, 1), rep.missing.len);
    try std.testing.expectEqualStrings("not-anywhere", rep.missing[0]);

    // Second import: already installed, nothing new.
    var rep2 = try installFromCourse(gpa, io, learner_plugins, course);
    defer rep2.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 0), rep2.installed.len);
}
