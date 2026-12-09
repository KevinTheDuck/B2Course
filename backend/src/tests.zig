const std = @import("std");

comptime {
    _ = @import("core/environ.zig");
    _ = @import("core/json_util.zig");
    _ = @import("core/sqlite.zig");
    _ = @import("core/zip_util.zig");
    _ = @import("core/xz.zig");
    _ = @import("features/courses/parser.zig");
    _ = @import("features/workspaces/service.zig");
    _ = @import("features/agents/providers.zig");
    _ = @import("features/agents/manager.zig");
    _ = @import("features/agents/acp.zig");
    _ = @import("features/pipeline/book_ingest.zig");
    _ = @import("features/authoring/state.zig");
    _ = @import("features/authoring/courses.zig");
    _ = @import("features/progress/activity.zig");
    _ = @import("features/plugins/carry.zig");
    _ = @import("features/deps/spec.zig");
    _ = @import("features/deps/catalog.zig");
    _ = @import("features/deps/cli.zig");
    _ = @import("features/deps/runtime.zig");
    _ = @import("features/deps/install.zig");
    _ = @import("features/deps/service.zig");
    _ = @import("features/deps/handler.zig");
    _ = @import("features/deps/setup.zig");
    _ = @import("features/deps/lint.zig");
    _ = @import("features/ci/cli.zig");
    _ = @import("features/updates/courses.zig");
    _ = @import("features/updates/app.zig");
    _ = @import("features/limitations/store.zig");
    _ = @import("features/limitations/handler.zig");
}

test "workspace id encode and decode roundtrip" {
    const ws = @import("features/workspaces/service.zig");
    const gpa = std.testing.allocator;
    const encoded = try ws.encodeWorkspaceId(gpa, "professional-cpp-6e", "01-crash-course", "ex1-hello");
    defer gpa.free(encoded);
    const parts = try ws.decodeWorkspaceId(encoded);
    try std.testing.expectEqualStrings("professional-cpp-6e", parts.course_id);
    try std.testing.expectEqualStrings("01-crash-course", parts.chapter_id);
    try std.testing.expectEqualStrings("ex1-hello", parts.exercise_id);
}

test "ledger patch deduplicates concepts and updates summary" {
    const ledger_mod = @import("features/pipeline/ledger.zig");
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_courses = "/tmp/b2c_test_ledger_courses";
    std.Io.Dir.cwd().deleteTree(io, tmp_courses) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_courses) catch {};

    const patch1_json =
        \\{"add_concepts":["modules","std::println"],"add_apis":["import std;"],"add_running_examples":["Employee"],"chapter_summary":"Introduces C++23 crash course."}
    ;
    var p1 = try std.json.parseFromSlice(std.json.Value, gpa, patch1_json, .{});
    defer p1.deinit();
    try ledger_mod.applyPatch(gpa, io, tmp_courses, "cpp-test", "01-crash", p1.value);

    const patch2_json =
        \\{"add_concepts":["modules","std::string_view"],"add_apis":["std::format"],"chapter_summary":"Covers strings and string views."}
    ;
    var p2 = try std.json.parseFromSlice(std.json.Value, gpa, patch2_json, .{});
    defer p2.deinit();
    try ledger_mod.applyPatch(gpa, io, tmp_courses, "cpp-test", "02-strings", p2.value);

    var loaded = try ledger_mod.CourseLedger.loadOrInit(gpa, io, tmp_courses, "cpp-test");
    defer loaded.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 3), loaded.concepts_introduced.len);
    try std.testing.expectEqual(@as(usize, 2), loaded.chapter_summaries.len);
}

test "plugin state roundtrip in sqlite" {
    const sqlite = @import("core/sqlite.zig");
    const repo = @import("features/progress/repository.zig");
    const gpa = std.testing.allocator;

    var db = try sqlite.Db.open(":memory:");
    defer db.close();

    const empty = try repo.getPluginStateJson(gpa, &db, "interview-drill", "prefs");
    try std.testing.expect(empty == null);

    try repo.upsertPluginState(&db, "interview-drill", "prefs", "{\"disabled\":[\"cpp-runner\"]}");
    const stored = (try repo.getPluginStateJson(gpa, &db, "interview-drill", "prefs")) orelse return error.TestUnexpectedNull;
    defer gpa.free(stored);
    try std.testing.expectEqualStrings("{\"disabled\":[\"cpp-runner\"]}", stored);
}

test "guessContentType covers static SPA assets" {
    const http_server = @import("core/http_server.zig");
    try std.testing.expectEqualStrings("application/javascript; charset=utf-8", http_server.guessContentType("assets/index.mjs"));
    try std.testing.expectEqualStrings("text/css; charset=utf-8", http_server.guessContentType("assets/style.css"));
    try std.testing.expectEqualStrings("font/woff2", http_server.guessContentType("fonts/outfit.woff2"));
    try std.testing.expectEqualStrings("image/svg+xml", http_server.guessContentType("logo.svg"));
}

test "plugin registry detects authoring-style-override capability only when explicitly enabled" {
    const manifest_mod = @import("features/plugins/manifest.zig");
    const registry_mod = @import("features/plugins/registry.zig");
    const gpa = std.testing.allocator;

    const p1 = manifest_mod.PluginManifest{
        .id = try gpa.dupe(u8, "interview-drill"),
        .name = try gpa.dupe(u8, "Interview Drill"),
        .version = try gpa.dupe(u8, "0.1.0"),
        .description = try gpa.dupe(u8, ""),
        .dir_path = try gpa.dupe(u8, "/tmp/p1"),
        .capabilities = try gpa.dupe([]const u8, &.{ try gpa.dupe(u8, "lesson-block"), try gpa.dupe(u8, "authoring-hook") }),
    };
    const p2 = manifest_mod.PluginManifest{
        .id = try gpa.dupe(u8, "concise-style"),
        .name = try gpa.dupe(u8, "Concise Style"),
        .version = try gpa.dupe(u8, "0.1.0"),
        .description = try gpa.dupe(u8, ""),
        .dir_path = try gpa.dupe(u8, "/tmp/p2"),
        .capabilities = try gpa.dupe([]const u8, &.{ try gpa.dupe(u8, "authoring-hook"), try gpa.dupe(u8, "authoring-style-override") }),
    };

    var reg = registry_mod.PluginRegistry{
        .plugins = try gpa.dupe(manifest_mod.PluginManifest, &.{ p1, p2 }),
    };
    defer reg.deinit(gpa);

    try std.testing.expect(!reg.hasAuthoringStyleOverride(&.{"interview-drill"}));
    try std.testing.expect(reg.hasAuthoringStyleOverride(&.{ "interview-drill", "concise-style" }));
}

test "sandbox virtual workspace provisions and resets without exercise directory" {
    const ws = @import("features/workspaces/service.zig");
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_data = "/tmp/b2c_test_sandbox_data";
    std.Io.Dir.cwd().deleteTree(io, tmp_data) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_data) catch {};

    const parts: ws.WorkspaceParts = .{
        .course_id = "demo-course",
        .chapter_id = "01-intro",
        .exercise_id = "sandbox",
    };

    const ws_dir = try ws.ensureWorkspace(gpa, io, "/nonexistent_courses", "/nonexistent_plugins", tmp_data, parts);
    defer gpa.free(ws_dir);

    // Without a runner plugin the core must not invent language-specific files.
    const files = try ws.listFiles(gpa, io, ws_dir);
    defer {
        for (files) |*f| f.deinit(gpa);
        gpa.free(files);
    }
    try std.testing.expect(files.len == 1);
    try std.testing.expectEqualStrings("README.md", files[0].path);

    const note_path = try std.fs.path.join(gpa, &.{ ws_dir, "README.md" });
    defer gpa.free(note_path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = note_path, .data = "edited\n" });

    const reset_dir = try ws.resetWorkspace(gpa, io, "/nonexistent_courses", "/nonexistent_plugins", tmp_data, parts);
    defer gpa.free(reset_dir);

    const after = try std.Io.Dir.cwd().readFileAlloc(io, note_path, gpa, .limited(64 * 1024));
    defer gpa.free(after);
    try std.testing.expect(std.mem.indexOf(u8, after, "edited") == null);
}

test "validateChapter catches flattened tables, raw escape dumps, and unclosed fences" {
    const course_svc = @import("features/courses/service.zig");
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_courses = "/tmp/b2c_test_lint_courses";
    const tmp_plugins = "/tmp/b2c_test_lint_plugins";
    std.Io.Dir.cwd().deleteTree(io, tmp_courses) catch {};
    std.Io.Dir.cwd().deleteTree(io, tmp_plugins) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_courses) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_plugins) catch {};

    try std.Io.Dir.cwd().createDirPath(io, tmp_plugins);
    try std.Io.Dir.cwd().createDirPath(io, tmp_courses ++ "/c1/chapters/ch1");
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = tmp_courses ++ "/c1/course.json",
        .data = "{\"id\":\"c1\",\"title\":\"T\",\"chapters\":[{\"id\":\"ch1\",\"number\":1,\"title\":\"Ch1\"}]}",
    });

    // Bad lesson: flattened **CAPS** headers + bare \n / \\ escape lines + unclosed ```
    const bad_lesson =
        \\:::step{id="s1" title="Bad" minutes="5"}
        \\**ESCAPE SEQUENCE**
        \\**MEANING**
        \\\n
        \\New line
        \\\\
        \\Backslash
        \\```cpp
        \\int x = 1;
        \\:::endstep
    ;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_courses ++ "/c1/chapters/ch1/lesson.md", .data = bad_lesson });

    var bad_rep = try course_svc.validateChapter(gpa, io, tmp_courses, tmp_plugins, "c1", "ch1");
    defer bad_rep.deinit(gpa);
    try std.testing.expect(!bad_rep.ok);
    try std.testing.expect(bad_rep.errors.len >= 3);

    // Good lesson: clean GFM table + balanced code fence + check
    const good_lesson =
        \\:::step{id="s1" title="Good" minutes="5"}
        \\| ESCAPE SEQUENCE | MEANING |
        \\| --- | --- |
        \\| `\n` | New line |
        \\
        \\```cpp
        \\int x = 1;
        \\```
        \\
        \\:::check{id="c1" kind="concept-mcq"}
        \\{"prompt":"Q?","options":["A","B"],"correct_index":0,"explanation":"Ok"}
        \\:::
        \\:::endstep
    ;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_courses ++ "/c1/chapters/ch1/lesson.md", .data = good_lesson });

    var good_rep = try course_svc.validateChapter(gpa, io, tmp_courses, tmp_plugins, "c1", "ch1");
    defer good_rep.deinit(gpa);
    try std.testing.expect(good_rep.ok);
    try std.testing.expectEqual(@as(usize, 0), good_rep.errors.len);
}

test "deleteCourseProgress, deleteCourseCompletely, and cleanupOrphanedEnvsAndWorkspaces remove all artifacts safely" {
    const config_mod = @import("core/config.zig");
    const sqlite = @import("core/sqlite.zig");
    const repo = @import("features/progress/repository.zig");
    const course_svc = @import("features/courses/service.zig");
    const env_svc = @import("features/environments/service.zig");
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const root = "/tmp/b2c_test_delete_lifecycle";
    std.Io.Dir.cwd().deleteTree(io, root) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, root) catch {};

    const courses_dir = root ++ "/courses";
    const data_dir = root ++ "/data";
    const plugins_dir = root ++ "/plugins";
    try std.Io.Dir.cwd().createDirPath(io, courses_dir ++ "/c-keep");
    try std.Io.Dir.cwd().createDirPath(io, courses_dir ++ "/c-drop");
    try std.Io.Dir.cwd().createDirPath(io, data_dir ++ "/envs/c-keep");
    try std.Io.Dir.cwd().createDirPath(io, data_dir ++ "/envs/c-drop");
    try std.Io.Dir.cwd().createDirPath(io, data_dir ++ "/envs/ghost-course");
    try std.Io.Dir.cwd().createDirPath(io, data_dir ++ "/workspaces/c-keep");
    try std.Io.Dir.cwd().createDirPath(io, data_dir ++ "/workspaces/c-drop");
    try std.Io.Dir.cwd().createDirPath(io, data_dir ++ "/workspaces/ghost-course");
    try std.Io.Dir.cwd().createDirPath(io, plugins_dir);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = courses_dir ++ "/c-keep/course.json", .data = "{\"id\":\"c-keep\",\"title\":\"Keep\",\"chapters\":[]}" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = courses_dir ++ "/c-drop/course.json", .data = "{\"id\":\"c-drop\",\"title\":\"Drop\",\"chapters\":[]}" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = data_dir ++ "/envs/c-drop/std.o", .data = "binary-cache-bytes" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = data_dir ++ "/workspaces/c-drop/main.cpp", .data = "int main(){}" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = data_dir ++ "/envs/ghost-course/old.bin", .data = "123456" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = data_dir ++ "/workspaces/ghost-course/old.cpp", .data = "123456" });

    var db = try sqlite.Db.open(":memory:");
    defer db.close();

    // Populate rows for both c-drop and c-keep across progress tables
    try repo.upsertStepProgress(&db, "c-drop", "s1", true);
    try repo.upsertStepProgress(&db, "c-keep", "s1", true);
    try repo.upsertCheckAttempt(&db, "c-drop", "chk1", "ch1", true, "{}");
    _ = try repo.upsertHintUnlock(&db, "c-drop", "ex1", 2);
    try repo.upsertInterviewAttempt(&db, "c-drop", "iv1", "ch1", "ans", "[]", 4);
    try repo.upsertStepNote(&db, "c-drop", "s1", "note");

    const cfg: config_mod.AppConfig = .{
        .courses_dir = courses_dir,
        .plugins_dir = plugins_dir,
        .sources_dir = root ++ "/sources",
        .data_dir = data_dir,
        .frontend_dist_dir = root ++ "/frontend",
    };

    const del_json = try course_svc.deleteCourseCompletelyJsonAlloc(gpa, io, cfg, &db, "c-drop");
    defer gpa.free(del_json);
    try std.testing.expect(std.mem.indexOf(u8, del_json, "\"ok\":true") != null);

    // c-drop course, env, workspace all gone; c-keep still exists
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().openDir(io, courses_dir ++ "/c-drop", .{}));
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().openDir(io, data_dir ++ "/envs/c-drop", .{}));
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().openDir(io, data_dir ++ "/workspaces/c-drop", .{}));
    var keep_dir = try std.Io.Dir.cwd().openDir(io, courses_dir ++ "/c-keep", .{});
    keep_dir.close(io);

    // c-drop progress gone; c-keep progress preserved
    const drop_prog = try repo.getCourseProgressJson(gpa, &db, "c-drop");
    defer gpa.free(drop_prog);
    try std.testing.expect(std.mem.indexOf(u8, drop_prog, "\"steps\":[]") != null);
    try std.testing.expect(std.mem.indexOf(u8, drop_prog, "\"checks\":[]") != null);

    const keep_prog = try repo.getCourseProgressJson(gpa, &db, "c-keep");
    defer gpa.free(keep_prog);
    try std.testing.expect(std.mem.indexOf(u8, keep_prog, "\"step_id\":\"s1\"") != null);

    // Orphan cleanup removes ghost-course while preserving c-keep
    const freed = try env_svc.cleanupOrphanedEnvsAndWorkspaces(gpa, io, cfg);
    try std.testing.expectEqual(@as(u64, 12), freed);
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().openDir(io, data_dir ++ "/envs/ghost-course", .{}));
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().openDir(io, data_dir ++ "/workspaces/ghost-course", .{}));
    var keep_env = try std.Io.Dir.cwd().openDir(io, data_dir ++ "/envs/c-keep", .{});
    keep_env.close(io);
}

test "staticCacheControl marks hashed assets immutable and index.html no-cache" {
    const http_server = @import("core/http_server.zig");
    try std.testing.expectEqualStrings("public, max-age=31536000, immutable", http_server.staticCacheControl("assets/index-AbC123.js"));
    try std.testing.expectEqualStrings("no-cache", http_server.staticCacheControl("index.html"));
    try std.testing.expectEqualStrings("public, max-age=3600", http_server.staticCacheControl("favicon.svg"));
}

test "getChapterDetail parses only the requested chapter" {
    const course_svc = @import("features/courses/service.zig");
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const root = "/tmp/b2c_test_single_chapter";
    std.Io.Dir.cwd().deleteTree(io, root) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, root) catch {};

    try std.Io.Dir.cwd().createDirPath(io, root ++ "/c1/chapters/ch1");
    try std.Io.Dir.cwd().createDirPath(io, root ++ "/c1/chapters/ch2");
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = root ++ "/c1/course.json",
        .data = "{\"id\":\"c1\",\"title\":\"T\",\"chapters\":[{\"id\":\"ch1\",\"number\":1,\"title\":\"Ch1\"},{\"id\":\"ch2\",\"number\":2,\"title\":\"Ch2\"}]}",
    });
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = root ++ "/c1/chapters/ch1/lesson.md",
        .data =
        \\:::step{id="s1" title="Intro" minutes="5"}
        \\Hello world.
        \\:::endstep
        ,
    });
    // Missing or unreadable sibling chapter lesson.md must not interfere with opening ch1.
    var detail = try course_svc.getChapterDetail(gpa, io, root, "c1", "ch1");
    defer detail.deinit(gpa);
    try std.testing.expectEqualStrings("ch1", detail.summary.id);
    try std.testing.expectEqual(@as(usize, 1), detail.summary.step_count);
    try std.testing.expectEqual(@as(usize, 0), detail.summary.exercise_count);
}

test "parseGitSourceAlloc handles dots, query strings, .git suffix, and /tree/<branch>" {
    const course_svc = @import("features/courses/service.zig");
    const gpa = std.testing.allocator;

    var s1 = try course_svc.parseGitSourceAlloc(gpa, "https://github.com/org/my.cpp.course.git?ref=1", null, null);
    defer s1.deinit(gpa);
    try std.testing.expectEqualStrings("https://github.com/org/my.cpp.course.git", s1.clone_url);
    try std.testing.expectEqualStrings("my-cpp-course", s1.derived_id);
    try std.testing.expect(s1.branch == null);

    var s2 = try course_svc.parseGitSourceAlloc(gpa, "https://github.com/org/repo/tree/v2-branch/", null, null);
    defer s2.deinit(gpa);
    try std.testing.expectEqualStrings("https://github.com/org/repo", s2.clone_url);
    try std.testing.expectEqualStrings("v2-branch", s2.branch.?);
    try std.testing.expectEqualStrings("repo", s2.derived_id);
}

test "importCourseFromGit cleans up non-course repo and imports dot-named repo" {
    const course_svc = @import("features/courses/service.zig");
    const plugin_carry = @import("features/plugins/carry.zig");
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const root = "/tmp/b2c_test_git_import";
    std.Io.Dir.cwd().deleteTree(io, root) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, root) catch {};

    const bad_repo = root ++ "/bad.repo";
    const good_repo = root ++ "/my.cpp.course";
    const courses_dir = root ++ "/courses";
    const plugins_dir = root ++ "/plugins";
    try std.Io.Dir.cwd().createDirPath(io, bad_repo);
    try std.Io.Dir.cwd().createDirPath(io, good_repo);
    try std.Io.Dir.cwd().createDirPath(io, courses_dir);
    try std.Io.Dir.cwd().createDirPath(io, plugins_dir);

    const git_id: []const []const u8 = &.{ "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false" };
    for ([_][]const u8{ bad_repo, good_repo }) |r| {
        const init_res = try course_svc.runGitCapture(gpa, io, &.{ "git", "init", "-q", "-b", "main", r }, "", "", 30);
        gpa.free(init_res.out);
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = bad_repo ++ "/README.md", .data = "not a course\n" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = good_repo ++ "/course.json", .data = "{\"id\":\"cpp-dots\",\"title\":\"Cpp Dots\",\"chapters\":[]}\n" });

    for ([_][]const u8{ bad_repo, good_repo }) |r| {
        const add_res = try course_svc.runGitCapture(gpa, io, &.{ "git", "-C", r, "add", "." }, "", "", 30);
        gpa.free(add_res.out);
        const commit_argv = try std.mem.concat(gpa, []const u8, &.{ &.{ "git", "-C", r }, git_id, &.{ "commit", "-q", "-m", "init" } });
        defer gpa.free(commit_argv);
        const cm_res = try course_svc.runGitCapture(gpa, io, commit_argv, "", "", 30);
        gpa.free(cm_res.out);
    }

    var rep1: plugin_carry.InstallReport = .{};
    defer rep1.deinit(gpa);
    try std.testing.expectError(error.MissingCourseJson, course_svc.importCourseFromGit(gpa, io, courses_dir, plugins_dir, bad_repo, null, null, "", &rep1));
    // Target clone dir must have been cleaned up on failure.
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().openDir(io, courses_dir ++ "/bad-repo", .{}));

    var rep2: plugin_carry.InstallReport = .{};
    defer rep2.deinit(gpa);
    var summary = try course_svc.importCourseFromGit(gpa, io, courses_dir, plugins_dir, good_repo, null, null, "", &rep2);
    defer summary.deinit(gpa);
    try std.testing.expectEqualStrings("cpp-dots", summary.id);
    var final_dir = try std.Io.Dir.cwd().openDir(io, courses_dir ++ "/cpp-dots", .{});
    final_dir.close(io);
}

test "writeSnapshotEvent produces valid escaped JSON for Windows-style paths" {
    const ws_handler = @import("features/workspaces/handler.zig");
    const gpa = std.testing.allocator;
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();

    const win_path = "C:\\Users\\a\"b\\workspaces\\ws1";
    try ws_handler.writeSnapshotEvent(&aw.writer, "c1--ch1--ex1", win_path);
    const out = aw.writer.buffered();
    const prefix = "event: snapshot\ndata: ";
    try std.testing.expect(std.mem.startsWith(u8, out, prefix));
    const json_part = std.mem.trimEnd(u8, out[prefix.len..], "\n");
    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, json_part, .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings(win_path, parsed.value.object.get("disk_path").?.string);
}

test "executablePathAlloc with dupeSentinel fallback frees sentinel length cleanly" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const exe_raw: [:0]u8 = std.process.executablePathAlloc(io, gpa) catch try gpa.dupeSentinel(u8, "b2course", 0);
    defer gpa.free(exe_raw);
    try std.testing.expect(exe_raw.len > 0);
}
