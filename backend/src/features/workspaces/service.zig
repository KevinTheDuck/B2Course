const std = @import("std");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");
const course_svc = @import("../courses/service.zig");
const plugin_registry = @import("../plugins/registry.zig");

pub const WorkspaceParts = struct {
    course_id: []const u8,
    chapter_id: []const u8,
    exercise_id: []const u8,
};

pub const FileNode = struct {
    path: []const u8,
    name: []const u8,
    is_dir: bool,
    size: u64,

    pub fn deinit(self: *FileNode, gpa: Allocator) void {
        gpa.free(self.path);
        gpa.free(self.name);
    }

    pub fn writeJson(self: FileNode, w: *std.Io.Writer) !void {
        try w.writeAll("{\"path\":");
        try json_util.writeJsonString(w, self.path);
        try w.writeAll(",\"name\":");
        try json_util.writeJsonString(w, self.name);
        try w.print(",\"is_dir\":{s},\"size\":{d}}}", .{
            if (self.is_dir) "true" else "false",
            self.size,
        });
    }
};

pub fn encodeWorkspaceId(gpa: Allocator, course_id: []const u8, chapter_id: []const u8, exercise_id: []const u8) ![]u8 {
    if (!course_svc.isSafeId(course_id) or !course_svc.isSafeId(chapter_id) or !course_svc.isSafeId(exercise_id)) {
        return error.InvalidId;
    }
    return std.fmt.allocPrint(gpa, "{s}--{s}--{s}", .{ course_id, chapter_id, exercise_id });
}

pub fn decodeWorkspaceId(workspace_id: []const u8) !WorkspaceParts {
    const first = std.mem.indexOf(u8, workspace_id, "--") orelse return error.InvalidWorkspaceId;
    const rest = workspace_id[first + 2 ..];
    const second = std.mem.indexOf(u8, rest, "--") orelse return error.InvalidWorkspaceId;
    const course_id = workspace_id[0..first];
    const chapter_id = rest[0..second];
    const exercise_id = rest[second + 2 ..];
    if (!course_svc.isSafeId(course_id) or !course_svc.isSafeId(chapter_id) or !course_svc.isSafeId(exercise_id)) {
        return error.InvalidWorkspaceId;
    }
    return .{
        .course_id = course_id,
        .chapter_id = chapter_id,
        .exercise_id = exercise_id,
    };
}

pub fn sanitizeRelPath(rel_path: []const u8) !void {
    if (rel_path.len == 0 or rel_path.len > 512) return error.InvalidPath;
    if (rel_path[0] == '/' or rel_path[0] == '\\') return error.InvalidPath;
    if (std.mem.indexOfScalar(u8, rel_path, 0) != null) return error.InvalidPath;
    if (std.mem.indexOfScalar(u8, rel_path, ':') != null) return error.InvalidPath;

    var it = std.mem.splitAny(u8, rel_path, "/\\");
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) {
            return error.InvalidPath;
        }
    }
}

pub fn getWorkspaceDir(
    gpa: Allocator,
    data_dir: []const u8,
    parts: WorkspaceParts,
) ![]u8 {
    return std.fs.path.join(gpa, &.{ data_dir, "workspaces", parts.course_id, parts.chapter_id, parts.exercise_id });
}

pub fn getExerciseDir(
    gpa: Allocator,
    courses_dir: []const u8,
    parts: WorkspaceParts,
) ![]u8 {
    return std.fs.path.join(gpa, &.{ courses_dir, parts.course_id, "chapters", parts.chapter_id, "exercises", parts.exercise_id });
}

pub fn copyDirRecursive(gpa: Allocator, io: std.Io, src_dir: []const u8, dst_dir: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, dst_dir);

    var sdir = try cwd.openDir(io, src_dir, .{ .iterate = true });
    defer sdir.close(io);

    var walker = try sdir.walk(gpa);
    defer walker.deinit();

    while (try walker.next(io)) |entry| {
        const dst_sub = try std.fs.path.join(gpa, &.{ dst_dir, entry.path });
        defer gpa.free(dst_sub);

        if (entry.kind == .directory) {
            try cwd.createDirPath(io, dst_sub);
        } else if (entry.kind == .file) {
            if (std.fs.path.dirname(dst_sub)) |parent| {
                try cwd.createDirPath(io, parent);
            }
            const src_sub = try std.fs.path.join(gpa, &.{ src_dir, entry.path });
            defer gpa.free(src_sub);
            const data = try cwd.readFileAlloc(io, src_sub, gpa, .limited(16 * 1024 * 1024));
            defer gpa.free(data);
            try cwd.writeFile(io, .{ .sub_path = dst_sub, .data = data });
        }
    }
}

pub fn isSandboxId(exercise_id: []const u8) bool {
    return std.mem.eql(u8, exercise_id, "sandbox");
}

/// Populates a fresh playground from the course runner plugin's `templates/playground/` folder.
/// Core stays language-neutral: what a playground contains is entirely up to the runner plugin.
fn initSandbox(
    gpa: Allocator,
    io: std.Io,
    courses_dir: []const u8,
    plugins_dir: []const u8,
    course_id: []const u8,
    ws_dir: []const u8,
) !void {
    try std.Io.Dir.cwd().createDirPath(io, ws_dir);
    const runner_id = (try course_svc.resolveCourseRunnerAlloc(gpa, io, courses_dir, plugins_dir, course_id)) orelse {
        try writeSandboxNote(gpa, io, ws_dir, "This course has no runner plugin, so code can't be executed here.\n");
        return;
    };
    defer gpa.free(runner_id);

    var reg = try plugin_registry.PluginRegistry.load(gpa, io, plugins_dir);
    defer reg.deinit(gpa);
    const plug = reg.findById(runner_id) orelse {
        try writeSandboxNote(gpa, io, ws_dir, "The course runner plugin is not installed. Install it from the Plugins page.\n");
        return;
    };
    const tpl = try std.fs.path.join(gpa, &.{ plug.dir_path, "templates", "playground" });
    defer gpa.free(tpl);
    copyDirRecursive(gpa, io, tpl, ws_dir) catch {
        try writeSandboxNote(gpa, io, ws_dir, "Scratch space. Create a file and press Run.\n");
    };
}

fn writeSandboxNote(gpa: Allocator, io: std.Io, ws_dir: []const u8, text: []const u8) !void {
    const p = try std.fs.path.join(gpa, &.{ ws_dir, "README.md" });
    defer gpa.free(p);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = text });
}

pub fn ensureWorkspace(
    gpa: Allocator,
    io: std.Io,
    courses_dir: []const u8,
    plugins_dir: []const u8,
    data_dir: []const u8,
    parts: WorkspaceParts,
) ![]u8 {
    const ws_dir = try getWorkspaceDir(gpa, data_dir, parts);
    errdefer gpa.free(ws_dir);

    const exists = blk: {
        var wd = std.Io.Dir.cwd().openDir(io, ws_dir, .{}) catch break :blk false;
        wd.close(io);
        break :blk true;
    };

    if (isSandboxId(parts.exercise_id)) {
        if (!exists) try initSandbox(gpa, io, courses_dir, plugins_dir, parts.course_id, ws_dir);
        return ws_dir;
    }

    const ex_dir = try getExerciseDir(gpa, courses_dir, parts);
    defer gpa.free(ex_dir);
    const starter_dir = try std.fs.path.join(gpa, &.{ ex_dir, "starter" });
    defer gpa.free(starter_dir);

    var sd = std.Io.Dir.cwd().openDir(io, starter_dir, .{}) catch return error.ExerciseNotFound;
    sd.close(io);

    if (!exists) {
        try copyDirRecursive(gpa, io, starter_dir, ws_dir);
    }

    return ws_dir;
}

pub fn resetWorkspace(
    gpa: Allocator,
    io: std.Io,
    courses_dir: []const u8,
    plugins_dir: []const u8,
    data_dir: []const u8,
    parts: WorkspaceParts,
) ![]u8 {
    const ws_dir = try getWorkspaceDir(gpa, data_dir, parts);
    errdefer gpa.free(ws_dir);

    if (isSandboxId(parts.exercise_id)) {
        std.Io.Dir.cwd().deleteTree(io, ws_dir) catch {};
        try initSandbox(gpa, io, courses_dir, plugins_dir, parts.course_id, ws_dir);
        return ws_dir;
    }

    const ex_dir = try getExerciseDir(gpa, courses_dir, parts);
    defer gpa.free(ex_dir);
    const starter_dir = try std.fs.path.join(gpa, &.{ ex_dir, "starter" });
    defer gpa.free(starter_dir);

    std.Io.Dir.cwd().deleteTree(io, ws_dir) catch {};
    try copyDirRecursive(gpa, io, starter_dir, ws_dir);
    return ws_dir;
}

pub fn listFiles(gpa: Allocator, io: std.Io, ws_dir: []const u8) ![]FileNode {
    const cwd = std.Io.Dir.cwd();
    var dir = cwd.openDir(io, ws_dir, .{ .iterate = true }) catch return error.WorkspaceNotFound;
    defer dir.close(io);

    var walker = try dir.walk(gpa);
    defer walker.deinit();

    var nodes: std.ArrayList(FileNode) = .empty;
    errdefer {
        for (nodes.items) |*n| n.deinit(gpa);
        nodes.deinit(gpa);
    }

    while (try walker.next(io)) |entry| {
        if (entry.kind != .file and entry.kind != .directory) continue;
        // Skip internal build cache folders
        if (std.mem.startsWith(u8, entry.path, ".b2c_") or std.mem.indexOf(u8, entry.path, "/.b2c_") != null or std.mem.eql(u8, entry.path, "gcm.cache") or std.mem.startsWith(u8, entry.path, "gcm.cache/")) {
            continue;
        }
        const norm = try gpa.dupe(u8, entry.path);
        for (norm) |*c| {
            if (c.* == '\\') c.* = '/';
        }
        var size: u64 = 0;
        if (entry.kind == .file) {
            if (dir.statFile(io, entry.path, .{})) |st| {
                size = st.size;
            } else |_| {}
        }
        try nodes.append(gpa, .{
            .path = norm,
            .name = try gpa.dupe(u8, entry.basename),
            .is_dir = entry.kind == .directory,
            .size = size,
        });
    }

    std.mem.sort(FileNode, nodes.items, {}, struct {
        fn lessThan(_: void, a: FileNode, b: FileNode) bool {
            if (a.is_dir != b.is_dir) return a.is_dir;
            return std.mem.order(u8, a.path, b.path) == .lt;
        }
    }.lessThan);

    return nodes.toOwnedSlice(gpa);
}

test "sanitizeRelPath blocks traversal and absolute paths" {
    try sanitizeRelPath("src/main.txt");
    try std.testing.expectError(error.InvalidPath, sanitizeRelPath("../secret.txt"));
    try std.testing.expectError(error.InvalidPath, sanitizeRelPath("/etc/passwd"));
    try std.testing.expectError(error.InvalidPath, sanitizeRelPath("a/../b"));
    try std.testing.expectError(error.InvalidPath, sanitizeRelPath(""));
}
