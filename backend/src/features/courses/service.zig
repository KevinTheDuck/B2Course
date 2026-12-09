const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const json_util = @import("../../core/json_util.zig");
const process_runner = @import("../../core/process_runner.zig");
const core_environ = @import("../../core/environ.zig");
const sqlite = @import("../../core/sqlite.zig");
const zip_util = @import("../../core/zip_util.zig");
const env_svc = @import("../environments/service.zig");
const plugin_registry = @import("../plugins/registry.zig");
const plugin_rpc = @import("../plugins/rpc_client.zig");
const progress_repo = @import("../progress/repository.zig");
const plugin_carry = @import("../plugins/carry.zig");
const model = @import("model.zig");
const parser = @import("parser.zig");

pub const ChapterDiskInfo = struct {
    summary: model.ChapterSummary,
    dir_path: []const u8,
};

pub const CourseDetail = struct {
    summary: model.CourseSummary,
    chapters: []model.ChapterSummary,

    pub fn deinit(self: *CourseDetail, gpa: Allocator) void {
        self.summary.deinit(gpa);
        for (self.chapters) |*c| c.deinit(gpa);
        gpa.free(self.chapters);
    }
};

pub const ChapterDetail = struct {
    course_id: []const u8,
    summary: model.ChapterSummary,
    parsed: parser.ParsedLesson,
    exercises: []model.ExerciseManifest,
    raw_markdown: []const u8,

    pub fn deinit(self: *ChapterDetail, gpa: Allocator) void {
        gpa.free(self.course_id);
        self.summary.deinit(gpa);
        self.parsed.deinit(gpa);
        for (self.exercises) |*e| e.deinit(gpa);
        gpa.free(self.exercises);
        gpa.free(self.raw_markdown);
    }
};

/// Resolves which runner plugin a course uses: `environment.runner` in course.json, otherwise the
/// first enabled plugin declaring the "runner" capability. Returns null when the course has no runner
/// (e.g. reading-only courses). Caller owns the returned slice.
pub fn resolveCourseRunnerAlloc(
    gpa: Allocator,
    io: std.Io,
    courses_dir: []const u8,
    plugins_dir: []const u8,
    course_id: []const u8,
) !?[]u8 {
    if (!isSafeId(course_id)) return error.InvalidId;
    const manifest_path = try std.fs.path.join(gpa, &.{ courses_dir, course_id, "course.json" });
    defer gpa.free(manifest_path);
    const raw = std.Io.Dir.cwd().readFileAlloc(io, manifest_path, gpa, .limited(2 * 1024 * 1024)) catch return null;
    defer gpa.free(raw);
    var parsed = std.json.parseFromSlice(std.json.Value, gpa, raw, .{}) catch return null;
    defer parsed.deinit();
    const root = parsed.value;
    if (root != .object) return null;

    if (root.object.get("environment")) |env| {
        if (json_util.getObjString(env, "runner")) |r| {
            if (r.len > 0) return try gpa.dupe(u8, r);
        }
    }

    var reg = try plugin_registry.PluginRegistry.load(gpa, io, plugins_dir);
    defer reg.deinit(gpa);
    for (json_util.getObjArray(root, "plugins") orelse &.{}) |pv| {
        if (pv != .string) continue;
        const plug = reg.findById(pv.string) orelse continue;
        for (plug.capabilities) |cap| {
            if (std.mem.eql(u8, cap, "runner")) return try gpa.dupe(u8, plug.id);
        }
    }
    return null;
}

pub fn loadCourseSummary(gpa: Allocator, io: std.Io, course_dir: []const u8) !model.CourseSummary {
    const manifest_path = try std.fs.path.join(gpa, &.{ course_dir, "course.json" });
    defer gpa.free(manifest_path);

    const raw = try std.Io.Dir.cwd().readFileAlloc(io, manifest_path, gpa, .limited(2 * 1024 * 1024));
    defer gpa.free(raw);

    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
    defer parsed.deinit();
    const root = parsed.value;
    if (root != .object) return error.InvalidCourseManifest;

    const id = json_util.getObjString(root, "id") orelse return error.InvalidCourseManifest;
    const title = json_util.getObjString(root, "title") orelse id;
    const subtitle = json_util.getObjString(root, "subtitle") orelse "";
    const short_title = json_util.getObjString(root, "short_title") orelse "";
    const description = json_util.getObjString(root, "description") orelse "";
    const author = json_util.getObjString(root, "author") orelse "";
    const language = json_util.getObjString(root, "language") orelse "";
    const version = json_util.getObjString(root, "version") orelse "0.1.0";
    const plugins = try json_util.cloneStringArray(gpa, root, "plugins");
    const profiles = try json_util.cloneStringArray(gpa, root, "runner_profiles");

    const chapters_arr = json_util.getObjArray(root, "chapters") orelse &.{};

    return .{
        .id = try gpa.dupe(u8, id),
        .title = try gpa.dupe(u8, title),
        .subtitle = try gpa.dupe(u8, subtitle),
        .short_title = try gpa.dupe(u8, short_title),
        .description = try gpa.dupe(u8, description),
        .author = try gpa.dupe(u8, author),
        .language = try gpa.dupe(u8, language),
        .version = try gpa.dupe(u8, version),
        .chapter_count = chapters_arr.len,
        .plugins = plugins,
        .runner_profiles = profiles,
    };
}

pub fn listCourses(gpa: Allocator, io: std.Io, courses_dir: []const u8) ![]model.CourseSummary {
    const cwd = std.Io.Dir.cwd();
    var dir = cwd.openDir(io, courses_dir, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => return err,
    };
    defer dir.close(io);

    var list: std.ArrayList(model.CourseSummary) = .empty;
    errdefer {
        for (list.items) |*c| c.deinit(gpa);
        list.deinit(gpa);
    }

    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory) continue;
        if (entry.name.len == 0 or entry.name[0] == '.') continue; // staging folders, .git, …
        const cdir = try std.fs.path.join(gpa, &.{ courses_dir, entry.name });
        defer gpa.free(cdir);
        const summary = loadCourseSummary(gpa, io, cdir) catch continue;
        try list.append(gpa, summary);
    }

    std.mem.sort(model.CourseSummary, list.items, {}, struct {
        fn lessThan(_: void, a: model.CourseSummary, b: model.CourseSummary) bool {
            return std.mem.order(u8, a.id, b.id) == .lt;
        }
    }.lessThan);

    return list.toOwnedSlice(gpa);
}

pub fn getCourseDetail(gpa: Allocator, io: std.Io, courses_dir: []const u8, course_id: []const u8) !CourseDetail {
    if (!isSafeId(course_id)) return error.InvalidCourseId;
    const course_dir = try std.fs.path.join(gpa, &.{ courses_dir, course_id });
    defer gpa.free(course_dir);

    const manifest_path = try std.fs.path.join(gpa, &.{ course_dir, "course.json" });
    defer gpa.free(manifest_path);

    const raw = std.Io.Dir.cwd().readFileAlloc(io, manifest_path, gpa, .limited(2 * 1024 * 1024)) catch return error.CourseNotFound;
    defer gpa.free(raw);

    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
    defer parsed.deinit();
    const root = parsed.value;
    if (root != .object) return error.InvalidCourseManifest;

    var summary = try loadCourseSummary(gpa, io, course_dir);
    errdefer summary.deinit(gpa);

    var chapters: std.ArrayList(model.ChapterSummary) = .empty;
    errdefer {
        for (chapters.items) |*c| c.deinit(gpa);
        chapters.deinit(gpa);
    }

    if (json_util.getObjArray(root, "chapters")) |arr| {
        for (arr, 0..) |item, idx| {
            if (item != .object) continue;
            const cid = json_util.getObjString(item, "id") orelse continue;
            const ctitle = json_util.getObjString(item, "title") orelse cid;
            const cpart = json_util.getObjString(item, "part") orelse "";
            const csum = json_util.getObjString(item, "summary") orelse "";
            const cnum: usize = @intCast(@max(1, json_util.getObjInt(item, "number") orelse @as(i64, @intCast(idx + 1))));
            const est: usize = @intCast(@max(1, json_util.getObjInt(item, "estimated_minutes") orelse 20));

            // Count steps and exercises from lesson.md if present
            var step_count: usize = 0;
            var exercise_count: usize = 0;
            const lesson_path = try std.fs.path.join(gpa, &.{ course_dir, "chapters", cid, "lesson.md" });
            defer gpa.free(lesson_path);
            if (std.Io.Dir.cwd().readFileAlloc(io, lesson_path, gpa, .limited(4 * 1024 * 1024))) |lraw| {
                defer gpa.free(lraw);
                if (parser.parseLessonMarkdown(gpa, lraw)) |lp_const| {
                    var lp = lp_const;
                    defer lp.deinit(gpa);
                    step_count = lp.steps.len;
                    for (lp.steps) |s| {
                        for (s.blocks) |b| {
                            if (b == .exercise) exercise_count += 1;
                        }
                    }
                } else |_| {}
            } else |_| {}

            try chapters.append(gpa, .{
                .id = try gpa.dupe(u8, cid),
                .number = cnum,
                .title = try gpa.dupe(u8, ctitle),
                .part = try gpa.dupe(u8, cpart),
                .summary = try gpa.dupe(u8, csum),
                .estimated_minutes = est,
                .step_count = step_count,
                .exercise_count = exercise_count,
            });
        }
    }

    return .{
        .summary = summary,
        .chapters = try chapters.toOwnedSlice(gpa),
    };
}

pub fn loadExerciseManifest(gpa: Allocator, io: std.Io, exercise_dir: []const u8) !model.ExerciseManifest {
    const manifest_path = try std.fs.path.join(gpa, &.{ exercise_dir, "exercise.json" });
    defer gpa.free(manifest_path);

    const raw = std.Io.Dir.cwd().readFileAlloc(io, manifest_path, gpa, .limited(1024 * 1024)) catch return error.ExerciseNotFound;
    errdefer gpa.free(raw);

    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
    defer parsed.deinit();
    const root = parsed.value;
    if (root != .object) return error.InvalidExerciseManifest;

    const id = json_util.getObjString(root, "id") orelse return error.InvalidExerciseManifest;
    const title = json_util.getObjString(root, "title") orelse id;
    const diff = json_util.getObjString(root, "difficulty") orelse "easy";
    // Empty runner = "use the course runner" (resolved at execution time via resolveCourseRunnerAlloc).
    const runner = json_util.getObjString(root, "runner") orelse "";
    const profiles = try json_util.cloneStringArray(gpa, root, "profiles");
    const def_prof = json_util.getObjString(root, "default_profile") orelse if (profiles.len > 0) profiles[0] else "default";
    const desc = json_util.getObjString(root, "description") orelse "";
    const concepts = try json_util.cloneStringArray(gpa, root, "concepts");
    const hints = try json_util.cloneStringArray(gpa, root, "hints");

    const starter_dir = try std.fs.path.join(gpa, &.{ exercise_dir, "starter" });
    defer gpa.free(starter_dir);
    const starter_files = try collectRelativeFiles(gpa, io, starter_dir);

    return .{
        .id = try gpa.dupe(u8, id),
        .title = try gpa.dupe(u8, title),
        .difficulty = try gpa.dupe(u8, diff),
        .runner = try gpa.dupe(u8, runner),
        .default_profile = try gpa.dupe(u8, def_prof),
        .profiles = profiles,
        .description = try gpa.dupe(u8, desc),
        .concepts = concepts,
        .hints = hints,
        .starter_files = starter_files,
        .raw_json = raw,
    };
}

pub fn collectRelativeFiles(gpa: Allocator, io: std.Io, root_dir: []const u8) ![]const []const u8 {
    const cwd = std.Io.Dir.cwd();
    var dir = cwd.openDir(io, root_dir, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => return err,
    };
    defer dir.close(io);

    var walker = try dir.walk(gpa);
    defer walker.deinit();

    var files: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (files.items) |f| gpa.free(f);
        files.deinit(gpa);
    }

    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        // Normalize separators to '/'
        const norm = try gpa.dupe(u8, entry.path);
        for (norm) |*ch| {
            if (ch.* == '\\') ch.* = '/';
        }
        try files.append(gpa, norm);
    }

    std.mem.sort([]const u8, files.items, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lessThan);

    return files.toOwnedSlice(gpa);
}

pub fn getChapterDetail(
    gpa: Allocator,
    io: std.Io,
    courses_dir: []const u8,
    course_id: []const u8,
    chapter_id: []const u8,
) !ChapterDetail {
    if (!isSafeId(course_id) or !isSafeId(chapter_id)) return error.InvalidId;

    // Read only course.json to locate the requested chapter metadata, without parsing every chapter.
    const manifest_path = try std.fs.path.join(gpa, &.{ courses_dir, course_id, "course.json" });
    defer gpa.free(manifest_path);
    const course_raw = std.Io.Dir.cwd().readFileAlloc(io, manifest_path, gpa, .limited(2 * 1024 * 1024)) catch return error.CourseNotFound;
    defer gpa.free(course_raw);

    var course_parsed = try std.json.parseFromSlice(std.json.Value, gpa, course_raw, .{});
    defer course_parsed.deinit();
    if (course_parsed.value != .object) return error.InvalidCourseManifest;

    var ch_num: usize = 1;
    var ch_title: []const u8 = chapter_id;
    var ch_part: []const u8 = "";
    var ch_sum: []const u8 = "";
    var ch_est: usize = 20;
    var found = false;

    if (json_util.getObjArray(course_parsed.value, "chapters")) |arr| {
        for (arr, 0..) |item, idx| {
            if (item != .object) continue;
            const cid = json_util.getObjString(item, "id") orelse continue;
            if (!std.mem.eql(u8, cid, chapter_id)) continue;
            found = true;
            ch_title = json_util.getObjString(item, "title") orelse cid;
            ch_part = json_util.getObjString(item, "part") orelse "";
            ch_sum = json_util.getObjString(item, "summary") orelse "";
            ch_num = @intCast(@max(1, json_util.getObjInt(item, "number") orelse @as(i64, @intCast(idx + 1))));
            ch_est = @intCast(@max(1, json_util.getObjInt(item, "estimated_minutes") orelse 20));
            break;
        }
    }
    if (!found) return error.ChapterNotFound;

    var summary: model.ChapterSummary = .{
        .id = try gpa.dupe(u8, chapter_id),
        .number = ch_num,
        .title = try gpa.dupe(u8, ch_title),
        .part = try gpa.dupe(u8, ch_part),
        .summary = try gpa.dupe(u8, ch_sum),
        .estimated_minutes = ch_est,
    };
    errdefer summary.deinit(gpa);

    const chapter_dir = try std.fs.path.join(gpa, &.{ courses_dir, course_id, "chapters", chapter_id });
    defer gpa.free(chapter_dir);

    const lesson_path = try std.fs.path.join(gpa, &.{ chapter_dir, "lesson.md" });
    defer gpa.free(lesson_path);
    const raw_md = std.Io.Dir.cwd().readFileAlloc(io, lesson_path, gpa, .limited(8 * 1024 * 1024)) catch return error.LessonNotFound;
    errdefer gpa.free(raw_md);

    var parsed = try parser.parseLessonMarkdown(gpa, raw_md);
    errdefer parsed.deinit(gpa);

    var exercises: std.ArrayList(model.ExerciseManifest) = .empty;
    errdefer {
        for (exercises.items) |*e| e.deinit(gpa);
        exercises.deinit(gpa);
    }

    var exercise_count: usize = 0;
    for (parsed.steps) |step| {
        for (step.blocks) |blk| {
            if (blk == .exercise) {
                exercise_count += 1;
                const ex_dir = try std.fs.path.join(gpa, &.{ chapter_dir, blk.exercise.path });
                defer gpa.free(ex_dir);
                const ex_man = try loadExerciseManifest(gpa, io, ex_dir);
                try exercises.append(gpa, ex_man);
            }
        }
    }
    summary.step_count = parsed.steps.len;
    summary.exercise_count = exercise_count;

    return .{
        .course_id = try gpa.dupe(u8, course_id),
        .summary = summary,
        .parsed = parsed,
        .exercises = try exercises.toOwnedSlice(gpa),
        .raw_markdown = raw_md,
    };
}

pub const ValidationReport = struct {
    ok: bool,
    errors: []const []const u8,
    warnings: []const []const u8,

    pub fn deinit(self: *ValidationReport, gpa: Allocator) void {
        for (self.errors) |e| gpa.free(e);
        gpa.free(self.errors);
        for (self.warnings) |w| gpa.free(w);
        gpa.free(self.warnings);
    }
};

fn isBoldCapsHeaderLine(trimmed: []const u8) bool {
    if (trimmed.len < 6) return false;
    if (!std.mem.startsWith(u8, trimmed, "**") or !std.mem.endsWith(u8, trimmed, "**")) return false;
    const inner = trimmed[2 .. trimmed.len - 2];
    if (std.mem.indexOf(u8, inner, "**") != null) return false;
    var alpha_count: usize = 0;
    for (inner) |c| {
        if (c >= 'A' and c <= 'Z') {
            alpha_count += 1;
        } else if ((c >= '0' and c <= '9') or c == ' ' or c == '/' or c == '-' or c == '(' or c == ')' or c == ',') {
            continue;
        } else {
            return false;
        }
    }
    return alpha_count >= 3;
}

fn isRawEscapeLine(trimmed: []const u8) bool {
    return std.mem.eql(u8, trimmed, "\\n") or
        std.mem.eql(u8, trimmed, "\\r") or
        std.mem.eql(u8, trimmed, "\\t") or
        std.mem.eql(u8, trimmed, "\\\\") or
        std.mem.eql(u8, trimmed, "\\\"");
}

fn countArrowOccurrences(text: []const u8) usize {
    var count: usize = 0;
    var i: usize = 0;
    while (i + 2 < text.len) : (i += 1) {
        if (std.mem.eql(u8, text[i .. i + 3], "-->") or
            std.mem.eql(u8, text[i .. i + 3], "-.-") or
            std.mem.eql(u8, text[i .. i + 3], "==>"))
        {
            count += 1;
            i += 2;
        }
    }
    return count;
}

fn isValidMermaidHeader(content: []const u8) bool {
    const trimmed = std.mem.trim(u8, content, " \r\n\t");
    if (trimmed.len == 0) return false;
    const prefixes = [_][]const u8{
        "flowchart",
        "graph",
        "classDiagram",
        "sequenceDiagram",
        "stateDiagram",
        "erDiagram",
        "xychart-beta",
        "pie",
        "gantt",
        "mindmap",
        "timeline",
        "gitGraph",
        "block-beta",
    };
    for (prefixes) |p| {
        if (std.mem.startsWith(u8, trimmed, p)) return true;
    }
    return false;
}

/// Per-course authoring requirements from `course.json` → `authoring.requirements`.
/// Defaults reproduce the original behaviour so existing courses validate exactly as before.
pub const ValidationPolicy = struct {
    /// Difficulty tiers every chapter should cover (empty = no tier rule, e.g. reading-only courses).
    difficulty_tiers: []const []const u8 = &.{ "easy", "medium", "challenging" },
    /// Warn when a step has no interactive block.
    checkpoint_per_step: bool = true,
    /// Lint for PDF-extraction artifacts (flattened **CAPS** table headers, raw escape lines).
    lint_pdf_artifacts: bool = true,
    owned_tiers: ?[]const []const u8 = null,

    pub fn load(gpa: Allocator, io: std.Io, courses_dir: []const u8, course_id: []const u8) ValidationPolicy {
        var pol: ValidationPolicy = .{};
        const p = std.fs.path.join(gpa, &.{ courses_dir, course_id, "course.json" }) catch return pol;
        defer gpa.free(p);
        const raw = std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(2 * 1024 * 1024)) catch return pol;
        defer gpa.free(raw);
        var parsed = std.json.parseFromSlice(std.json.Value, gpa, raw, .{}) catch return pol;
        defer parsed.deinit();
        const au = parsed.value.object.get("authoring") orelse return pol;
        const req = au.object.get("requirements") orelse return pol;
        if (req != .object) return pol;
        if (json_util.getObjBool(req, "checkpoint_per_step")) |b| pol.checkpoint_per_step = b;
        if (json_util.getObjBool(req, "lint_pdf_artifacts")) |b| pol.lint_pdf_artifacts = b;
        if (req.object.get("difficulty_tiers") != null) {
            const tiers = json_util.cloneStringArray(gpa, req, "difficulty_tiers") catch return pol;
            pol.difficulty_tiers = tiers;
            pol.owned_tiers = tiers;
        }
        return pol;
    }

    pub fn deinit(self: *ValidationPolicy, gpa: Allocator) void {
        if (self.owned_tiers) |t| {
            for (t) |x| gpa.free(x);
            gpa.free(t);
        }
    }
};

fn lintMarkdownBlock(
    gpa: Allocator,
    step_id: []const u8,
    markdown: []const u8,
    errors: *std.ArrayList([]const u8),
    pdf_lint: bool,
) !void {
    var in_fence = false;
    var has_gfm_table = false;
    var line_num: usize = 0;
    var last_caps_line: ?usize = null;
    var caps_cluster: usize = 0;
    var reported_caps = false;
    var last_esc_line: ?usize = null;
    var esc_cluster: usize = 0;
    var reported_esc = false;

    var it = std.mem.splitScalar(u8, markdown, '\n');
    while (it.next()) |raw_line| {
        line_num += 1;
        const trimmed = std.mem.trim(u8, raw_line, " \t\r");
        if (std.mem.startsWith(u8, trimmed, "```")) {
            in_fence = !in_fence;
            continue;
        }
        if (in_fence) continue;

        if (std.mem.startsWith(u8, trimmed, "|") and std.mem.endsWith(u8, trimmed, "|") and trimmed.len >= 3) {
            has_gfm_table = true;
        }

        if (isBoldCapsHeaderLine(trimmed)) {
            if (last_caps_line) |prev| {
                if (line_num - prev <= 5) {
                    caps_cluster += 1;
                } else {
                    caps_cluster = 1;
                }
            } else {
                caps_cluster = 1;
            }
            last_caps_line = line_num;
            if (pdf_lint and caps_cluster >= 2 and !has_gfm_table and !reported_caps) {
                try errors.append(gpa, try std.fmt.allocPrint(
                    gpa,
                    "Step '{s}' has flattened PDF table column headers (**CAPS**) instead of a Markdown pipe table (| col | col |)",
                    .{step_id},
                ));
                reported_caps = true;
            }
        }

        if (isRawEscapeLine(trimmed)) {
            if (last_esc_line) |prev| {
                if (line_num - prev <= 6) {
                    esc_cluster += 1;
                } else {
                    esc_cluster = 1;
                }
            } else {
                esc_cluster = 1;
            }
            last_esc_line = line_num;
            if (pdf_lint and esc_cluster >= 2 and !reported_esc) {
                try errors.append(gpa, try std.fmt.allocPrint(
                    gpa,
                    "Step '{s}' has raw escape lines (\\n, \\r, \\\\, etc.) outside backticks or a Markdown table",
                    .{step_id},
                ));
                reported_esc = true;
            }
        }
    }

    if (in_fence) {
        try errors.append(gpa, try std.fmt.allocPrint(gpa, "Step '{s}' has an unclosed code fence (```)", .{step_id}));
    }
}

pub fn validateChapter(
    gpa: Allocator,
    io: std.Io,
    courses_dir: []const u8,
    plugins_dir: []const u8,
    course_id: []const u8,
    chapter_id: []const u8,
) !ValidationReport {
    var errors: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (errors.items) |e| gpa.free(e);
        errors.deinit(gpa);
    }
    var warnings: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (warnings.items) |w| gpa.free(w);
        warnings.deinit(gpa);
    }

    var reg = try plugin_registry.PluginRegistry.load(gpa, io, plugins_dir);
    defer reg.deinit(gpa);

    var detail = getChapterDetail(gpa, io, courses_dir, course_id, chapter_id) catch |err| {
        const hint: []const u8 = switch (err) {
            error.InvalidCheckJson => " — a :::check body must be a JSON object with at least \"prompt\" and \"explanation\" (plus \"options\" + \"correct_index\" for concept-mcq)",
            error.MissingCheckId => " — every :::check needs id=\"...\"",
            error.MissingDiagramCaption, error.MissingDiagramReason, error.InvalidDiagramBlock => " — :::diagram needs caption=\"...\" and reason=\"...\" and a non-empty body",
            error.InvalidExerciseDifficulty => " — exercise difficulty must be easy, medium, or challenging",
            error.MissingExercisePath, error.MissingExerciseId => " — :::exercise needs id=\"...\" and path=\"exercises/<id>\"",
            error.InvalidPluginPayloadJson, error.MissingPluginBlockId => " — a :::plugin block needs id=\"...\" and a JSON object body",
            else => "",
        };
        try errors.append(gpa, try std.fmt.allocPrint(gpa, "Failed to parse chapter {s}: {s}{s}", .{ chapter_id, @errorName(err), hint }));
        return .{
            .ok = false,
            .errors = try errors.toOwnedSlice(gpa),
            .warnings = try warnings.toOwnedSlice(gpa),
        };
    };
    defer detail.deinit(gpa);

    // Load optional ledger.json for concept validation
    const ledger_path = try std.fs.path.join(gpa, &.{ courses_dir, course_id, "ledger.json" });
    defer gpa.free(ledger_path);
    const ledger_raw = std.Io.Dir.cwd().readFileAlloc(io, ledger_path, gpa, .limited(2 * 1024 * 1024)) catch null;
    defer if (ledger_raw) |lr| gpa.free(lr);

    var step_ids = std.StringHashMap(void).init(gpa);
    defer step_ids.deinit();
    var check_ids = std.StringHashMap(void).init(gpa);
    defer check_ids.deinit();

    var policy = ValidationPolicy.load(gpa, io, courses_dir, course_id);
    defer policy.deinit(gpa);
    var seen_tiers = std.StringHashMap(void).init(gpa);
    defer seen_tiers.deinit();

    const chapter_dir = try std.fs.path.join(gpa, &.{ courses_dir, course_id, "chapters", chapter_id });
    defer gpa.free(chapter_dir);

    for (detail.parsed.steps) |step| {
        if (step_ids.contains(step.id)) {
            try errors.append(gpa, try std.fmt.allocPrint(gpa, "Duplicate step id: {s}", .{step.id}));
        } else {
            try step_ids.put(step.id, {});
        }

        var step_interactive_count: usize = 0;

        for (step.blocks) |blk| {
            switch (blk) {
                .markdown => |md_text| {
                    try lintMarkdownBlock(gpa, step.id, md_text, &errors, policy.lint_pdf_artifacts);
                },
                .diagram => |d| {
                    if (std.mem.eql(u8, d.diagram_type, "mermaid")) {
                        if (!isValidMermaidHeader(d.content)) {
                            try errors.append(gpa, try std.fmt.allocPrint(
                                gpa,
                                "Step '{s}' diagram '{s}' has empty or unrecognized Mermaid diagram syntax",
                                .{ step.id, d.caption },
                            ));
                        } else {
                            const trim_d = std.mem.trim(u8, d.content, " \r\n\t");
                            if ((std.mem.startsWith(u8, trim_d, "flowchart LR") or std.mem.startsWith(u8, trim_d, "graph LR")) and countArrowOccurrences(trim_d) > 5) {
                                try warnings.append(gpa, try std.fmt.allocPrint(
                                    gpa,
                                    "Step '{s}' diagram '{s}' uses wide horizontal 'flowchart LR' with >5 edges; prefer 'flowchart TD' for readability",
                                    .{ step.id, d.caption },
                                ));
                            }
                        }
                    }
                },
                .check => |c| {
                    step_interactive_count += 1;
                    if (check_ids.contains(c.id)) {
                        try errors.append(gpa, try std.fmt.allocPrint(gpa, "Duplicate check id: {s}", .{c.id}));
                    } else {
                        try check_ids.put(c.id, {});
                    }
                    if (std.mem.eql(u8, c.check_kind, "concept-mcq") and (c.options.len < 2 or c.correct_index == null)) {
                        try errors.append(gpa, try std.fmt.allocPrint(gpa, "Check {s} needs options and correct_index", .{c.id}));
                    }
                },
                .exercise => |e| {
                    step_interactive_count += 1;
                    try seen_tiers.put(e.difficulty, {});

                    const ex_dir = try std.fs.path.join(gpa, &.{ chapter_dir, e.path });
                    defer gpa.free(ex_dir);
                    for ([_][]const u8{ "starter", "tests", "solution" }) |sub| {
                        const sub_path = try std.fs.path.join(gpa, &.{ ex_dir, sub });
                        defer gpa.free(sub_path);
                        var d = std.Io.Dir.cwd().openDir(io, sub_path, .{}) catch {
                            try errors.append(gpa, try std.fmt.allocPrint(gpa, "Exercise {s} missing directory '{s}'", .{ e.id, sub }));
                            continue;
                        };
                        d.close(io);
                    }
                },
                .plugin => |p| {
                    step_interactive_count += 1;
                    const plugin_opt = reg.findById(p.plugin_id);
                    if (plugin_opt == null) {
                        try errors.append(gpa, try std.fmt.allocPrint(gpa, "Unknown plugin referenced: {s}", .{p.plugin_id}));
                    } else {
                        const plug = plugin_opt.?;
                        if (!reg.hasBlockType(p.plugin_id, p.block_type)) {
                            try errors.append(gpa, try std.fmt.allocPrint(gpa, "Plugin {s} does not define block type '{s}'", .{ p.plugin_id, p.block_type }));
                        }
                        if (plug.backend != null) {
                            var rpc_params: std.Io.Writer.Allocating = .init(gpa);
                            defer rpc_params.deinit();
                            try rpc_params.writer.writeAll("{\"block_type\":");
                            try json_util.writeJsonString(&rpc_params.writer, p.block_type);
                            try rpc_params.writer.writeAll(",\"id\":");
                            try json_util.writeJsonString(&rpc_params.writer, p.id);
                            try rpc_params.writer.writeAll(",\"payload\":");
                            try rpc_params.writer.writeAll(p.payload_json);
                            if (ledger_raw) |lr| {
                                try rpc_params.writer.writeAll(",\"ledger\":");
                                try rpc_params.writer.writeAll(lr);
                            }
                            try rpc_params.writer.writeByte('}');

                            if (plugin_rpc.callRaw(gpa, io, plug, "block/validate", rpc_params.writer.buffered())) |resp_raw| {
                                defer gpa.free(resp_raw);
                                if (std.json.parseFromSlice(std.json.Value, gpa, resp_raw, .{})) |rp_const| {
                                    var rp = rp_const;
                                    defer rp.deinit();
                                    if (rp.value.object.get("result")) |res| {
                                        if (json_util.getObjBool(res, "valid") == false) {
                                            const msg = json_util.getObjString(res, "error") orelse "Plugin validation failed";
                                            try errors.append(gpa, try std.fmt.allocPrint(gpa, "Plugin {s}:{s} ({s}): {s}", .{ p.plugin_id, p.block_type, p.id, msg }));
                                        }
                                    }
                                } else |_| {}
                            } else |_| {}
                        }
                    }
                },
            }
        }

        if (policy.checkpoint_per_step and step_interactive_count == 0) {
            try warnings.append(gpa, try std.fmt.allocPrint(
                gpa,
                "Step '{s}' has no interactive checkpoints (add at least one :::check, :::exercise, or :::plugin block)",
                .{step.id},
            ));
        }
    }

    for (policy.difficulty_tiers) |tier| {
        if (!seen_tiers.contains(tier)) {
            try warnings.append(gpa, try std.fmt.allocPrint(gpa, "Chapter has no '{s}' exercise (required tiers come from course.json authoring.requirements.difficulty_tiers)", .{tier}));
        }
    }

    return .{
        .ok = errors.items.len == 0,
        .errors = try errors.toOwnedSlice(gpa),
        .warnings = try warnings.toOwnedSlice(gpa),
    };
}

/// Clones (or updates) a course repo, then installs any plugins the course carries that this
/// install is missing (reported in `report`).
pub const GitSourceSpec = struct {
    clone_url: []u8,
    branch: ?[]u8 = null,
    derived_id: []u8,

    pub fn deinit(self: *GitSourceSpec, gpa: Allocator) void {
        gpa.free(self.clone_url);
        if (self.branch) |b| gpa.free(b);
        gpa.free(self.derived_id);
    }
};

/// Normalizes a pasted repo URL (stripping `?query`/`#fragment` and `/tree/<branch>` web links)
/// and derives a filesystem-safe temporary clone id (converting dots/punctuation to `-`).
pub fn parseGitSourceAlloc(
    gpa: Allocator,
    repo_url: []const u8,
    course_id_opt: ?[]const u8,
    branch_opt: ?[]const u8,
) !GitSourceSpec {
    var clean = std.mem.trim(u8, repo_url, " \t\r\n");
    if (std.mem.startsWith(u8, clean, "http://") or std.mem.startsWith(u8, clean, "https://")) {
        if (std.mem.indexOfAny(u8, clean, "?#")) |q| {
            clean = clean[0..q];
        }
    }
    clean = std.mem.trimEnd(u8, clean, "/");

    var inferred_branch: ?[]u8 = null;
    errdefer if (inferred_branch) |b| gpa.free(b);

    if ((std.mem.startsWith(u8, clean, "http://") or std.mem.startsWith(u8, clean, "https://"))) {
        if (std.mem.indexOf(u8, clean, "/tree/")) |tree_idx| {
            const base_part = clean[0..tree_idx];
            const branch_part = clean[tree_idx + "/tree/".len ..];
            if (branch_part.len > 0) {
                clean = base_part;
                if (branch_opt == null) {
                    inferred_branch = try gpa.dupe(u8, branch_part);
                }
            }
        }
    }

    const derived_id = if (course_id_opt) |explicit| blk: {
        if (!isSafeId(explicit)) return error.InvalidCourseId;
        break :blk try gpa.dupe(u8, explicit);
    } else try sanitizeRepoIdAlloc(gpa, deriveRepoName(clean));
    errdefer gpa.free(derived_id);

    const branch_owned = if (branch_opt) |br|
        try gpa.dupe(u8, br)
    else if (inferred_branch) |ib| blk: {
        inferred_branch = null;
        break :blk ib;
    } else null;
    errdefer if (branch_owned) |b| gpa.free(b);

    return .{
        .clone_url = try gpa.dupe(u8, clean),
        .branch = branch_owned,
        .derived_id = derived_id,
    };
}

fn sanitizeRepoIdAlloc(gpa: Allocator, raw_name: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (raw_name) |c| {
        if (out.items.len >= 128) break;
        const ok = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '-' or c == '_';
        try out.append(gpa, if (ok) c else '-');
    }
    const trimmed = std.mem.trim(u8, out.items, "-");
    if (trimmed.len == 0 or !isSafeId(trimmed)) {
        out.deinit(gpa);
        return gpa.dupe(u8, "imported-course");
    }
    const dup = try gpa.dupe(u8, trimmed);
    out.deinit(gpa);
    return dup;
}

pub fn importCourseFromGit(
    gpa: Allocator,
    io: std.Io,
    courses_dir: []const u8,
    plugins_dir: []const u8,
    repo_url: []const u8,
    course_id_opt: ?[]const u8,
    branch_opt: ?[]const u8,
    access_token: []const u8,
    report: *plugin_carry.InstallReport,
) !model.CourseSummary {
    var src = try parseGitSourceAlloc(gpa, repo_url, course_id_opt, branch_opt);
    defer src.deinit(gpa);

    const derived_id = src.derived_id;
    const target_dir = try std.fs.path.join(gpa, &.{ courses_dir, derived_id });
    defer gpa.free(target_dir);

    const exists = blk: {
        var d = std.Io.Dir.cwd().openDir(io, target_dir, .{}) catch break :blk false;
        d.close(io);
        break :blk true;
    };

    if (exists) {
        const git_dir = try std.fs.path.join(gpa, &.{ target_dir, ".git" });
        defer gpa.free(git_dir);
        var gd = std.Io.Dir.cwd().openDir(io, git_dir, .{}) catch return error.CourseAlreadyExists;
        gd.close(io);
    }

    var cleanup_target = false;
    errdefer if (cleanup_target) std.Io.Dir.cwd().deleteTree(io, target_dir) catch {};

    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(gpa);
    if (exists) {
        try argv.appendSlice(gpa, &.{ "git", "-C", target_dir, "pull", "--ff-only" });
    } else {
        try argv.appendSlice(gpa, &.{ "git", "clone", "--depth", "1" });
        if (src.branch) |br| try argv.appendSlice(gpa, &.{ "--branch", br });
        try argv.appendSlice(gpa, &.{ "--", src.clone_url, target_dir });
        cleanup_target = true;
    }
    const code = try runGit(gpa, io, argv.items, src.clone_url, access_token);
    if (code != 0) return if (exists) error.GitPullFailed else if (access_token.len == 0) error.GitCloneFailedMaybePrivate else error.GitCloneFailed;

    var summary = loadCourseSummary(gpa, io, target_dir) catch |err| switch (err) {
        error.FileNotFound => return error.MissingCourseJson,
        else => return err,
    };
    errdefer summary.deinit(gpa);

    // Courses are looked up by the id in course.json, so the folder must carry that id even when
    // the repository is named differently (e.g. "pro-cpp-course" holding "professional-cpp-6e").
    var final_dir: []const u8 = target_dir;
    var final_owned: ?[]u8 = null;
    defer if (final_owned) |f| gpa.free(f);
    if (!exists and course_id_opt == null and !std.mem.eql(u8, summary.id, derived_id)) {
        if (!isSafeId(summary.id)) {
            std.Io.Dir.cwd().deleteTree(io, target_dir) catch {};
            cleanup_target = false;
            return error.InvalidCourseId;
        }
        const by_id = try std.fs.path.join(gpa, &.{ courses_dir, summary.id });
        final_owned = by_id;
        final_dir = by_id;
        const already = blk: {
            var d = std.Io.Dir.cwd().openDir(io, by_id, .{}) catch break :blk false;
            d.close(io);
            break :blk true;
        };
        if (already) {
            // Same course already in the library: update that copy instead of keeping a duplicate.
            std.Io.Dir.cwd().deleteTree(io, target_dir) catch {};
            cleanup_target = false;
            const git_dir = try std.fs.path.join(gpa, &.{ by_id, ".git" });
            defer gpa.free(git_dir);
            var gd = std.Io.Dir.cwd().openDir(io, git_dir, .{}) catch return error.CourseAlreadyExists;
            gd.close(io);
            const pull_code = try runGit(gpa, io, &.{ "git", "-C", by_id, "pull", "--ff-only" }, src.clone_url, access_token);
            if (pull_code != 0) return error.GitPullFailed;
            summary.deinit(gpa);
            summary = try loadCourseSummary(gpa, io, by_id);
        } else {
            try std.Io.Dir.rename(std.Io.Dir.cwd(), target_dir, std.Io.Dir.cwd(), by_id, io);
            cleanup_target = false;
        }
    }
    cleanup_target = false;

    report.* = plugin_carry.installFromCourse(gpa, io, plugins_dir, final_dir) catch .{};
    return summary;
}

/// Runs git non-interactively. An optional personal access token is passed ONLY through
/// environment-provided config (`http.extraHeader`), so it never appears in argv (process list),
/// in the remote URL, or in the cloned repo's `.git/config`, and it is never stored.
fn runGit(gpa: Allocator, io: std.Io, argv: []const []const u8, repo_url: []const u8, token: []const u8) !u32 {
    const res = try runGitCapture(gpa, io, argv, repo_url, token, 180);
    defer gpa.free(res.out);
    if (res.code != 0) {
        std.log.warn("git failed (exit={d}): {s}", .{ res.code, res.out[0..@min(res.out.len, 500)] });
        if (res.code == 127 or
            std.mem.indexOf(u8, res.out, "symbol lookup error") != null or
            std.mem.indexOf(u8, res.out, "cannot open shared object") != null)
        {
            return error.GitExecFailed;
        }
    }
    return res.code;
}

pub const GitResult = struct {
    code: u32,
    /// stdout, trimmed of the final newline; on failure stderr. Owned by the caller.
    out: []u8,
};

/// `runGit`, also returning what git printed. `repo_url` only picks the token's user name.
pub fn runGitCapture(gpa: Allocator, io: std.Io, argv: []const []const u8, repo_url: []const u8, token: []const u8, timeout_s: i64) !GitResult {
    var env = try core_environ.cloneAlloc(gpa);
    defer env.deinit();
    try env.put("GIT_TERMINAL_PROMPT", "0");
    var header_buf: ?[]u8 = null;
    defer if (header_buf) |h| {
        @memset(h, 0);
        gpa.free(h);
    };
    if (token.len > 0) {
        // GitLab expects "oauth2" as the user for token auth; GitHub and most others accept any user.
        const user = if (std.mem.indexOf(u8, repo_url, "gitlab") != null) "oauth2" else "x-access-token";
        const cred = try std.fmt.allocPrint(gpa, "{s}:{s}", .{ user, token });
        defer {
            @memset(cred, 0);
            gpa.free(cred);
        }
        const enc_len = std.base64.standard.Encoder.calcSize(cred.len);
        const enc = try gpa.alloc(u8, enc_len);
        defer {
            @memset(enc, 0);
            gpa.free(enc);
        }
        _ = std.base64.standard.Encoder.encode(enc, cred);
        header_buf = try std.fmt.allocPrint(gpa, "Authorization: Basic {s}", .{enc});
        try env.put("GIT_CONFIG_COUNT", "2");
        try env.put("GIT_CONFIG_KEY_0", "credential.helper");
        try env.put("GIT_CONFIG_VALUE_0", "");
        try env.put("GIT_CONFIG_KEY_1", "http.extraHeader");
        try env.put("GIT_CONFIG_VALUE_1", header_buf.?);
    }
    const res = std.process.run(gpa, io, .{
        .argv = argv,
        .environ_map = &env,
        .stdout_limit = .limited(1024 * 1024),
        .stderr_limit = .limited(1024 * 1024),
        .timeout = .{ .duration = .{ .raw = std.Io.Duration.fromSeconds(timeout_s), .clock = .awake } },
    }) catch return error.GitUnavailable;
    const code: u32 = switch (res.term) {
        .exited => |c| c,
        else => 1,
    };
    defer gpa.free(res.stdout);
    defer gpa.free(res.stderr);
    const keep = if (code == 0) res.stdout else res.stderr;
    return .{ .code = code, .out = try gpa.dupe(u8, std.mem.trimEnd(u8, keep, "\r\n")) };
}

/// Unpacks a .b2c bundle into the courses folder, then installs any plugins the course carries that
/// this install is missing (reported in `report`).
pub fn importCourseBundle(
    gpa: Allocator,
    io: std.Io,
    courses_dir: []const u8,
    plugins_dir: []const u8,
    data_dir: []const u8,
    bundle_path: []const u8,
    report: *plugin_carry.InstallReport,
) !model.CourseSummary {
    // Unpack next to the destination, not in the data folder: the final step is a rename, and a
    // rename cannot cross drives (on Windows the app and %APPDATA% are often on different ones).
    // Hidden staging folders are skipped when listing courses.
    var rnd: [4]u8 = undefined;
    io.random(&rnd);
    const tmp_name = try std.fmt.allocPrint(gpa, ".import-{x}", .{rnd});
    defer gpa.free(tmp_name);
    const tmp_dir = try std.fs.path.join(gpa, &.{ courses_dir, tmp_name });
    defer gpa.free(tmp_dir);
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};

    try zip_util.unpackZipToDirectory(gpa, io, bundle_path, tmp_dir);

    const summary = try loadCourseSummary(gpa, io, tmp_dir);
    errdefer {
        var s = summary;
        s.deinit(gpa);
    }
    if (!isSafeId(summary.id)) return error.InvalidCourseId;

    const final_dir = try std.fs.path.join(gpa, &.{ courses_dir, summary.id });
    defer gpa.free(final_dir);
    std.Io.Dir.cwd().deleteTree(io, final_dir) catch {};
    try std.Io.Dir.rename(std.Io.Dir.cwd(), tmp_dir, std.Io.Dir.cwd(), final_dir, io);

    // Clear stale isolated environment cache from any prior version of this course
    const stale_env = try env_svc.getCourseEnvDir(gpa, data_dir, summary.id);
    defer gpa.free(stale_env);
    std.Io.Dir.cwd().deleteTree(io, stale_env) catch {};

    report.* = plugin_carry.installFromCourse(gpa, io, plugins_dir, final_dir) catch .{};
    return summary;
}

pub fn deleteCourseCompletelyJsonAlloc(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    db: *sqlite.Db,
    course_id: []const u8,
) ![]u8 {
    if (!isSafeId(course_id)) return error.InvalidCourseId;

    const course_dir = try std.fs.path.join(gpa, &.{ cfg.courses_dir, course_id });
    defer gpa.free(course_dir);

    const exists = blk: {
        var d = std.Io.Dir.cwd().openDir(io, course_dir, .{}) catch break :blk false;
        d.close(io);
        break :blk true;
    };
    if (!exists) return error.CourseNotFound;

    const course_bytes = env_svc.computeDirSizeBytes(gpa, io, course_dir);
    const env_dir = try env_svc.getCourseEnvDir(gpa, cfg.data_dir, course_id);
    defer gpa.free(env_dir);
    const ws_dir = try env_svc.getCourseWorkspacesDir(gpa, cfg.data_dir, course_id);
    defer gpa.free(ws_dir);
    const env_bytes = env_svc.computeDirSizeBytes(gpa, io, env_dir);
    const ws_bytes = env_svc.computeDirSizeBytes(gpa, io, ws_dir);

    const env_clean_json = try env_svc.cleanupCourseEnvironmentJsonAlloc(gpa, io, cfg, course_id, true);
    defer gpa.free(env_clean_json);

    try std.Io.Dir.cwd().deleteTree(io, course_dir);
    try progress_repo.deleteCourseProgress(db, course_id);

    const total_freed = course_bytes + env_bytes + ws_bytes;
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"ok\":true,\"course_id\":");
    try json_util.writeJsonString(w, course_id);
    try w.print(",\"freed_bytes\":{d},\"removed_paths\":[", .{total_freed});
    try json_util.writeJsonString(w, course_dir);
    if (env_bytes > 0) {
        try w.writeByte(',');
        try json_util.writeJsonString(w, env_dir);
    }
    if (ws_bytes > 0) {
        try w.writeByte(',');
        try json_util.writeJsonString(w, ws_dir);
    }
    try w.writeAll("]}");
    return aw.toOwnedSlice();
}

fn deriveRepoName(url: []const u8) []const u8 {
    var trimmed = std.mem.trimEnd(u8, url, "/");
    if (std.mem.endsWith(u8, trimmed, ".git")) {
        trimmed = trimmed[0 .. trimmed.len - 4];
    }
    if (std.mem.lastIndexOfScalar(u8, trimmed, '/')) |idx| {
        return trimmed[idx + 1 ..];
    }
    return "imported-course";
}

pub fn isSafeId(id: []const u8) bool {
    if (id.len == 0 or id.len > 128) return false;
    if (std.mem.indexOf(u8, id, "..") != null) return false;
    for (id) |c| {
        const ok = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '-' or c == '_';
        if (!ok) return false;
    }
    return true;
}
