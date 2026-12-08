const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const json_util = @import("../../core/json_util.zig");
const course_svc = @import("../courses/service.zig");
const plugin_reg = @import("../plugins/registry.zig");
const runner_svc = @import("../runner/service.zig");
const ws_svc = @import("../workspaces/service.zig");
const book_ingest = @import("../pipeline/book_ingest.zig");
const ledger_mod = @import("../pipeline/ledger.zig");
const style_mod = @import("../authoring/style.zig");
const authoring_state = @import("../authoring/state.zig");
const authoring_courses = @import("../authoring/courses.zig");
const parser = @import("../courses/parser.zig");
const plugin_check = @import("../authoring/plugin_check.zig");
const limitations = @import("../limitations/store.zig");
const deps_lint = @import("../deps/lint.zig");
const deps_service = @import("../deps/service.zig");

pub fn runStdioServer(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig) !void {
    const stdin_file = std.Io.File.stdin();
    const stdout_file = std.Io.File.stdout();

    var in_buf: [65536]u8 = undefined;
    var reader = stdin_file.reader(io, &in_buf);

    while (true) {
        const line_opt = reader.interface.takeDelimiter('\n') catch |err| switch (err) {
            error.StreamTooLong => {
                try writeRpcError(gpa, io, stdout_file, null, -32600, "Line too long");
                continue;
            },
            else => break,
        };
        const raw_line = line_opt orelse break;
        const line = std.mem.trim(u8, raw_line, " \r\t");
        if (line.len == 0) continue;

        var parsed = std.json.parseFromSlice(std.json.Value, gpa, line, .{}) catch {
            try writeRpcError(gpa, io, stdout_file, null, -32700, "Parse error");
            continue;
        };
        defer parsed.deinit();

        const root = parsed.value;
        if (root != .object) continue;

        const id_val = root.object.get("id");
        const method = json_util.getObjString(root, "method") orelse continue;

        // Notifications have no id -> no response required
        if (id_val == null or std.mem.eql(u8, method, "notifications/initialized")) {
            continue;
        }

        if (std.mem.eql(u8, method, "initialize")) {
            const result_json =
                \\{"protocolVersion":"2024-11-05","capabilities":{"tools":{}},"serverInfo":{"name":"b2course-mcp","version":"0.1.0"}}
            ;
            try writeRpcResult(gpa, io, stdout_file, id_val.?, result_json);
        } else if (std.mem.eql(u8, method, "ping")) {
            try writeRpcResult(gpa, io, stdout_file, id_val.?, "{}");
        } else if (std.mem.eql(u8, method, "tools/list")) {
            try writeRpcResult(gpa, io, stdout_file, id_val.?, toolsListJson());
        } else if (std.mem.eql(u8, method, "tools/call")) {
            const params = root.object.get("params") orelse std.json.Value{ .object = .empty };
            const tool_name = json_util.getObjString(params, "name") orelse "";
            const args = params.object.get("arguments") orelse std.json.Value{ .object = .empty };

            const text_result = handleToolCall(gpa, io, cfg, tool_name, args) catch |err| blk: {
                const emsg = try std.fmt.allocPrint(gpa, "Tool error ({s}): {s}", .{ tool_name, @errorName(err) });
                defer gpa.free(emsg);
                var err_aw: std.Io.Writer.Allocating = .init(gpa);
                errdefer err_aw.deinit();
                try err_aw.writer.writeAll("{\"isError\":true,\"content\":[{\"type\":\"text\",\"text\":");
                try json_util.writeJsonString(&err_aw.writer, emsg);
                try err_aw.writer.writeAll("}]}");
                break :blk try err_aw.toOwnedSlice();
            };
            defer gpa.free(text_result);
            try writeRpcResult(gpa, io, stdout_file, id_val.?, text_result);
        } else {
            try writeRpcError(gpa, io, stdout_file, id_val.?, -32601, "Method not found");
        }
    }
}

fn handleToolCall(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    tool_name: []const u8,
    args: std.json.Value,
) ![]u8 {
    if (std.mem.eql(u8, tool_name, "ingest_book")) {
        const source_path = json_util.getObjString(args, "source_path") orelse return error.MissingSourcePath;
        const book_id = json_util.getObjString(args, "book_id") orelse return error.MissingBookId;
        const max_pages: usize = @intCast(@max(2, json_util.getObjInt(args, "max_pages_per_slice") orelse 10));
        var idx = try book_ingest.ingestBook(gpa, io, cfg.sources_dir, source_path, book_id, max_pages);
        defer idx.deinit(gpa);
        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();
        try idx.writeJson(&aw.writer);
        return wrapToolText(gpa, aw.writer.buffered());
    } else if (std.mem.eql(u8, tool_name, "list_slices")) {
        const book_id = json_util.getObjString(args, "book_id") orelse return error.MissingBookId;
        var idx = try book_ingest.loadBookIndex(gpa, io, cfg.sources_dir, book_id);
        defer idx.deinit(gpa);
        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();
        try idx.writeJson(&aw.writer);
        return wrapToolText(gpa, aw.writer.buffered());
    } else if (std.mem.eql(u8, tool_name, "get_ledger")) {
        const course_id = json_util.getObjString(args, "course_id") orelse return error.MissingCourseId;
        var led = try ledger_mod.CourseLedger.loadOrInit(gpa, io, cfg.courses_dir, course_id);
        defer led.deinit(gpa);
        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();
        try led.writeJson(&aw.writer);
        return wrapToolText(gpa, aw.writer.buffered());
    } else if (std.mem.eql(u8, tool_name, "list_plugins")) {
        var reg = try plugin_reg.PluginRegistry.load(gpa, io, cfg.plugins_dir);
        defer reg.deinit(gpa);
        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();
        try aw.writer.writeAll("{\"plugins\":[");
        for (reg.plugins, 0..) |p, i| {
            if (i > 0) try aw.writer.writeByte(',');
            try p.writeSummaryJson(&aw.writer);
        }
        try aw.writer.writeAll("]}");
        return wrapToolText(gpa, aw.writer.buffered());
    } else if (std.mem.eql(u8, tool_name, "get_next_slice")) {
        const book_id = json_util.getObjString(args, "book_id") orelse return error.MissingBookId;
        const course_id = json_util.getObjString(args, "course_id") orelse return error.MissingCourseId;
        const target_slice_id = json_util.getObjString(args, "slice_id");
        const target_chapter_id = json_util.getObjString(args, "chapter_id");

        var idx = try book_ingest.loadBookIndex(gpa, io, cfg.sources_dir, book_id);
        defer idx.deinit(gpa);

        var led = try ledger_mod.CourseLedger.loadOrInit(gpa, io, cfg.courses_dir, course_id);
        defer led.deinit(gpa);

        var chosen: ?book_ingest.SliceEntry = null;
        for (idx.slices) |s| {
            if (target_slice_id) |ts| {
                if (std.mem.eql(u8, s.slice_id, ts)) {
                    chosen = s;
                    break;
                }
            } else if (target_chapter_id) |tc| {
                if (std.mem.eql(u8, s.chapter_id, tc)) {
                    chosen = s;
                    break;
                }
            } else {
                // Pick first slice whose chapter isn't summarized in ledger yet
                var done = false;
                for (led.chapter_summaries) |cs| {
                    if (std.mem.eql(u8, cs.chapter_id, s.chapter_id)) {
                        done = true;
                        break;
                    }
                }
                if (!done) {
                    chosen = s;
                    break;
                }
            }
        }
        const slice = chosen orelse return wrapToolText(gpa, "{\"status\":\"all_chapters_completed\"}");

        const slice_abs = try std.fs.path.join(gpa, &.{ cfg.sources_dir, book_id, slice.file_path });
        defer gpa.free(slice_abs);
        const slice_text = try std.Io.Dir.cwd().readFileAlloc(io, slice_abs, gpa, .limited(4 * 1024 * 1024));
        defer gpa.free(slice_text);

        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();
        const w = &aw.writer;
        try w.writeAll("{\"slice\":");
        try slice.writeJson(w);
        try w.writeAll(",\"ledger\":");
        try led.writeJson(w);
        try writeStyleAndHooks(gpa, io, cfg, course_id, w);
        try w.writeAll(",\"slice_text\":");
        try json_util.writeJsonString(w, slice_text);
        try w.writeByte('}');

        return wrapToolText(gpa, aw.writer.buffered());
    } else if (std.mem.eql(u8, tool_name, "set_course_kind")) {
        const course_id = json_util.getObjString(args, "course_id") orelse return error.MissingCourseId;
        const kind_id = json_util.getObjString(args, "kind_id") orelse return error.MissingKindId;
        authoring_courses.applyKind(gpa, io, cfg.courses_dir, cfg.plugins_dir, course_id, kind_id) catch |err| {
            const msg = try std.fmt.allocPrint(gpa, "{{\"ok\":false,\"error\":\"{s}. kind_id must be an installed plugin with a kit section (see available_kinds in get_authoring_brief) or 'reading'.\"}}", .{@errorName(err)});
            defer gpa.free(msg);
            return wrapToolText(gpa, msg);
        };
        return wrapToolText(gpa, "{\"ok\":true}");
    } else if (std.mem.eql(u8, tool_name, "report_limitation")) {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const g = struct {
            fn f(v: std.json.Value, k: []const u8) []const u8 {
                return json_util.getObjString(v, k) orelse "";
            }
        }.f;
        var ctx: std.Io.Writer.Allocating = .init(a);
        if (g(args, "course_id").len > 0) try ctx.writer.print("course {s}", .{g(args, "course_id")});
        if (g(args, "plugin_id").len > 0) try ctx.writer.print("{s}plugin {s}", .{ if (ctx.writer.buffered().len > 0) ", " else "", g(args, "plugin_id") });
        const source = if (g(args, "agent").len > 0) try std.fmt.allocPrint(a, "agent:{s}", .{g(args, "agent")}) else "agent";
        const id = limitations.report(a, io, cfg.data_dir, .{
            .source = source,
            .area = g(args, "area"),
            .summary = g(args, "summary"),
            .details = g(args, "details"),
            .workaround = g(args, "workaround"),
            .context = ctx.writer.buffered(),
        }, true) catch |err| switch (err) {
            error.MissingSummary => return wrapToolText(gpa, "{\"ok\":false,\"error\":\"summary is required\"}"),
            else => return err,
        };
        const out = try std.fmt.allocPrint(a, "{{\"ok\":true,\"id\":\"{s}\",\"note\":\"Recorded. The owner sees it under Plugins → Reported limitations. Mention it in your summary too.\"}}", .{id});
        return wrapToolText(gpa, out);
    } else if (std.mem.eql(u8, tool_name, "get_plugin_guide")) {
        const json = try plugin_check.guideJsonAlloc(gpa, io, cfg.plugins_dir);
        defer gpa.free(json);
        return wrapToolText(gpa, json);
    } else if (std.mem.eql(u8, tool_name, "validate_plugin")) {
        const plugin_id = json_util.getObjString(args, "plugin_id") orelse return error.MissingPluginId;
        if (!course_svc.isSafeId(plugin_id)) return error.InvalidId;
        const json = try plugin_check.validateJsonAlloc(gpa, io, cfg.plugins_dir, cfg.data_dir, plugin_id);
        defer gpa.free(json);
        return wrapToolText(gpa, json);
    } else if (std.mem.eql(u8, tool_name, "get_authoring_brief")) {
        const course_id = json_util.getObjString(args, "course_id") orelse return error.MissingCourseId;
        const chapter_id = json_util.getObjString(args, "chapter_id") orelse "";
        const json = try authoringBriefAlloc(gpa, io, cfg, course_id, chapter_id);
        defer gpa.free(json);
        return wrapToolText(gpa, json);
    } else if (std.mem.eql(u8, tool_name, "get_source_chapter")) {
        const book_id = json_util.getObjString(args, "book_id") orelse return error.MissingBookId;
        const course_id = json_util.getObjString(args, "course_id") orelse return error.MissingCourseId;
        const chapter_id = json_util.getObjString(args, "chapter_id") orelse return error.MissingChapterId;
        const json = try sourceChapterAlloc(gpa, io, cfg, book_id, course_id, chapter_id);
        defer gpa.free(json);
        return wrapToolText(gpa, json);
    } else if (std.mem.eql(u8, tool_name, "get_chapter")) {
        const course_id = json_util.getObjString(args, "course_id") orelse return error.MissingCourseId;
        const chapter_id = json_util.getObjString(args, "chapter_id") orelse return error.MissingChapterId;
        const step_id = json_util.getObjString(args, "step_id") orelse "";
        const json = try chapterOutlineAlloc(gpa, io, cfg, course_id, chapter_id, step_id);
        defer gpa.free(json);
        return wrapToolText(gpa, json);
    } else if (std.mem.eql(u8, tool_name, "scaffold_exercise")) {
        const json = try scaffoldExerciseAlloc(gpa, io, cfg, args);
        defer gpa.free(json);
        return wrapToolText(gpa, json);
    } else if (std.mem.eql(u8, tool_name, "get_review_comments")) {
        const course_id = json_util.getObjString(args, "course_id") orelse return error.MissingCourseId;
        const chapter_id = json_util.getObjString(args, "chapter_id") orelse "";
        var st = try authoring_state.State.load(gpa, io, cfg.data_dir, course_id);
        defer st.deinit();
        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();
        try aw.writer.writeAll("{\"comments\":");
        try st.writeComments(&aw.writer, chapter_id, true);
        try aw.writer.writeByte('}');
        return wrapToolText(gpa, aw.writer.buffered());
    } else if (std.mem.eql(u8, tool_name, "resolve_comment")) {
        const course_id = json_util.getObjString(args, "course_id") orelse return error.MissingCourseId;
        const comment_id = json_util.getObjString(args, "comment_id") orelse return error.MissingCommentId;
        const note = json_util.getObjString(args, "note") orelse "";
        var st = try authoring_state.State.load(gpa, io, cfg.data_dir, course_id);
        defer st.deinit();
        const ok = st.setStatus(comment_id, "resolved", note);
        if (ok) try st.save(gpa, io, cfg.data_dir, course_id);
        return wrapToolText(gpa, if (ok) "{\"resolved\":true}" else "{\"resolved\":false,\"error\":\"comment not found\"}");
    } else if (std.mem.eql(u8, tool_name, "validate_and_test_unit")) {
        const course_id = json_util.getObjString(args, "course_id") orelse return error.MissingCourseId;
        const chapter_id = json_util.getObjString(args, "chapter_id") orelse return error.MissingChapterId;
        const json = try runValidationAndTestsAlloc(gpa, io, cfg, course_id, chapter_id);
        defer gpa.free(json);
        return wrapToolText(gpa, json);
    } else if (std.mem.eql(u8, tool_name, "commit_unit")) {
        const course_id = json_util.getObjString(args, "course_id") orelse return error.MissingCourseId;
        const chapter_id = json_util.getObjString(args, "chapter_id") orelse return error.MissingChapterId;
        const patch = args.object.get("ledger_patch") orelse return error.MissingLedgerPatch;

        const val_json = try runValidationAndTestsAlloc(gpa, io, cfg, course_id, chapter_id);
        defer gpa.free(val_json);
        if (std.mem.indexOf(u8, val_json, "\"ok\":true") == null) {
            return wrapToolText(gpa, val_json);
        }
        try ledger_mod.applyPatch(gpa, io, cfg.courses_dir, course_id, chapter_id, patch);
        const ch_title = json_util.getObjString(args, "chapter_title") orelse json_util.getObjString(patch, "chapter_title") orelse "";
        authoring_courses.ensureChapterRegistered(gpa, io, cfg.courses_dir, course_id, chapter_id, ch_title) catch {};
        return wrapToolText(gpa, "{\"committed\":true,\"validation_passed\":true}");
    }
    return error.UnknownTool;
}

fn isResultPassed(gpa: Allocator, json_str: []const u8) bool {
    var p = std.json.parseFromSlice(std.json.Value, gpa, json_str, .{}) catch return false;
    defer p.deinit();
    return json_util.getObjBool(p.value, "passed") orelse false;
}

pub fn runValidationAndTestsAlloc(
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    course_id: []const u8,
    chapter_id: []const u8,
) ![]u8 {
    var report = try course_svc.validateChapter(gpa, io, cfg.courses_dir, cfg.plugins_dir, course_id, chapter_id);
    defer report.deinit(gpa);

    var detail_opt: ?course_svc.ChapterDetail = course_svc.getChapterDetail(gpa, io, cfg.courses_dir, course_id, chapter_id) catch null;
    defer if (detail_opt) |*d| d.deinit(gpa);

    var all_tests_ok = report.ok;

    // The course runner decides whether a starter must fail its tests.
    var require_starter_fail = true;
    if (course_svc.resolveCourseRunnerAlloc(gpa, io, cfg.courses_dir, cfg.plugins_dir, course_id) catch null) |rid| {
        defer gpa.free(rid);
        var reg = try plugin_reg.PluginRegistry.load(gpa, io, cfg.plugins_dir);
        defer reg.deinit(gpa);
        if (reg.findById(rid)) |pl| if (pl.runner) |r| {
            require_starter_fail = !std.mem.eql(u8, r.verification, "solution-passes");
        };
    }
    var issues_aw: std.Io.Writer.Allocating = .init(gpa);
    defer issues_aw.deinit();
    const iw = &issues_aw.writer;
    var first_issue = true;
    for (report.errors) |e| try writeIssue(iw, &first_issue, "error", stepIdFromMessage(e), "", e);
    for (report.warnings) |wr| try writeIssue(iw, &first_issue, "warning", stepIdFromMessage(wr), "", wr);

    // course.json requires / setup, checked for every platform (nothing is downloaded).
    {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const cj = try std.fs.path.join(a, &.{ cfg.courses_dir, course_id, "course.json" });
        if (std.Io.Dir.cwd().readFileAlloc(io, cj, a, .limited(4 * 1024 * 1024))) |raw| {
            if (std.json.parseFromSliceLeaky(std.json.Value, a, raw, .{})) |root| {
                for (try deps_lint.check(a, root, "course", true)) |i| {
                    const msg = try std.fmt.allocPrint(a, "course.json requires: {s}", .{i.text});
                    try writeIssue(iw, &first_issue, @tagName(i.severity), "", "", msg);
                    if (i.severity == .@"error") all_tests_ok = false;
                }
            } else |_| {}
        } else |_| {}
    }

    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;

    var ex_results_aw: std.Io.Writer.Allocating = .init(gpa);
    defer ex_results_aw.deinit();
    const ew = &ex_results_aw.writer;
    try ew.writeByte('[');
    var first_ex = true;

    if (detail_opt) |detail| {
        for (detail.exercises) |ex| {
            const parts: ws_svc.WorkspaceParts = .{
                .course_id = course_id,
                .chapter_id = chapter_id,
                .exercise_id = ex.id,
            };
            const ex_dir = try ws_svc.getExerciseDir(gpa, cfg.courses_dir, parts);
            defer gpa.free(ex_dir);
            const sol_dir = try std.fs.path.join(gpa, &.{ ex_dir, "solution" });
            defer gpa.free(sol_dir);
            const starter_dir = try std.fs.path.join(gpa, &.{ ex_dir, "starter" });
            defer gpa.free(starter_dir);

            const profiles: []const []const u8 = if (ex.profiles.len > 0) ex.profiles else &.{ex.default_profile};
            for (profiles) |prof| {
                const sol_res = try runner_svc.executeDirectory(gpa, io, cfg.courses_dir, cfg.plugins_dir, cfg.data_dir, parts, sol_dir, .{
                    .mode = "test",
                    .profile = prof,
                });
                defer gpa.free(sol_res);
                const sol_passed = isResultPassed(gpa, sol_res);

                const st_res = try runner_svc.executeDirectory(gpa, io, cfg.courses_dir, cfg.plugins_dir, cfg.data_dir, parts, starter_dir, .{
                    .mode = "test",
                    .profile = prof,
                });
                defer gpa.free(st_res);
                const st_passed = isResultPassed(gpa, st_res);

                // Solution MUST pass; starter MUST NOT already pass (unless the runner says otherwise)
                const prof_ok = sol_passed and (!require_starter_fail or !st_passed);
                if (!prof_ok) all_tests_ok = false;
                if (!sol_passed) {
                    const msg = try std.fmt.allocPrint(gpa, "Exercise {s} [{s}]: solution/ does not pass tests/", .{ ex.id, prof });
                    defer gpa.free(msg);
                    try writeIssue(iw, &first_issue, "error", "", ex.id, msg);
                } else if (require_starter_fail and st_passed) {
                    const msg = try std.fmt.allocPrint(gpa, "Exercise {s} [{s}]: starter/ already passes tests/ — leave the learner something to implement", .{ ex.id, prof });
                    defer gpa.free(msg);
                    try writeIssue(iw, &first_issue, "error", "", ex.id, msg);
                }

                if (!first_ex) try ew.writeByte(',');
                first_ex = false;
                try ew.writeAll("{\"exercise_id\":");
                try json_util.writeJsonString(ew, ex.id);
                try ew.writeAll(",\"profile\":");
                try json_util.writeJsonString(ew, prof);
                try ew.print(",\"solution_passed\":{s},\"starter_passed\":{s},\"ok\":{s},\"solution_result\":{s}}}", .{
                    if (sol_passed) "true" else "false",
                    if (st_passed) "true" else "false",
                    if (prof_ok) "true" else "false",
                    sol_res,
                });
            }
        }
    }
    try ew.writeByte(']');

    try w.print("{{\"ok\":{s},\"errors\":[", .{if (all_tests_ok) "true" else "false"});
    for (report.errors, 0..) |e, i| {
        if (i > 0) try w.writeByte(',');
        try json_util.writeJsonString(w, e);
    }
    try w.writeAll("],\"warnings\":[");
    for (report.warnings, 0..) |wr, i| {
        if (i > 0) try w.writeByte(',');
        try json_util.writeJsonString(w, wr);
    }
    try w.writeAll("],\"issues\":[");
    try w.writeAll(issues_aw.writer.buffered());
    try w.writeAll("],\"exercise_checks\":");
    try w.writeAll(ex_results_aw.writer.buffered());
    try w.writeByte('}');

    return aw.toOwnedSlice();
}

fn wrapToolText(gpa: Allocator, text: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    try aw.writer.writeAll("{\"content\":[{\"type\":\"text\",\"text\":");
    try json_util.writeJsonString(&aw.writer, text);
    try aw.writer.writeAll("}]}");
    return aw.toOwnedSlice();
}

fn writeRpcResult(gpa: Allocator, io: std.Io, out_file: std.Io.File, id_val: std.json.Value, result_raw_json: []const u8) !void {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"jsonrpc\":\"2.0\",\"id\":");
    var jw: std.json.Stringify = .{ .writer = w };
    try jw.write(id_val);
    try w.writeAll(",\"result\":");
    // MCP stdio framing is one JSON message per line. `result_raw_json` is valid JSON, so any raw
    // newline in it can only be insignificant whitespace; flatten it to keep the frame on one line.
    for (result_raw_json) |c| try w.writeByte(if (c == '\n' or c == '\r') ' ' else c);
    try w.writeAll("}\n");
    try out_file.writeStreamingAll(io, aw.writer.buffered());
}

fn writeRpcError(gpa: Allocator, io: std.Io, out_file: std.Io.File, id_val_opt: ?std.json.Value, code: i32, msg: []const u8) !void {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"jsonrpc\":\"2.0\",\"id\":");
    if (id_val_opt) |id_val| {
        var jw: std.json.Stringify = .{ .writer = w };
        try jw.write(id_val);
    } else {
        try w.writeAll("null");
    }
    try w.print(",\"error\":{{\"code\":{d},\"message\":", .{code});
    try json_util.writeJsonString(w, msg);
    try w.writeAll("}}\n");
    try out_file.writeStreamingAll(io, aw.writer.buffered());
}

fn toolsListJson() []const u8 {
    return
        \\{"tools":[
        \\  {"name":"get_authoring_brief","description":"START HERE. One call returns the course's writing style (verbatim by default), format rules, enabled plugin blocks, runner, the tools learners get set up (and problems in course.json requires), ledger, AUTHORING.md and open review comments.","inputSchema":{"type":"object","required":["course_id"],"properties":{"course_id":{"type":"string"},"chapter_id":{"type":"string"}}}},
        \\  {"name":"get_source_chapter","description":"Full text of one book chapter (all sections in order) plus the writing style to apply.","inputSchema":{"type":"object","required":["book_id","course_id","chapter_id"],"properties":{"book_id":{"type":"string"},"course_id":{"type":"string"},"chapter_id":{"type":"string"}}}},
        \\  {"name":"get_chapter","description":"Outline of an existing course chapter (step ids, titles, block kinds), or one step's raw Markdown when step_id is given.","inputSchema":{"type":"object","required":["course_id","chapter_id"],"properties":{"course_id":{"type":"string"},"chapter_id":{"type":"string"},"step_id":{"type":"string"}}}},
        \\  {"name":"scaffold_exercise","description":"Create an exercise folder from the course runner's template (exercise.json, starter/, tests/, solution/). Returns the :::exercise directive to paste.","inputSchema":{"type":"object","required":["course_id","chapter_id","exercise_id"],"properties":{"course_id":{"type":"string"},"chapter_id":{"type":"string"},"exercise_id":{"type":"string"},"title":{"type":"string"},"difficulty":{"type":"string"}}}},
        \\  {"name":"validate_and_test_unit","description":"Validate a chapter and course.json requires/setup, and run every exercise's solution/ and starter/ against tests/. Returns ok, structured issues (with step_id / exercise_id), and per-profile results.","inputSchema":{"type":"object","required":["course_id","chapter_id"],"properties":{"course_id":{"type":"string"},"chapter_id":{"type":"string"}}}},
        \\  {"name":"commit_unit","description":"Validate, then record the chapter in ledger.json (ledger_patch: add_concepts, add_apis, add_running_examples, chapter_summary) and course.json.","inputSchema":{"type":"object","required":["course_id","chapter_id","ledger_patch"],"properties":{"course_id":{"type":"string"},"chapter_id":{"type":"string"},"chapter_title":{"type":"string"},"ledger_patch":{"type":"object"}}}},
        \\  {"name":"get_review_comments","description":"Open review comments from the course owner (anchored to chapter/step).","inputSchema":{"type":"object","required":["course_id"],"properties":{"course_id":{"type":"string"},"chapter_id":{"type":"string"}}}},
        \\  {"name":"resolve_comment","description":"Mark a review comment as addressed, with a one-line note of what you changed.","inputSchema":{"type":"object","required":["course_id","comment_id"],"properties":{"course_id":{"type":"string"},"comment_id":{"type":"string"},"note":{"type":"string"}}}},
        \\  {"name":"set_course_kind","description":"Give a course its kind: an installed plugin with a kit (from available_kinds in get_authoring_brief) or 'reading'. Sets language, runner, plugins, environment and requirements in course.json.","inputSchema":{"type":"object","required":["course_id","kind_id"],"properties":{"course_id":{"type":"string"},"kind_id":{"type":"string"}}}},
        \\  {"name":"get_plugin_guide","description":"What plugins can do (runner, course kind, lesson block, writing style, authoring hook), the plugin.json format, the runner protocol, and the installed plugins to copy from.","inputSchema":{"type":"object","properties":{}}},
        \\  {"name":"validate_plugin","description":"Check a plugin's plugin.json (requires on every platform, self_test) and run its runner on its own templates (playground runs, exercise solution passes, starter fails) in a sandbox.","inputSchema":{"type":"object","required":["plugin_id"],"properties":{"plugin_id":{"type":"string"}}}},
        \\  {"name":"get_ledger","description":"Concepts and APIs taught so far, and chapter summaries.","inputSchema":{"type":"object","required":["course_id"],"properties":{"course_id":{"type":"string"}}}},
        \\  {"name":"report_limitation","description":"Report something B2Course does not support (yet) instead of silently working around it or dropping it: an install method, archive format, platform, lesson/markdown feature, plugin capability or protocol need, sandbox gap, missing tool. It is recorded for the app's developers (deduplicated) and shown to the owner.","inputSchema":{"type":"object","required":["area","summary"],"properties":{"area":{"type":"string","enum":["dependencies","plugins","runner","lesson-format","authoring","platform","app","other"]},"summary":{"type":"string","description":"One line: what is not supported."},"details":{"type":"string","description":"What you were trying to do, what exactly was missing, and an example."},"workaround":{"type":"string","description":"What you did instead, if anything."},"course_id":{"type":"string"},"plugin_id":{"type":"string"},"agent":{"type":"string","enum":["author","plugin","tutor"]}}}},
        \\  {"name":"list_plugins","description":"Installed plugins, block types and runner profiles.","inputSchema":{"type":"object","properties":{}}},
        \\  {"name":"ingest_book","description":"Split a local PDF or Markdown book into indexed section slices (no LLM tokens).","inputSchema":{"type":"object","required":["source_path","book_id"],"properties":{"source_path":{"type":"string"},"book_id":{"type":"string"},"max_pages_per_slice":{"type":"integer"}}}},
        \\  {"name":"list_slices","description":"Chapters and sections of an ingested book.","inputSchema":{"type":"object","required":["book_id"],"properties":{"book_id":{"type":"string"}}}},
        \\  {"name":"get_next_slice","description":"Next unconverted book section (or a given chapter_id/slice_id) with ledger and writing style.","inputSchema":{"type":"object","required":["book_id","course_id"],"properties":{"book_id":{"type":"string"},"course_id":{"type":"string"},"chapter_id":{"type":"string"},"slice_id":{"type":"string"}}}}
        \\]}
    ;
}

// ---------------------------------------------------------------- authoring helpers (MCP v2)

/// Writes `"authoring_mode", "style", "authoring_guidelines", "plugin_hooks"` fields (leading comma).
/// The style comes from the course's plugins: verbatim by default, or a style-override plugin.
fn writeStyleAndHooks(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, course_id: []const u8, w: *std.Io.Writer) !void {
    var reg = try plugin_reg.PluginRegistry.load(gpa, io, cfg.plugins_dir);
    defer reg.deinit(gpa);
    reg.dropDisabled(gpa, io, cfg.data_dir);
    const cdir = try std.fs.path.join(gpa, &.{ cfg.courses_dir, course_id });
    defer gpa.free(cdir);
    var cs_opt: ?@import("../courses/model.zig").CourseSummary = course_svc.loadCourseSummary(gpa, io, cdir) catch null;
    defer if (cs_opt) |*cs| cs.deinit(gpa);
    const enabled: []const []const u8 = if (cs_opt) |cs| cs.plugins else &.{};
    const style = style_mod.resolve(reg, enabled);

    try w.writeAll(",\"authoring_mode\":");
    try json_util.writeJsonString(w, style.mode);
    try w.writeAll(",\"style\":");
    try style_mod.writeJsonOpts(style, w, false);
    const guidelines = try std.mem.concat(gpa, u8, &.{ style.instructions, "\n\n", style_mod.FORMAT_RULES });
    defer gpa.free(guidelines);
    try w.writeAll(",\"authoring_guidelines\":");
    try json_util.writeJsonString(w, guidelines);

    // Other plugins' authoring hooks (the style plugin's prompt is already in the guidelines).
    var hooks: std.Io.Writer.Allocating = .init(gpa);
    defer hooks.deinit();
    for (enabled) |id| {
        if (std.mem.eql(u8, id, style.plugin_id)) continue;
        const p = reg.findById(id) orelse continue;
        if (p.authoring_prompt) |ap| try hooks.writer.print("[{s}] {s}\n", .{ p.id, ap });
    }
    try w.writeAll(",\"plugin_hooks\":");
    try json_util.writeJsonString(w, hooks.writer.buffered());
}

/// One call with everything an authoring agent needs: style, rules, course facts, plugin block
/// schemas, runner, ledger, AUTHORING.md, and open review comments for the chapter.
fn authoringBriefAlloc(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, course_id: []const u8, chapter_id: []const u8) ![]u8 {
    const cdir = try std.fs.path.join(gpa, &.{ cfg.courses_dir, course_id });
    defer gpa.free(cdir);
    var cs = try course_svc.loadCourseSummary(gpa, io, cdir);
    defer cs.deinit(gpa);
    var reg = try plugin_reg.PluginRegistry.load(gpa, io, cfg.plugins_dir);
    defer reg.deinit(gpa);
    reg.dropDisabled(gpa, io, cfg.data_dir);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"course\":");
    try cs.writeJson(w);
    try writeStyleAndHooks(gpa, io, cfg, course_id, w);

    // Course kind: decided by the agent when empty (reuse an available kind or build a plugin).
    const kind = blk: {
        const cj = try std.fs.path.join(gpa, &.{ cdir, "course.json" });
        defer gpa.free(cj);
        const raw = std.Io.Dir.cwd().readFileAlloc(io, cj, gpa, .limited(4 * 1024 * 1024)) catch break :blk try gpa.dupe(u8, "");
        defer gpa.free(raw);
        var p = std.json.parseFromSlice(std.json.Value, gpa, raw, .{}) catch break :blk try gpa.dupe(u8, "");
        defer p.deinit();
        break :blk try gpa.dupe(u8, json_util.getObjString(p.value, "kit") orelse "");
    };
    defer gpa.free(kind);
    try w.writeAll(",\"course_kind\":");
    try json_util.writeJsonString(w, kind);
    try w.writeAll(",\"available_kinds\":");
    try authoring_courses.writeAvailableKinds(gpa, io, cfg.plugins_dir, cfg.data_dir, w);
    try w.writeAll(",\"plugins_folder\":");
    try json_util.writeJsonString(w, cfg.plugins_dir);
    if (kind.len == 0) {
        try w.writeAll(",\"next_step\":\"This course has no kind yet. Look at the source (list_slices / get_source_chapter) and decide what learners will practice. If one of available_kinds fits, call set_course_kind with it. If none fits (e.g. a language or tool without a runner), build a plugin in plugins_folder with get_plugin_guide, check it with validate_plugin, then call set_course_kind with its id. Prefer reuse; build only when needed.\"");
    }

    try w.writeAll(",\"plugins\":[");
    var first = true;
    for (cs.plugins) |id| {
        const p = reg.findById(id) orelse continue;
        if (!first) try w.writeByte(',');
        first = false;
        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, p.id);
        try w.writeAll(",\"capabilities\":[");
        for (p.capabilities, 0..) |c, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, c);
        }
        try w.writeAll("],\"blocks\":[");
        for (p.blocks, 0..) |b, i| {
            if (i > 0) try w.writeByte(',');
            try w.writeAll("{\"directive\":");
            const d = try std.fmt.allocPrint(gpa, ":::plugin:{s}:{s}{{id=\"...\"}}", .{ p.id, b.type });
            defer gpa.free(d);
            try json_util.writeJsonString(w, d);
            try w.writeAll(",\"required_fields\":[");
            for (b.required_fields, 0..) |f, j| {
                if (j > 0) try w.writeByte(',');
                try json_util.writeJsonString(w, f);
            }
            try w.writeAll("]}");
        }
        try w.writeByte(']');
        if (p.runner) |r| {
            try w.writeAll(",\"runner\":{\"language\":");
            try json_util.writeJsonString(w, r.language);
            try w.writeAll(",\"profiles\":[");
            for (r.profiles, 0..) |pf, i| {
                if (i > 0) try w.writeByte(',');
                try json_util.writeJsonString(w, pf);
            }
            try w.writeAll("],\"verification\":");
            try json_util.writeJsonString(w, r.verification);
            try w.writeAll(",\"exercise_layout\":\"exercise.json + starter/ (fails tests) + tests/ + solution/ (passes tests); use scaffold_exercise to start one\"}");
        }
        try w.writeByte('}');
    }
    try w.writeByte(']');

    // Tools the course gets set up with (its plugins' and its own), and problems in its declarations.
    {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        try w.writeAll(",\"dependencies\":{\"tools\":[");
        if (deps_service.courseRequirements(a, io, cfg, course_id)) |cr| {
            for (cr.items, 0..) |r, i| {
                if (i > 0) try w.writeByte(',');
                try w.writeAll("{\"id\":");
                try json_util.writeJsonString(w, r.id);
                try w.writeAll(",\"version\":");
                try json_util.writeJsonString(w, if (r.tool) |t| t.version else r.version);
                try w.print(",\"manual\":{},\"needed_by\":[", .{r.isManual()});
                for (r.needed_by.items, 0..) |n, j| {
                    if (j > 0) try w.writeByte(',');
                    try json_util.writeJsonString(w, n);
                }
                try w.writeAll("]}");
            }
        } else |_| {}
        try w.writeAll("],\"issues\":");
        const cj = try std.fs.path.join(a, &.{ cdir, "course.json" });
        const issues: []const deps_lint.Issue = blk: {
            const raw = std.Io.Dir.cwd().readFileAlloc(io, cj, a, .limited(4 * 1024 * 1024)) catch break :blk &.{};
            const root = std.json.parseFromSliceLeaky(std.json.Value, a, raw, .{}) catch break :blk &.{};
            break :blk try deps_lint.check(a, root, "course", true);
        };
        try deps_lint.writeJson(w, issues);
        try w.writeAll(",\"how\":\"Learners set a course up with one click: every tool is a portable build from the B2Course catalog, installed privately. The plugins' tools come automatically; add to course.json \\\"requires\\\" only what this course needs beyond them, as catalog ids (\\\"ffmpeg\\\", \\\"blender@4.5\\\"). get_plugin_guide lists the catalog and how to define a tool it lacks. Course \\\"setup\\\" commands (e.g. [\\\"uv\\\",\\\"sync\\\",\\\"--frozen\\\"]) run once after the tools, with only those tools. Never tell learners to install software themselves, except installer-only software declared as manual. validate_and_test_unit reports problems here too.\"}");
    }

    const guide_path = try std.fs.path.join(gpa, &.{ cdir, "AUTHORING.md" });
    defer gpa.free(guide_path);
    const guide = std.Io.Dir.cwd().readFileAlloc(io, guide_path, gpa, .limited(256 * 1024)) catch try gpa.dupe(u8, "");
    defer gpa.free(guide);
    try w.writeAll(",\"authoring_guide\":");
    try json_util.writeJsonString(w, guide[0..@min(guide.len, 12000)]);

    var led = try ledger_mod.CourseLedger.loadOrInit(gpa, io, cfg.courses_dir, course_id);
    defer led.deinit(gpa);
    try w.writeAll(",\"ledger\":");
    try led.writeJson(w);

    var st = try authoring_state.State.load(gpa, io, cfg.data_dir, course_id);
    defer st.deinit();
    try w.writeAll(",\"open_comments\":");
    try st.writeComments(w, chapter_id, true);
    try w.writeAll(",\"workflow\":\"1) get_source_chapter for the book text (or get_chapter to revise). 2) Write chapters/<chapter-id>/lesson.md and exercises. 3) validate_and_test_unit and fix every issue. 4) commit_unit with a ledger_patch. 5) resolve_comment for each review comment you addressed.\"}");
    return aw.toOwnedSlice();
}

/// Whole book chapter in one call (all slices, in order) plus style — fewer round-trips than slices.
fn sourceChapterAlloc(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, book_id: []const u8, course_id: []const u8, chapter_id: []const u8) ![]u8 {
    var idx = try book_ingest.loadBookIndex(gpa, io, cfg.sources_dir, book_id);
    defer idx.deinit(gpa);
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"book_id\":");
    try json_util.writeJsonString(w, book_id);
    try w.writeAll(",\"chapter_id\":");
    try json_util.writeJsonString(w, chapter_id);
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    var title: []const u8 = "";
    var words: usize = 0;
    var sections: usize = 0;
    for (idx.slices) |sl| {
        if (!std.mem.eql(u8, sl.chapter_id, chapter_id)) continue;
        if (title.len == 0) title = sl.chapter_title;
        const p = try std.fs.path.join(gpa, &.{ cfg.sources_dir, book_id, sl.file_path });
        defer gpa.free(p);
        const t = std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(4 * 1024 * 1024)) catch continue;
        defer gpa.free(t);
        try text.writer.print("\n\n===== SECTION: {s} (pages {d}-{d}) =====\n\n", .{ sl.section_title, sl.start_page, sl.end_page });
        try text.writer.writeAll(t);
        words += sl.word_count;
        sections += 1;
    }
    if (sections == 0) return error.ChapterNotInBook;
    try w.writeAll(",\"chapter_title\":");
    try json_util.writeJsonString(w, title);
    try w.print(",\"sections\":{d},\"word_count\":{d}", .{ sections, words });
    try writeStyleAndHooks(gpa, io, cfg, course_id, w);
    var led = try ledger_mod.CourseLedger.loadOrInit(gpa, io, cfg.courses_dir, course_id);
    defer led.deinit(gpa);
    try w.writeAll(",\"ledger\":");
    try led.writeJson(w);
    try w.writeAll(",\"source_text\":");
    try json_util.writeJsonString(w, text.writer.buffered());
    try w.writeByte('}');
    return aw.toOwnedSlice();
}

/// Compact outline of a chapter (step ids, titles, block kinds) or one step's raw Markdown.
fn chapterOutlineAlloc(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, course_id: []const u8, chapter_id: []const u8, step_id: []const u8) ![]u8 {
    if (!course_svc.isSafeId(course_id) or !course_svc.isSafeId(chapter_id)) return error.InvalidId;
    const lp = try std.fs.path.join(gpa, &.{ cfg.courses_dir, course_id, "chapters", chapter_id, "lesson.md" });
    defer gpa.free(lp);
    const raw = std.Io.Dir.cwd().readFileAlloc(io, lp, gpa, .limited(8 * 1024 * 1024)) catch return gpa.dupe(u8, "{\"exists\":false,\"steps\":[]}");
    defer gpa.free(raw);
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;
    if (step_id.len > 0) {
        // Raw markdown of one step, from its :::step line to the matching :::endstep.
        const needle = try std.fmt.allocPrint(gpa, "id=\"{s}\"", .{step_id});
        defer gpa.free(needle);
        var start: ?usize = null;
        var it = std.mem.splitScalar(u8, raw, '\n');
        var off: usize = 0;
        while (it.next()) |line| : (off += line.len + 1) {
            if (start == null and std.mem.startsWith(u8, line, ":::step{") and std.mem.indexOf(u8, line, needle) != null) start = off;
            if (start != null and std.mem.startsWith(u8, std.mem.trim(u8, line, " \r"), ":::endstep")) {
                try w.writeAll("{\"exists\":true,\"step_markdown\":");
                try json_util.writeJsonString(w, raw[start.?..@min(raw.len, off + line.len)]);
                try w.writeByte('}');
                return aw.toOwnedSlice();
            }
        }
        return error.StepNotFound;
    }
    var parsed = try parser.parseLessonMarkdown(gpa, raw);
    defer parsed.deinit(gpa);
    try w.writeAll("{\"exists\":true,\"steps\":[");
    for (parsed.steps, 0..) |st, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, st.id);
        try w.writeAll(",\"title\":");
        try json_util.writeJsonString(w, st.title);
        try w.writeAll(",\"blocks\":[");
        for (st.blocks, 0..) |b, j| {
            if (j > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, @tagName(b));
        }
        try w.writeAll("]}");
    }
    try w.writeAll("]}");
    return aw.toOwnedSlice();
}

/// Copies the course runner's `templates/exercise/` into a new exercise folder and fills
/// `{{id}}`, `{{title}}`, `{{difficulty}}` placeholders in exercise.json.
fn scaffoldExerciseAlloc(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, args: std.json.Value) ![]u8 {
    const course_id = json_util.getObjString(args, "course_id") orelse return error.MissingCourseId;
    const chapter_id = json_util.getObjString(args, "chapter_id") orelse return error.MissingChapterId;
    const exercise_id = json_util.getObjString(args, "exercise_id") orelse return error.MissingExerciseId;
    const title = json_util.getObjString(args, "title") orelse exercise_id;
    const difficulty = json_util.getObjString(args, "difficulty") orelse "easy";
    if (!course_svc.isSafeId(course_id) or !course_svc.isSafeId(chapter_id) or !course_svc.isSafeId(exercise_id)) return error.InvalidId;

    const runner_id = (try course_svc.resolveCourseRunnerAlloc(gpa, io, cfg.courses_dir, cfg.plugins_dir, course_id)) orelse return error.CourseHasNoRunner;
    defer gpa.free(runner_id);
    var reg = try plugin_reg.PluginRegistry.load(gpa, io, cfg.plugins_dir);
    defer reg.deinit(gpa);
    const plug = reg.findById(runner_id) orelse return error.RunnerPluginNotFound;
    const tpl = try std.fs.path.join(gpa, &.{ plug.dir_path, "templates", "exercise" });
    defer gpa.free(tpl);
    const dst = try std.fs.path.join(gpa, &.{ cfg.courses_dir, course_id, "chapters", chapter_id, "exercises", exercise_id });
    defer gpa.free(dst);
    if (std.Io.Dir.cwd().openDir(io, dst, .{})) |d| {
        var dd = d;
        dd.close(io);
        return error.ExerciseExists;
    } else |_| {}
    ws_svc.copyDirRecursive(gpa, io, tpl, dst) catch return error.RunnerHasNoExerciseTemplate;

    const ej = try std.fs.path.join(gpa, &.{ dst, "exercise.json" });
    defer gpa.free(ej);
    if (std.Io.Dir.cwd().readFileAlloc(io, ej, gpa, .limited(256 * 1024))) |raw| {
        defer gpa.free(raw);
        const r1 = try std.mem.replaceOwned(u8, gpa, raw, "{{id}}", exercise_id);
        defer gpa.free(r1);
        const r2 = try std.mem.replaceOwned(u8, gpa, r1, "{{title}}", title);
        defer gpa.free(r2);
        const r3 = try std.mem.replaceOwned(u8, gpa, r2, "{{difficulty}}", difficulty);
        defer gpa.free(r3);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = ej, .data = r3 });
    } else |_| {}

    const files = try course_svc.collectRelativeFiles(gpa, io, dst);
    defer {
        for (files) |f| gpa.free(f);
        gpa.free(files);
    }
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"created\":");
    const rel = try std.fmt.allocPrint(gpa, "chapters/{s}/exercises/{s}", .{ chapter_id, exercise_id });
    defer gpa.free(rel);
    try json_util.writeJsonString(w, rel);
    try w.writeAll(",\"files\":[");
    for (files, 0..) |f, i| {
        if (i > 0) try w.writeByte(',');
        try json_util.writeJsonString(w, f);
    }
    try w.writeAll("],\"directive\":");
    const dir_line = try std.fmt.allocPrint(gpa, ":::exercise{{id=\"{s}\" difficulty=\"{s}\" path=\"exercises/{s}\"}}\n:::", .{ exercise_id, difficulty, exercise_id });
    defer gpa.free(dir_line);
    try json_util.writeJsonString(w, dir_line);
    try w.writeByte('}');
    return aw.toOwnedSlice();
}

/// Pulls `step 'x'` out of a validation message so the UI and agents can jump to it.
fn stepIdFromMessage(msg: []const u8) []const u8 {
    const key = "Step '";
    const i = std.mem.indexOf(u8, msg, key) orelse return "";
    const rest = msg[i + key.len ..];
    const end = std.mem.indexOfScalar(u8, rest, '\'') orelse return "";
    return rest[0..end];
}

fn writeIssue(w: *std.Io.Writer, first: *bool, severity: []const u8, step_id: []const u8, exercise_id: []const u8, msg: []const u8) !void {
    if (!first.*) try w.writeByte(',');
    first.* = false;
    try w.writeAll("{\"severity\":");
    try json_util.writeJsonString(w, severity);
    try w.writeAll(",\"step_id\":");
    try json_util.writeJsonString(w, step_id);
    try w.writeAll(",\"exercise_id\":");
    try json_util.writeJsonString(w, exercise_id);
    try w.writeAll(",\"message\":");
    try json_util.writeJsonString(w, msg);
    try w.writeByte('}');
}
