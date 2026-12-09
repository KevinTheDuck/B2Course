const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const http_server = @import("../../core/http_server.zig");
const json_util = @import("../../core/json_util.zig");
const sqlite = @import("../../core/sqlite.zig");
const zip_util = @import("../../core/zip_util.zig");
const service = @import("service.zig");
const plugin_carry = @import("../plugins/carry.zig");
const course_updates = @import("../updates/courses.zig");

/// Course summary JSON plus which carried plugins were installed and which are still missing.
/// `updated` is set for a course update: false when it was already up to date.
fn sendImportResponse(gpa: Allocator, req: *std.http.Server.Request, summary: anytype, report: plugin_carry.InstallReport, updated: ?bool) !void {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try summary.writeJson(&aw.writer);
    const head = aw.writer.buffered();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try out.writer.writeAll(head[0 .. head.len - 1]); // drop the closing brace
    try out.writer.writeByte(',');
    try report.writeJsonFields(&out.writer);
    if (updated) |u| try out.writer.print(",\"updated\":{}", .{u});
    try out.writer.writeByte('}');
    try http_server.sendJson(req, .ok, out.writer.buffered());
}

pub fn handleListCourses(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, req: *std.http.Server.Request) !void {
    const courses = try service.listCourses(gpa, io, cfg.courses_dir);
    defer {
        for (courses) |*c| c.deinit(gpa);
        gpa.free(courses);
    }

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"courses\":[");
    for (courses, 0..) |c, i| {
        if (i > 0) try w.writeByte(',');
        try c.writeJson(w);
    }
    try w.writeAll("]}");
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handleGetCourse(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, course_id: []const u8, req: *std.http.Server.Request) !void {
    var detail = service.getCourseDetail(gpa, io, cfg.courses_dir, course_id) catch |err| switch (err) {
        error.CourseNotFound => {
            try http_server.sendError(gpa, req, .not_found, "COURSE_NOT_FOUND", "Course not found", course_id);
            return;
        },
        else => {
            try http_server.sendError(gpa, req, .bad_request, "COURSE_LOAD_ERROR", @errorName(err), course_id);
            return;
        },
    };
    defer detail.deinit(gpa);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"course\":");
    try detail.summary.writeJson(w);
    try w.writeAll(",\"chapters\":[");
    for (detail.chapters, 0..) |ch, i| {
        if (i > 0) try w.writeByte(',');
        try ch.writeJson(w);
    }
    try w.writeAll("]}");
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handleGetChapter(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    course_id: []const u8,
    chapter_id: []const u8,
    req: *std.http.Server.Request,
) !void {
    var detail = service.getChapterDetail(gpa, io, cfg.courses_dir, course_id, chapter_id) catch |err| switch (err) {
        error.CourseNotFound, error.ChapterNotFound, error.LessonNotFound => {
            try http_server.sendError(gpa, req, .not_found, "CHAPTER_NOT_FOUND", @errorName(err), chapter_id);
            return;
        },
        else => {
            try http_server.sendError(gpa, req, .bad_request, "CHAPTER_PARSE_ERROR", @errorName(err), chapter_id);
            return;
        },
    };
    defer detail.deinit(gpa);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"course_id\":");
    try json_util.writeJsonString(w, detail.course_id);
    try w.writeAll(",\"chapter\":");
    try detail.summary.writeJson(w);
    try w.writeAll(",\"steps\":[");
    for (detail.parsed.steps, 0..) |s, i| {
        if (i > 0) try w.writeByte(',');
        try s.writeJson(w);
    }
    try w.writeAll("],\"exercises\":[");
    for (detail.exercises, 0..) |ex, i| {
        if (i > 0) try w.writeByte(',');
        try ex.writeJson(w);
    }
    try w.writeAll("],\"raw_markdown\":");
    try json_util.writeJsonString(w, detail.raw_markdown);
    try w.writeByte('}');

    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handleGetLedger(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    course_id: []const u8,
    req: *std.http.Server.Request,
) !void {
    if (!service.isSafeId(course_id)) {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_COURSE_ID", "Invalid course ID", null);
        return;
    }
    const ledger_path = try std.fs.path.join(gpa, &.{ cfg.courses_dir, course_id, "ledger.json" });
    defer gpa.free(ledger_path);

    const raw = std.Io.Dir.cwd().readFileAlloc(io, ledger_path, gpa, .limited(2 * 1024 * 1024)) catch {
        try http_server.sendError(gpa, req, .not_found, "LEDGER_NOT_FOUND", "Course ledger not found", course_id);
        return;
    };
    defer gpa.free(raw);
    try http_server.sendJson(req, .ok, raw);
}

pub fn handleImportGit(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, req: *std.http.Server.Request) !void {
    const body = try http_server.readRequestBody(gpa, req, 256 * 1024);
    defer gpa.free(body);

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return;
    };
    defer parsed.deinit();

    const repo_url = json_util.getObjString(parsed.value, "repo_url") orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_REPO_URL", "Missing repo_url", null);
        return;
    };
    const course_id = json_util.getObjString(parsed.value, "course_id");
    const branch = json_util.getObjString(parsed.value, "branch");

    // Optional personal access token for private repos: used for this request only, never stored.
    const token = json_util.getObjString(parsed.value, "access_token") orelse "";
    var report: plugin_carry.InstallReport = .{};
    defer report.deinit(gpa);
    var summary = service.importCourseFromGit(gpa, io, cfg.courses_dir, cfg.plugins_dir, repo_url, course_id, branch, token, &report) catch |err| {
        const msg: []const u8 = switch (err) {
            error.GitCloneFailedMaybePrivate => "Couldn't get this course. If it's private, add an access token.",
            error.GitCloneFailed => "Couldn't get this course. Check the address and the access token.",
            error.GitPullFailed => "This course is already in your library and couldn't be updated.",
            error.GitUnavailable => "Install Git to add courses this way.",
            error.GitExecFailed => "Git couldn't run on this computer. Check your Git installation or app log.",
            error.InvalidCourseId, error.MissingCourseJson, error.InvalidCourseManifest => "This doesn't look like a B2Course course.",
            error.CourseAlreadyExists => "This course is already in your library.",
            else => @errorName(err),
        };
        try http_server.sendError(gpa, req, .bad_request, "GIT_IMPORT_FAILED", msg, null);
        return;
    };
    defer summary.deinit(gpa);
    try sendImportResponse(gpa, req, summary, report, null);
}

/// POST /api/v1/courses/{id}/update {access_token?}: moves a Git course to the newest commit of its
/// branch, then installs plugins it now carries. Answers like an import.
pub fn handleUpdateCourse(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, course_id: []const u8, req: *std.http.Server.Request) !void {
    const body = try http_server.readRequestBody(gpa, req, 64 * 1024);
    defer gpa.free(body);
    if (!service.isSafeId(course_id)) {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_COURSE_ID", "Invalid course ID", null);
        return;
    }
    var token: []const u8 = "";
    var parsed: ?std.json.Parsed(std.json.Value) = if (std.mem.trim(u8, body, " \t\r\n").len > 0)
        std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
            try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
            return;
        }
    else
        null;
    defer if (parsed) |*p| p.deinit();
    if (parsed) |p| token = json_util.getObjString(p.value, "access_token") orelse "";

    const dir = try std.fs.path.join(gpa, &.{ cfg.courses_dir, course_id });
    defer gpa.free(dir);
    if (!course_updates.isGitCopy(io, dir)) {
        try http_server.sendError(gpa, req, .not_found, "NOT_A_GIT_COURSE", "This course can't be updated online.", course_id);
        return;
    }
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const result = course_updates.updateLocked(arena.allocator(), io, course_id, dir, token) catch |err| {
        const msg: []const u8 = switch (err) {
            error.LocalChanges => "This course was changed on this computer, so it can't be updated automatically.",
            error.NotFastForward => "This course was changed on this computer, so it can't be updated automatically.",
            error.NeedsToken => if (token.len == 0) "This course is private. Add an access token to update it." else "This access token can't open the course.",
            error.UpdateUnavailable => "Couldn't download the update. Check your internet connection.",
            error.GitUnavailable => "Install Git to update this course.",
            else => "Couldn't update this course. Try again.",
        };
        const code = if (err == error.NeedsToken) "COURSE_NEEDS_TOKEN" else "COURSE_UPDATE_FAILED";
        try http_server.sendError(gpa, req, .conflict, code, msg, course_id);
        return;
    };
    var summary = service.loadCourseSummary(gpa, io, dir) catch {
        try http_server.sendError(gpa, req, .internal_server_error, "COURSE_INVALID", "The new version of this course has a problem. Let the course author know.", course_id);
        return;
    };
    defer summary.deinit(gpa);
    var report = plugin_carry.installFromCourse(gpa, io, cfg.plugins_dir, dir) catch plugin_carry.InstallReport{};
    defer report.deinit(gpa);
    try sendImportResponse(gpa, req, summary, report, result.updated);
}

pub fn handleImportBundle(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, req: *std.http.Server.Request) !void {
    // Read headers before the body: reading the body reuses the buffer the header slices point into.
    const is_upload = if (req.head.content_type) |ct| std.mem.indexOf(u8, ct, "application/octet-stream") != null else false;
    const body = try http_server.readRequestBody(gpa, req, 64 * 1024 * 1024);
    defer gpa.free(body);

    var summary: @import("model.zig").CourseSummary = undefined;
    var report: plugin_carry.InstallReport = .{};
    defer report.deinit(gpa);
    if (is_upload) {
        const tmp_zip = try std.fs.path.join(gpa, &.{ cfg.data_dir, "upload-bundle.b2c" });
        defer gpa.free(tmp_zip);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_zip, .data = body });
        defer std.Io.Dir.cwd().deleteFile(io, tmp_zip) catch {};
        summary = service.importCourseBundle(gpa, io, cfg.courses_dir, cfg.plugins_dir, cfg.data_dir, tmp_zip, &report) catch |err| {
            try http_server.sendError(gpa, req, .bad_request, "BUNDLE_IMPORT_FAILED", @errorName(err), null);
            return;
        };
    } else {
        var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
            try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
            return;
        };
        defer parsed.deinit();
        const bpath = json_util.getObjString(parsed.value, "bundle_path") orelse {
            try http_server.sendError(gpa, req, .bad_request, "MISSING_BUNDLE_PATH", "Missing bundle_path", null);
            return;
        };
        summary = service.importCourseBundle(gpa, io, cfg.courses_dir, cfg.plugins_dir, cfg.data_dir, bpath, &report) catch |err| {
            try http_server.sendError(gpa, req, .bad_request, "BUNDLE_IMPORT_FAILED", @errorName(err), null);
            return;
        };
    }
    defer summary.deinit(gpa);
    try sendImportResponse(gpa, req, summary, report, null);
}

pub fn handleExportCourse(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    course_id: []const u8,
    req: *std.http.Server.Request,
) !void {
    if (!service.isSafeId(course_id)) {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_COURSE_ID", "Invalid course ID", null);
        return;
    }
    const course_dir = try std.fs.path.join(gpa, &.{ cfg.courses_dir, course_id });
    defer gpa.free(course_dir);

    var d = std.Io.Dir.cwd().openDir(io, course_dir, .{}) catch {
        try http_server.sendError(gpa, req, .not_found, "COURSE_NOT_FOUND", "Course not found", course_id);
        return;
    };
    d.close(io);

    const out_name = try std.fmt.allocPrint(gpa, "{s}.b2c", .{course_id});
    defer gpa.free(out_name);
    const out_zip = try std.fs.path.join(gpa, &.{ cfg.data_dir, out_name });
    defer gpa.free(out_zip);
    defer std.Io.Dir.cwd().deleteFile(io, out_zip) catch {};

    // The bundle carries every plugin the course needs, so it works on a fresh install.
    _ = plugin_carry.vendorIntoCourse(gpa, io, cfg.plugins_dir, course_dir) catch 0;
    try zip_util.packDirectoryToZip(gpa, io, course_dir, out_zip);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, out_zip, gpa, .limited(128 * 1024 * 1024));
    defer gpa.free(bytes);

    const disp = try std.fmt.allocPrint(gpa, "attachment; filename=\"{s}.b2c\"", .{course_id});
    defer gpa.free(disp);
    try http_server.sendBytes(req, .ok, "application/zip", bytes, disp);
}

pub fn handleDeleteCourse(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    db: *sqlite.Db,
    db_mutex: *std.Io.Mutex,
    course_id: []const u8,
    req: *std.http.Server.Request,
) !void {
    try db_mutex.lock(io);
    defer db_mutex.unlock(io);

    const json = service.deleteCourseCompletelyJsonAlloc(gpa, io, cfg, db, course_id) catch |err| switch (err) {
        error.InvalidCourseId => {
            try http_server.sendError(gpa, req, .bad_request, "INVALID_COURSE_ID", "Invalid course ID", null);
            return;
        },
        error.CourseNotFound => {
            try http_server.sendError(gpa, req, .not_found, "COURSE_NOT_FOUND", "Course not found", course_id);
            return;
        },
        else => {
            try http_server.sendError(gpa, req, .internal_server_error, "COURSE_DELETE_FAILED", @errorName(err), course_id);
            return;
        },
    };
    defer gpa.free(json);
    try http_server.sendJson(req, .ok, json);
}
