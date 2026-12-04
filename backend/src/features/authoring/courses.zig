//! Course kinds (from plugins with a `kit` section, plus the built-in reading kind) and course
//! creation / style switching.
const std = @import("std");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");
const course_svc = @import("../courses/service.zig");
const book_ingest = @import("../pipeline/book_ingest.zig");
const plugin_registry = @import("../plugins/registry.zig");

/// Built-in course kind that needs no plugin.
const READING_KIT =
    \\{"name":"Reading course","description":"Text, diagrams and quick checks only — no code runner.","language":"","course_description":"Interactive reading course with quick checks.","plugins":["interview-drill"],"runner_profiles":[],"environment":{},"requirements":{"difficulty_tiers":[],"checkpoint_per_step":true,"lint_pdf_artifacts":true}}
;

/// Course kinds = every plugin with a `kit` section (capability "course-kit") + the built-in
/// reading kind. A new kind of course is added by installing (or having the agent build) a plugin.
pub fn listKitsJsonAlloc(gpa: Allocator, io: std.Io, plugins_dir: []const u8, data_dir: []const u8) ![]u8 {
    var reg = try plugin_registry.PluginRegistry.load(gpa, io, plugins_dir);
    defer reg.deinit(gpa);
    reg.dropDisabled(gpa, io, data_dir);
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"kits\":[");
    var first = true;
    for (reg.plugins) |p| {
        const kj = p.kit_json orelse continue;
        try writeKit(gpa, w, p.id, kj, &first);
    }
    try writeKit(gpa, w, "reading", READING_KIT, &first);
    try w.writeAll("]}");
    return aw.toOwnedSlice();
}

fn writeKit(gpa: Allocator, w: *std.Io.Writer, id: []const u8, kit_json: []const u8, first: *bool) !void {
    var parsed = std.json.parseFromSlice(std.json.Value, gpa, kit_json, .{}) catch return;
    defer parsed.deinit();
    if (parsed.value != .object) return;
    if (!first.*) try w.writeByte(',');
    first.* = false;
    try w.writeAll("{\"id\":");
    try json_util.writeJsonString(w, id);
    var it = parsed.value.object.iterator();
    while (it.next()) |e| {
        if (std.mem.eql(u8, e.key_ptr.*, "id")) continue;
        try w.writeByte(',');
        try json_util.writeJsonString(w, e.key_ptr.*);
        try w.writeByte(':');
        var jw: std.json.Stringify = .{ .writer = w };
        try jw.write(e.value_ptr.*);
    }
    try w.writeByte('}');
}

pub const CreateRequest = struct {
    course_id: []const u8,
    title: []const u8,
    kit_id: []const u8,
    book_id: []const u8 = "",
    /// Optional plugin with capability "authoring-style-override"; empty = verbatim default.
    style_plugin: []const u8 = "",
};

fn cleanTitle(gpa: Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var prev_space = false;
    for (std.mem.trim(u8, raw, " \t\r\n")) |c| {
        const is_space = c == ' ' or c == '\n' or c == '\r' or c == '\t';
        if (is_space) {
            if (!prev_space) try out.append(gpa, ' ');
            prev_space = true;
        } else {
            try out.append(gpa, c);
            prev_space = false;
        }
    }
    return out.toOwnedSlice(gpa);
}

/// "Chapter 2. Predeclared Types" -> "Predeclared Types" (the UI already shows the number).
fn stripChapterPrefix(t: []const u8) []const u8 {
    if (t.len > 8 and std.ascii.eqlIgnoreCase(t[0..8], "chapter ")) {
        var i: usize = 8;
        while (i < t.len and std.ascii.isDigit(t[i])) i += 1;
        if (i > 8) return std.mem.trimStart(u8, t[i..], " .:-");
    }
    return t;
}

fn chapterNumber(title: []const u8, fallback: usize) usize {
    const t = std.mem.trim(u8, title, " ");
    if (t.len > 8 and std.ascii.eqlIgnoreCase(t[0..8], "chapter ")) {
        var end: usize = 8;
        while (end < t.len and std.ascii.isDigit(t[end])) end += 1;
        if (end > 8) return std.fmt.parseInt(usize, t[8..end], 10) catch fallback;
    }
    return fallback;
}

/// Creates `courses/<id>/` from a kit (+ optional ingested book). Every book chapter is listed up
/// front with 0 steps, so the course board shows what is left to convert.
pub fn createCourse(
    gpa: Allocator,
    io: std.Io,
    courses_dir: []const u8,
    plugins_dir: []const u8,
    sources_dir: []const u8,
    data_dir: []const u8,
    req: CreateRequest,
) !void {
    if (!course_svc.isSafeId(req.course_id)) return error.InvalidId;
    // Empty kit = "let the agent decide" (set later with the set_course_kind MCP tool).
    if (req.kit_id.len > 0 and !course_svc.isSafeId(req.kit_id)) return error.InvalidKit;
    const course_dir = try std.fs.path.join(gpa, &.{ courses_dir, req.course_id });
    defer gpa.free(course_dir);
    if (std.Io.Dir.cwd().openDir(io, course_dir, .{})) |d| {
        var dd = d;
        dd.close(io);
        return error.CourseExists;
    } else |_| {}

    var reg = try plugin_registry.PluginRegistry.load(gpa, io, plugins_dir);
    defer reg.deinit(gpa);
    reg.dropDisabled(gpa, io, data_dir);
    if (req.style_plugin.len > 0 and reg.findStyleOverride(&.{req.style_plugin}) == null) return error.NotAStylePlugin;
    // No explicit style: an enabled writing-style plugin applies; otherwise the verbatim default.
    var style_plugin = req.style_plugin;
    if (style_plugin.len == 0) {
        for (reg.plugins) |p| if (reg.findStyleOverride(&.{p.id}) != null) {
            style_plugin = p.id;
            break;
        };
    }

    // The kind comes from a plugin's `kit` section, the built-in reading kind, or none yet.
    const kit_plugin = if (req.kit_id.len > 0) reg.findById(req.kit_id) else null;
    const kit_raw: []const u8 = if (req.kit_id.len == 0)
        "{\"plugins\":[],\"runner_profiles\":[],\"environment\":{},\"requirements\":{}}"
    else if (std.mem.eql(u8, req.kit_id, "reading"))
        READING_KIT
    else if (kit_plugin) |kp| kp.kit_json orelse return error.KitNotFound else return error.KitNotFound;
    var kit = try std.json.parseFromSlice(std.json.Value, gpa, kit_raw, .{});
    defer kit.deinit();
    const kv = kit.value;

    var book_opt: ?book_ingest.BookIndex = null;
    defer if (book_opt) |*b| b.deinit(gpa);
    if (req.book_id.len > 0) book_opt = try book_ingest.loadBookIndex(gpa, io, sources_dir, req.book_id);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\n  \"id\": ");
    try json_util.writeJsonString(w, req.course_id);
    try w.writeAll(",\n  \"title\": ");
    try json_util.writeJsonString(w, req.title);
    try w.writeAll(",\n  \"subtitle\": \"\",\n  \"description\": ");
    try json_util.writeJsonString(w, json_util.getObjString(kv, "course_description") orelse "");
    try w.writeAll(",\n  \"author\": \"\",\n  \"language\": ");
    try json_util.writeJsonString(w, json_util.getObjString(kv, "language") orelse "");
    try w.writeAll(",\n  \"version\": \"0.1.0\",\n  \"kit\": ");
    try json_util.writeJsonString(w, req.kit_id);
    try w.writeAll(",\n  \"plugins\": [");
    var n_plugins: usize = 0;
    for (json_util.getObjArray(kv, "plugins") orelse &.{}) |p| {
        if (p != .string) continue;
        if (n_plugins > 0) try w.writeAll(", ");
        try json_util.writeJsonString(w, p.string);
        n_plugins += 1;
    }
    if (style_plugin.len > 0) {
        if (n_plugins > 0) try w.writeAll(", ");
        try json_util.writeJsonString(w, style_plugin);
    }
    try w.writeAll("],\n  \"runner_profiles\": ");
    var jw: std.json.Stringify = .{ .writer = w };
    if (kv.object.get("runner_profiles")) |rp| try jw.write(rp) else try w.writeAll("[]");
    try w.writeAll(",\n  \"environment\": ");
    jw = .{ .writer = w };
    if (kv.object.get("environment")) |env| try jw.write(env) else try w.writeAll("{}");
    try w.writeAll(",\n  \"authoring\": {\"source\": {\"book_id\": ");
    try json_util.writeJsonString(w, req.book_id);
    try w.writeAll("}, \"requirements\": ");
    jw = .{ .writer = w };
    if (kv.object.get("requirements")) |r| try jw.write(r) else try w.writeAll("{}");
    try w.writeAll("},\n  \"chapters\": [");

    if (book_opt) |book| {
        var seen = std.StringHashMap(void).init(gpa);
        defer seen.deinit();
        var count: usize = 0;
        for (book.slices) |sl| {
            if (seen.contains(sl.chapter_id)) continue;
            try seen.put(sl.chapter_id, {});
            var words: usize = 0;
            for (book.slices) |s2| if (std.mem.eql(u8, s2.chapter_id, sl.chapter_id)) {
                words += s2.word_count;
            };
            const title = try cleanTitle(gpa, sl.chapter_title);
            defer gpa.free(title);
            const num = chapterNumber(title, 0);
            try w.writeAll(if (count == 0) "\n    {\"id\": " else ",\n    {\"id\": ");
            try json_util.writeJsonString(w, sl.chapter_id);
            try w.print(", \"number\": {d}, \"title\": ", .{num});
            try json_util.writeJsonString(w, stripChapterPrefix(title));
            try w.print(", \"summary\": \"\", \"estimated_minutes\": {d}}}", .{@max(5, words / 180)});
            count += 1;
        }
        if (count > 0) try w.writeAll("\n  ");
    }
    try w.writeAll("]\n}\n");

    try std.Io.Dir.cwd().createDirPath(io, course_dir);
    const cj = try std.fs.path.join(gpa, &.{ course_dir, "course.json" });
    defer gpa.free(cj);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = cj, .data = aw.writer.buffered() });

    const lj = try std.fs.path.join(gpa, &.{ course_dir, "ledger.json" });
    defer gpa.free(lj);
    var lw: std.Io.Writer.Allocating = .init(gpa);
    defer lw.deinit();
    try lw.writer.writeAll("{\"course_id\":");
    try json_util.writeJsonString(&lw.writer, req.course_id);
    try lw.writer.writeAll(",\"concepts_introduced\":[],\"syntax_and_apis_allowed\":[],\"running_examples\":[],\"chapter_summaries\":[]}\n");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = lj, .data = lw.writer.buffered() });

    // Optional authoring guide shipped by the kind's plugin → course AUTHORING.md.
    if (kit_plugin) |kp| {
        const guide_src = try std.fs.path.join(gpa, &.{ kp.dir_path, "AUTHORING.md" });
        defer gpa.free(guide_src);
        if (std.Io.Dir.cwd().readFileAlloc(io, guide_src, gpa, .limited(1024 * 1024))) |g| {
            defer gpa.free(g);
            const gd = try std.fs.path.join(gpa, &.{ course_dir, "AUTHORING.md" });
            defer gpa.free(gd);
            try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = gd, .data = g });
        } else |_| {}
    }
    const chapters_dir = try std.fs.path.join(gpa, &.{ course_dir, "chapters" });
    defer gpa.free(chapters_dir);
    try std.Io.Dir.cwd().createDirPath(io, chapters_dir);
}

/// Switches a course's writing style: removes every style-override plugin from `plugins` and adds
/// `style_plugin` (empty = back to the verbatim default). Other course.json content is preserved.
pub fn setCourseStyle(gpa: Allocator, io: std.Io, courses_dir: []const u8, plugins_dir: []const u8, course_id: []const u8, style_plugin: []const u8) !void {
    if (!course_svc.isSafeId(course_id)) return error.InvalidId;
    var reg = try plugin_registry.PluginRegistry.load(gpa, io, plugins_dir);
    defer reg.deinit(gpa);
    if (style_plugin.len > 0 and reg.findStyleOverride(&.{style_plugin}) == null) return error.NotAStylePlugin;

    const cj = try std.fs.path.join(gpa, &.{ courses_dir, course_id, "course.json" });
    defer gpa.free(cj);
    const raw = try std.Io.Dir.cwd().readFileAlloc(io, cj, gpa, .limited(4 * 1024 * 1024));
    defer gpa.free(raw);
    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
    defer parsed.deinit();
    const arena = parsed.arena.allocator();
    if (parsed.value != .object) return error.InvalidCourseManifest;

    var next = std.json.Array.init(arena);
    for (json_util.getObjArray(parsed.value, "plugins") orelse &.{}) |p| {
        if (p != .string) continue;
        if (reg.findStyleOverride(&.{p.string}) != null) continue;
        try next.append(p);
    }
    if (style_plugin.len > 0) try next.append(.{ .string = try arena.dupe(u8, style_plugin) });
    try parsed.value.object.put(arena, "plugins", .{ .array = next });

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    var jw: std.json.Stringify = .{ .writer = &aw.writer, .options = .{ .whitespace = .indent_2 } };
    try jw.write(parsed.value);
    try aw.writer.writeByte('\n');
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = cj, .data = aw.writer.buffered() });
}

/// Adds a chapter entry to course.json if it is missing (used when an agent converts a chapter that
/// wasn't planned up front). Title comes from the book index when available.
pub fn ensureChapterRegistered(gpa: Allocator, io: std.Io, courses_dir: []const u8, course_id: []const u8, chapter_id: []const u8, title: []const u8) !void {
    const cj = try std.fs.path.join(gpa, &.{ courses_dir, course_id, "course.json" });
    defer gpa.free(cj);
    const raw = try std.Io.Dir.cwd().readFileAlloc(io, cj, gpa, .limited(4 * 1024 * 1024));
    defer gpa.free(raw);
    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
    defer parsed.deinit();
    const arena = parsed.arena.allocator();
    if (parsed.value != .object) return error.InvalidCourseManifest;
    const arr_ptr = parsed.value.object.getPtr("chapters") orelse blk: {
        try parsed.value.object.put(arena, "chapters", .{ .array = std.json.Array.init(arena) });
        break :blk parsed.value.object.getPtr("chapters").?;
    };
    if (arr_ptr.* != .array) return error.InvalidCourseManifest;
    for (arr_ptr.array.items) |c| {
        if (json_util.getObjString(c, "id")) |id| if (std.mem.eql(u8, id, chapter_id)) return;
    }
    var obj: std.json.ObjectMap = .empty;
    try obj.put(arena, "id", .{ .string = try arena.dupe(u8, chapter_id) });
    try obj.put(arena, "number", .{ .integer = @intCast(chapterNumber(title, arr_ptr.array.items.len + 1)) });
    try obj.put(arena, "title", .{ .string = try arena.dupe(u8, if (title.len > 0) title else chapter_id) });
    try obj.put(arena, "summary", .{ .string = "" });
    try arr_ptr.array.append(.{ .object = obj });

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    var jw: std.json.Stringify = .{ .writer = &aw.writer, .options = .{ .whitespace = .indent_2 } };
    try jw.write(parsed.value);
    try aw.writer.writeByte('\n');
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = cj, .data = aw.writer.buffered() });
}


/// Applies a course kind (a plugin's `kit`, or "reading") to an existing course: language, plugins
/// (keeping any writing-style plugin already chosen), runner profiles, environment, requirements,
/// and the plugin's AUTHORING.md when the course has none. Used by agents via set_course_kind.
pub fn applyKind(gpa: Allocator, io: std.Io, courses_dir: []const u8, plugins_dir: []const u8, course_id: []const u8, kind_id: []const u8) !void {
    if (!course_svc.isSafeId(course_id) or !course_svc.isSafeId(kind_id)) return error.InvalidId;
    var reg = try plugin_registry.PluginRegistry.load(gpa, io, plugins_dir);
    defer reg.deinit(gpa);
    const kit_plugin = reg.findById(kind_id);
    const kit_raw: []const u8 = if (std.mem.eql(u8, kind_id, "reading"))
        READING_KIT
    else if (kit_plugin) |kp| kp.kit_json orelse return error.PluginHasNoKind else return error.KitNotFound;
    var kit = try std.json.parseFromSlice(std.json.Value, gpa, kit_raw, .{});
    defer kit.deinit();
    const kv = kit.value;

    const course_dir = try std.fs.path.join(gpa, &.{ courses_dir, course_id });
    defer gpa.free(course_dir);
    const cj = try std.fs.path.join(gpa, &.{ course_dir, "course.json" });
    defer gpa.free(cj);
    const raw = try std.Io.Dir.cwd().readFileAlloc(io, cj, gpa, .limited(4 * 1024 * 1024));
    defer gpa.free(raw);
    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
    defer parsed.deinit();
    const arena = parsed.arena.allocator();
    if (parsed.value != .object) return error.InvalidCourseManifest;
    const obj = &parsed.value.object;

    var plugins = std.json.Array.init(arena);
    for (json_util.getObjArray(kv, "plugins") orelse &.{}) |p| if (p == .string) try plugins.append(.{ .string = try arena.dupe(u8, p.string) });
    for (json_util.getObjArray(parsed.value, "plugins") orelse &.{}) |p| {
        if (p != .string or reg.findStyleOverride(&.{p.string}) == null) continue;
        try plugins.append(p); // keep the chosen writing style
    }
    try obj.put(arena, "plugins", .{ .array = plugins });
    try obj.put(arena, "kit", .{ .string = try arena.dupe(u8, kind_id) });
    try obj.put(arena, "language", .{ .string = try arena.dupe(u8, json_util.getObjString(kv, "language") orelse "") });
    if (kv.object.get("runner_profiles")) |v| try obj.put(arena, "runner_profiles", try cloneValue(arena, v));
    if (kv.object.get("environment")) |v| try obj.put(arena, "environment", try cloneValue(arena, v));
    if (kv.object.get("requirements")) |req_v| {
        const au_ptr = obj.getPtr("authoring") orelse blk: {
            try obj.put(arena, "authoring", .{ .object = .empty });
            break :blk obj.getPtr("authoring").?;
        };
        if (au_ptr.* == .object) try au_ptr.object.put(arena, "requirements", try cloneValue(arena, req_v));
    }

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    var jw: std.json.Stringify = .{ .writer = &aw.writer, .options = .{ .whitespace = .indent_2 } };
    try jw.write(parsed.value);
    try aw.writer.writeByte('\n');
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = cj, .data = aw.writer.buffered() });

    if (kit_plugin) |kp| {
        const gd = try std.fs.path.join(gpa, &.{ course_dir, "AUTHORING.md" });
        defer gpa.free(gd);
        const has_guide = if (std.Io.Dir.cwd().readFileAlloc(io, gd, gpa, .limited(1024 * 1024))) |g| blk: {
            gpa.free(g);
            break :blk true;
        } else |_| false;
        if (!has_guide) {
            const src = try std.fs.path.join(gpa, &.{ kp.dir_path, "AUTHORING.md" });
            defer gpa.free(src);
            if (std.Io.Dir.cwd().readFileAlloc(io, src, gpa, .limited(1024 * 1024))) |g| {
                defer gpa.free(g);
                try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = gd, .data = g });
            } else |_| {}
        }
    }
}

fn cloneValue(arena: Allocator, v: std.json.Value) !std.json.Value {
    const text = try json_util.stringifyAlloc(arena, v);
    const p = try std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{});
    return p;
}

/// Kinds an agent can choose from: enabled plugins with a `kit`, plus "reading".
pub fn writeAvailableKinds(gpa: Allocator, io: std.Io, plugins_dir: []const u8, data_dir: []const u8, w: *std.Io.Writer) !void {
    var reg = try plugin_registry.PluginRegistry.load(gpa, io, plugins_dir);
    defer reg.deinit(gpa);
    reg.dropDisabled(gpa, io, data_dir);
    try w.writeByte('[');
    var first = true;
    for (reg.plugins) |p| {
        const kj = p.kit_json orelse continue;
        var parsed = std.json.parseFromSlice(std.json.Value, gpa, kj, .{}) catch continue;
        defer parsed.deinit();
        if (!first) try w.writeByte(',');
        first = false;
        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, p.id);
        try w.writeAll(",\"name\":");
        try json_util.writeJsonString(w, json_util.getObjString(parsed.value, "name") orelse p.name);
        try w.writeAll(",\"language\":");
        try json_util.writeJsonString(w, json_util.getObjString(parsed.value, "language") orelse "");
        try w.writeByte('}');
    }
    if (!first) try w.writeByte(',');
    try w.writeAll("{\"id\":\"reading\",\"name\":\"Reading course (no code)\",\"language\":\"\"}]");
}
