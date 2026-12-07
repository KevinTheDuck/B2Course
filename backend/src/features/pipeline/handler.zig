const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const http_server = @import("../../core/http_server.zig");
const json_util = @import("../../core/json_util.zig");
const mcp_server = @import("../mcp/server.zig");
const book_ingest = @import("book_ingest.zig");
const agent_runner = @import("agent_runner.zig");

pub fn handleListProviders(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, req: *std.http.Server.Request) !void {
    const json = try agent_runner.discoverProvidersJsonAlloc(gpa, io, cfg);
    defer gpa.free(json);
    try http_server.sendJson(req, .ok, json);
}

pub fn handleValidateChapter(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, req: *std.http.Server.Request) !void {
    const body = try http_server.readRequestBody(gpa, req, 64 * 1024);
    defer gpa.free(body);

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return;
    };
    defer parsed.deinit();

    const course_id = json_util.getObjString(parsed.value, "course_id") orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_COURSE_ID", "Missing course_id", null);
        return;
    };
    const chapter_id = json_util.getObjString(parsed.value, "chapter_id") orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_CHAPTER_ID", "Missing chapter_id", null);
        return;
    };

    const json = mcp_server.runValidationAndTestsAlloc(gpa, io, cfg, course_id, chapter_id) catch |err| {
        try http_server.sendError(gpa, req, .bad_request, "VALIDATE_FAILED", @errorName(err), chapter_id);
        return;
    };
    defer gpa.free(json);
    try http_server.sendJson(req, .ok, json);
}

pub fn handleIngest(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, req: *std.http.Server.Request) !void {
    const body = try http_server.readRequestBody(gpa, req, 256 * 1024);
    defer gpa.free(body);

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return;
    };
    defer parsed.deinit();

    const source_path = json_util.getObjString(parsed.value, "source_path") orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_SOURCE_PATH", "Missing source_path", null);
        return;
    };
    const book_id = json_util.getObjString(parsed.value, "book_id") orelse {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_BOOK_ID", "Missing book_id", null);
        return;
    };
    const max_pages: usize = @intCast(@max(2, json_util.getObjInt(parsed.value, "max_pages_per_slice") orelse 10));

    var idx = book_ingest.ingestBook(gpa, io, cfg.sources_dir, source_path, book_id, max_pages) catch |err| {
        try http_server.sendError(gpa, req, .bad_request, "INGEST_FAILED", @errorName(err), source_path);
        return;
    };
    defer idx.deinit(gpa);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try idx.writeJson(&aw.writer);
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handleListBooks(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, req: *std.http.Server.Request) !void {
    const json = try book_ingest.listIngestedBooksJsonAlloc(gpa, io, cfg.sources_dir);
    defer gpa.free(json);
    try http_server.sendJson(req, .ok, json);
}

pub fn handleGetBook(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, book_id: []const u8, req: *std.http.Server.Request) !void {
    var idx = book_ingest.loadBookIndex(gpa, io, cfg.sources_dir, book_id) catch {
        try http_server.sendError(gpa, req, .not_found, "BOOK_NOT_FOUND", "Ingested book index not found", book_id);
        return;
    };
    defer idx.deinit(gpa);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try idx.writeJson(&aw.writer);
    try http_server.sendJson(req, .ok, aw.writer.buffered());
}

pub fn handleListJobs(gpa: Allocator, mgr: *agent_runner.JobManager, req: *std.http.Server.Request) !void {
    const json = try mgr.listJobsJsonAlloc(gpa);
    defer gpa.free(json);
    try http_server.sendJson(req, .ok, json);
}

pub fn handleStartJob(gpa: Allocator, mgr: *agent_runner.JobManager, req: *std.http.Server.Request) !void {
    const body = try http_server.readRequestBody(gpa, req, 256 * 1024);
    defer gpa.free(body);

    var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
        try http_server.sendError(gpa, req, .bad_request, "INVALID_JSON", "Malformed JSON", null);
        return;
    };
    defer parsed.deinit();

    const mode = json_util.getObjString(parsed.value, "mode") orelse "convert";
    const is_revise = std.mem.eql(u8, mode, "revise");
    const book_id = json_util.getObjString(parsed.value, "book_id") orelse "";
    if (!is_revise and book_id.len == 0) {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_BOOK_ID", "Missing book_id", null);
        return;
    }
    const course_id = json_util.getObjString(parsed.value, "course_id") orelse if (book_id.len > 0) book_id else {
        try http_server.sendError(gpa, req, .bad_request, "MISSING_COURSE_ID", "Missing course_id", null);
        return;
    };
    const provider = json_util.getObjString(parsed.value, "provider") orelse "claude";
    const model = json_util.getObjString(parsed.value, "model") orelse "default";
    const feedback = json_util.getObjString(parsed.value, "feedback") orelse "";
    const target_chapter_id = json_util.getObjString(parsed.value, "target_chapter_id") orelse "";
    const chapters = try json_util.cloneStringArray(gpa, parsed.value, "chapter_ids");
    defer {
        for (chapters) |c| gpa.free(c);
        gpa.free(chapters);
    }

    const job = mgr.startJob(book_id, course_id, provider, model, mode, feedback, target_chapter_id, chapters) catch |err| {
        try http_server.sendError(gpa, req, .bad_request, "JOB_START_FAILED", @errorName(err), null);
        return;
    };

    const json = (try mgr.getJobJsonAlloc(gpa, job.job_id)) orelse "{}";
    defer gpa.free(json);
    try http_server.sendJson(req, .ok, json);
}

pub fn handleGetJob(gpa: Allocator, mgr: *agent_runner.JobManager, job_id: []const u8, req: *std.http.Server.Request) !void {
    const json = (try mgr.getJobJsonAlloc(gpa, job_id)) orelse {
        try http_server.sendError(gpa, req, .not_found, "JOB_NOT_FOUND", "Pipeline job not found", job_id);
        return;
    };
    defer gpa.free(json);
    try http_server.sendJson(req, .ok, json);
}

pub fn handleCancelJob(gpa: Allocator, mgr: *agent_runner.JobManager, job_id: []const u8, req: *std.http.Server.Request) !void {
    if (!mgr.cancelJob(job_id)) {
        try http_server.sendError(gpa, req, .not_found, "JOB_NOT_FOUND", "Pipeline job not found", job_id);
        return;
    }
    const json = (try mgr.getJobJsonAlloc(gpa, job_id)) orelse "{}";
    defer gpa.free(json);
    try http_server.sendJson(req, .ok, json);
}

pub fn handleStreamJobEvents(gpa: Allocator, io: std.Io, mgr: *agent_runner.JobManager, job_id: []const u8, req: *std.http.Server.Request) !void {
    var sbuf: [4096]u8 = undefined;
    const headers = [_]std.http.Header{
        .{ .name = "content-type", .value = "text/event-stream" },
        .{ .name = "cache-control", .value = "no-cache" },
        .{ .name = "access-control-allow-origin", .value = "*" },
    };
    var bw = try req.respondStreaming(&sbuf, .{
        .respond_options = .{ .status = .ok, .extra_headers = &headers },
    });

    var ticks: usize = 0;
    while (ticks < 120) : (ticks += 1) {
        const json = (try mgr.getJobJsonAlloc(gpa, job_id)) orelse {
            bw.writer.writeAll("event: error\ndata: {\"message\":\"Job not found\"}\n\n") catch {};
            http_server.flushStream(&bw) catch {};
            break;
        };
        defer gpa.free(json);

        bw.writer.print("event: update\ndata: {s}\n\n", .{json}) catch break;
        http_server.flushStream(&bw) catch break;

        if (std.mem.indexOf(u8, json, "\"status\":\"completed\"") != null or
            std.mem.indexOf(u8, json, "\"status\":\"failed\"") != null or
            std.mem.indexOf(u8, json, "\"status\":\"cancelled\"") != null)
        {
            break;
        }
        try io.sleep(std.Io.Duration.fromMilliseconds(1000), .awake);
    }
    bw.end() catch {};
}
