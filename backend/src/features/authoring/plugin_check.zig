//! Plugin authoring support for agents: a guide to the plugin system and a validator that checks a
//! plugin's manifest and exercises its runner on its own templates — inside a bubblewrap sandbox
//! (read-only filesystem, no network) when bwrap is available, because the code is freshly written.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const core_environ = @import("../../core/environ.zig");
const json_util = @import("../../core/json_util.zig");
const manifest_mod = @import("../plugins/manifest.zig");
const plugin_registry = @import("../plugins/registry.zig");
const plugin_rpc = @import("../plugins/rpc_client.zig");
const deps_lint = @import("../deps/lint.zig");
const deps_spec = @import("../deps/spec.zig");
const deps_runtime = @import("../deps/runtime.zig");
const deps_catalog = @import("../deps/catalog.zig");

pub const GUIDE =
    \\# B2Course plugins — what they are for
    \\A plugin is a folder `plugins/<id>/` with a `plugin.json`. Plugins are how B2Course supports any subject without changing the app.
    \\
    \\## Capabilities (list them in "capabilities")
    \\- runner: runs and tests learners' code for one language/toolchain (the Run/Test buttons, labs, the playground, "Try" on code blocks).
    \\- course-kit: offers a course KIND in Author → New → Kind (via a "kit" section). Usually the same plugin as the runner.
    \\- env-manager: the plugin's own preparation for a course (env/check, env/setup, env/cleanup), e.g. building a module cache. The app installs and checks the tools itself.
    \\- lesson-block: a custom interactive block in lessons (`:::plugin:<id>:<type>{id=".."}` + JSON body), rendered by frontend/index.js.
    \\- authoring-style-override: replaces the default verbatim writing style; put the full style rules in "authoring_prompt".
    \\- authoring-hook: extra instructions for authoring agents in "authoring_prompt" (e.g. "add 2 interview questions per chapter").
    \\
    \\## plugin.json
    \\{"id":"python-runner","name":"Python Runner","version":"0.1.0","description":"One sentence.",
    \\ "capabilities":["runner","env-manager","course-kit"],
    \\ "backend":{"command":["python3","backend/runner.py"],"protocol":"json-rpc-stdio","timeout_ms":120000},
    \\ "requires":["python"],"self_test":{"command":["python3","tests/test_python_runner.py"]},
    \\ "runner":{"language":"python","profiles":["default"],"default_profile":"default","verification":"solution-passes-starter-fails"},
    \\ "kit":{"name":"Python book","description":"...","language":"python","course_description":"...",
    \\        "plugins":["python-runner","interview-drill"],"runner_profiles":["default"],
    \\        "environment":{"runner":"python-runner","toolchains":[{"id":"python","required":true,"min_version":"3.10"}]},
    \\        "requirements":{"difficulty_tiers":["easy","medium","challenging"],"checkpoint_per_step":true,"lint_pdf_artifacts":true}}}
    \\Optional: "blocks":[{"type":"question","title":"...","required_fields":["prompt"]}], "frontend":{"entry":"frontend/index.js"}, "authoring_prompt":"...".
    \\A declarative runner needs no backend: "runner":{..., "declarative":{"run_cmd":["python3","main.py"],"test_cmd":["python3","-m","unittest"],"timeout_ms":15000}}.
    \\
    \\## Dependencies ("requires")
    \\Every tool comes from the B2Course tool catalog: the publisher's own portable build, pinned by version and sha256, unpacked into the app's data folder. Nothing is installed system-wide, and tools already on the computer are never used. One Set up button installs everything a course needs.
    \\- List catalog ids: "requires":["cxx"] or ["blender@4.5"]. With options: {"id":"go","min_version":"1.22","optional":true}. The ids are in "catalog" below. Python for a "python3" backend is provided; declare "python" only when learners' code needs it too (a Python runner).
    \\- A tool the catalog lacks: define the whole entry, in the same shape as a catalog entry:
    \\  {"id":"mytool","version":"2.1.0","label":"My Tool 2.1","check":{"command":["mytool","--version"],"version_after":"mytool"},
    \\   "files":{"linux-x86_64":{"url":"https://…/mytool-2.1.0-linux-x64.tar.gz","sha256":"<64 hex>","size":12345678,"bin":["mytool-2.1.0/bin"]}, …one per platform},
    \\   "env":{"MYTOOL_CONFIG":"${env}/mytool"},"os_components":{"macos":["command-line-tools"]}}
    \\  Platforms: linux-x86_64, linux-arm64, windows-x86_64, windows-arm64, macos-x86_64, macos-arm64; cover every one the publisher builds. Use only the publisher's portable build (.tar.gz, .tgz, .tar.xz, .zip, .dmg, .AppImage), never an installer, with the real sha256 from the publisher's checksum list (never invent or guess one). "bin" = folders inside the archive that hold the programs. In "env", ${dir} is the tool's folder and ${env} the course's environment folder: point tool settings there so a course never touches the learner's own setup. "os_components" is only for the OS's own parts (macOS Command Line Tools for anything that compiles native code).
    \\  Then check every platform: b2course deps verify --from plugin.json --all-platforms (downloads each file, checks the sha256, unpacks it, reads the program's header).
    \\- Installer-only proprietary software (e.g. MATLAB) is manual; learners install it themselves: {"id":"matlab","label":"MATLAB","check":{"command":["matlab","-batch","version"]},"install":[{"type":"manual","url":"https://…"}]}.
    \\- Removed in 0.3.0: "package" (winget/brew/apt…), "plugin" (deps/install) and "archive" recipes. Use a catalog id or a whole entry.
    \\Plugin processes find the tools in the folders listed in B2COURSE_TOOL_PATH (they are also first on PATH). Use only those; never fall back to programs on the computer.
    \\A course can add its own "requires" in course.json the same way, plus "setup" commands that run once after the tools are installed, with only those tools: "setup":[{"label":"Install Python packages","command":["uv","sync","--frozen"]}] (${env} = the course's environment folder, ${course} = the course folder).
    \\
    \\## Self-test ("self_test")
    \\"self_test":{"command":["python3","tests/test_<plugin>.py"]} runs in the plugin folder with the plugin's tools: b2course plugin-test <id>. B2Course's CI runs it on Windows, macOS and Linux. Start Python subprocesses with sys.executable (Windows has no python3), and test your own templates: solution passes, starter fails, a compile error gives diagnostics.
    \\
    \\## When something isn't supported
    \\If the plugin needs something B2Course can't do yet (an install method, archive format, platform, block feature, protocol field, sandbox rule), don't invent fields or silently drop it: call report_limitation with what is missing, why, and your workaround, then build with what IS supported and say so in your summary. validate_plugin lists fields the host would ignore.
    \\
    \\## Runner backend protocol (newline-delimited JSON-RPC 2.0 on stdin/stdout, one request per process)
    \\Request params for runner/run and runner/test:
    \\  {"workspace_dir": learner files, "tests_dir": exercise tests/, "cache_dir": writable cache, "env_dir": writable per-course env,
    \\   "exercise_manifest": exercise.json object, "profile": "default", "mode": "run"|"test", "stdin": "", "args": []}
    \\Result: {"status":"passed"|"failed"|"compile_error"|"timeout"|"runner_error","passed":bool,"profile":str,
    \\  "compile_exit_code":int,"run_exit_code":int,"duration_ms":int,"stdout":str,"stderr":str,
    \\  "compile_diagnostics":[{"file","line","column","severity","message"}],"test_cases":[{"name","passed","message"}]}
    \\Also: runner/detect -> {"available":bool,"version":str}; runner/snippet {"code","language"} -> {"files":[{"path","content"}],"open":path};
    \\env/check -> {"ready":bool,"items":[{"id","label","status":"ready"|"missing","detail"}],"actions_needed":[str]}; env/setup; env/cleanup -> {"ok":true}.
    \\Never mutate workspace_dir in test mode: copy workspace + tests into a temp folder. Never download anything at run time.
    \\
    \\## Templates (used by the app; validate_plugin runs them)
    \\- templates/playground/: files for the scratch playground (must run successfully).
    \\- templates/exercise/: exercise.json (with {{id}}, {{title}}, {{difficulty}} placeholders), starter/ (must FAIL tests), tests/, solution/ (must PASS).
    \\- AUTHORING.md (optional): copied into every new course of this kind; conventions for authoring agents.
    \\
    \\## Lesson-block frontend (frontend/index.js, ES module)
    \\export default { id: "<plugin-id>", setup(host) { host.registerBlock({ blockType: "<type>", mount(el, ctx) { /* ctx.payload, ctx.saveState, ctx.theme */ return { destroy() {} }; } }); } };
;

/// Guide + the installed plugins (manifest and file list) so agents can copy a close example.
pub fn guideJsonAlloc(gpa: Allocator, io: std.Io, plugins_dir: []const u8) ![]u8 {
    var reg = try plugin_registry.PluginRegistry.load(gpa, io, plugins_dir);
    defer reg.deinit(gpa);
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"guide\":");
    try json_util.writeJsonString(w, GUIDE);
    try w.writeAll(",\"installed\":[");
    for (reg.plugins, 0..) |p, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, p.id);
        try w.writeAll(",\"capabilities\":[");
        for (p.capabilities, 0..) |c, j| {
            if (j > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, c);
        }
        try w.writeAll("],\"files\":[");
        var dir = std.Io.Dir.cwd().openDir(io, p.dir_path, .{ .iterate = true }) catch {
            try w.writeAll("]}");
            continue;
        };
        defer dir.close(io);
        var walker = try dir.walk(gpa);
        defer walker.deinit();
        var first = true;
        var n: usize = 0;
        while (try walker.next(io)) |e| {
            if (e.kind != .file or n >= 40) continue;
            if (std.mem.indexOf(u8, e.path, "__pycache__") != null) continue;
            if (!first) try w.writeByte(',');
            first = false;
            n += 1;
            const rel = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ p.id, e.path });
            defer gpa.free(rel);
            try json_util.writeJsonString(w, rel);
        }
        try w.writeAll("]}");
    }
    try w.writeAll("],\"catalog\":[");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const tools = deps_catalog.load(arena.allocator(), deps_spec.platform_key) catch &.{};
    var seen: usize = 0;
    for (tools) |t| {
        if (seen > 0) try w.writeByte(',');
        seen += 1;
        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, t.id);
        try w.writeAll(",\"version\":");
        try json_util.writeJsonString(w, t.version);
        try w.writeAll(",\"label\":");
        try json_util.writeJsonString(w, t.label);
        try w.writeAll(",\"platforms\":[");
        for (t.platforms, 0..) |pl, j| {
            if (j > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, pl);
        }
        try w.writeAll("]}");
    }
    try w.writeAll("],\"tip\":\"Read an existing plugin's plugin.json and backend before writing yours; go-runner is a compact runner example.\"}");
    return aw.toOwnedSlice();
}

const KNOWN_CAPS = [_][]const u8{ "runner", "course-kit", "env-manager", "lesson-block", "authoring-style-override", "authoring-hook", "workspace-pane", "vim-commands" };

pub fn validateJsonAlloc(gpa: Allocator, io: std.Io, plugins_dir: []const u8, data_dir: []const u8, plugin_id: []const u8) ![]u8 {
    var errors: std.ArrayList([]u8) = .empty;
    var warnings: std.ArrayList([]u8) = .empty;
    var checks: std.ArrayList([]u8) = .empty;
    defer {
        for (errors.items) |e| gpa.free(e);
        errors.deinit(gpa);
        for (warnings.items) |e| gpa.free(e);
        warnings.deinit(gpa);
        for (checks.items) |e| gpa.free(e);
        checks.deinit(gpa);
    }
    var sandboxed = false;

    blk: {
        const dir = try std.fs.path.join(gpa, &.{ plugins_dir, plugin_id });
        defer gpa.free(dir);
        var m = manifest_mod.PluginManifest.loadFromFile(gpa, io, dir) catch |err| {
            try errors.append(gpa, try std.fmt.allocPrint(gpa, "plugin.json missing or invalid ({s}). It must be a JSON object with at least \"id\".", .{@errorName(err)}));
            break :blk;
        };
        defer m.deinit(gpa);
        if (!std.mem.eql(u8, m.id, plugin_id)) try errors.append(gpa, try std.fmt.allocPrint(gpa, "plugin.json id \"{s}\" must equal its folder name \"{s}\"", .{ m.id, plugin_id }));
        if (m.description.len == 0) try warnings.append(gpa, try gpa.dupe(u8, "Add a one-sentence description."));
        for (m.capabilities) |c| {
            var known = false;
            for (KNOWN_CAPS) |k| if (std.mem.eql(u8, c, k)) {
                known = true;
            };
            if (!known) try warnings.append(gpa, try std.fmt.allocPrint(gpa, "Unknown capability \"{s}\"", .{c}));
        }
        const has = struct {
            fn f(mm: manifest_mod.PluginManifest, cap: []const u8) bool {
                for (mm.capabilities) |c| if (std.mem.eql(u8, c, cap)) return true;
                return false;
            }
        }.f;

        if (has(m, "authoring-style-override") or has(m, "authoring-hook")) {
            if (m.authoring_prompt == null or m.authoring_prompt.?.len < 40) try errors.append(gpa, try gpa.dupe(u8, "authoring capabilities need a substantive \"authoring_prompt\"."));
        }
        if (has(m, "course-kit")) {
            if (m.kit_json == null) try errors.append(gpa, try gpa.dupe(u8, "course-kit needs a \"kit\" object (name, description, language, plugins, runner_profiles, environment, requirements)."));
        }
        if (has(m, "lesson-block")) {
            if (m.blocks.len == 0) try errors.append(gpa, try gpa.dupe(u8, "lesson-block needs \"blocks\"."));
            if (m.frontend) |f| {
                const fp = try std.fs.path.join(gpa, &.{ dir, f.entry });
                defer gpa.free(fp);
                if (std.Io.Dir.cwd().readFileAlloc(io, fp, gpa, .limited(4 * 1024 * 1024))) |src| gpa.free(src) else |_| try errors.append(gpa, try std.fmt.allocPrint(gpa, "frontend entry {s} not found", .{f.entry}));
            } else try errors.append(gpa, try gpa.dupe(u8, "lesson-block needs \"frontend\":{\"entry\":\"frontend/index.js\"}."));
        }
        try checkRequires(gpa, io, dir, has(m, "runner"), &errors, &warnings, &checks);
        if (!has(m, "runner")) break :blk;
        const r = m.runner orelse {
            try errors.append(gpa, try gpa.dupe(u8, "runner capability needs a \"runner\" section."));
            break :blk;
        };
        if (m.backend == null and r.declarative == null) {
            try errors.append(gpa, try gpa.dupe(u8, "runner needs a \"backend\" command or a \"runner.declarative\" section."));
            break :blk;
        }
        if (m.backend == null) break :blk; // declarative runners are checked when exercises run

        // Run the plugin's own templates through its backend, sandboxed.
        const work = try std.fs.path.join(gpa, &.{ data_dir, "agents", "plugin-check", plugin_id });
        defer gpa.free(work);
        std.Io.Dir.cwd().deleteTree(io, work) catch {};
        try std.Io.Dir.cwd().createDirPath(io, work);
        const cache = try std.fs.path.join(gpa, &.{ work, "cache" });
        defer gpa.free(cache);
        const env_dir = try std.fs.path.join(gpa, &.{ work, "env" });
        defer gpa.free(env_dir);
        try std.Io.Dir.cwd().createDirPath(io, cache);
        try std.Io.Dir.cwd().createDirPath(io, env_dir);

        var cmd: std.ArrayList([]const u8) = .empty;
        defer cmd.deinit(gpa);
        // The backend's program is resolved first (python3 -> the private Python): the sandbox
        // program itself is the system's bwrap, given by absolute path.
        var prep = deps_runtime.prepare(gpa, io, m.backend.?.command) catch |err| {
            try errors.append(gpa, try std.fmt.allocPrint(gpa, "backend {s}: {s}. Set up a course that uses this plugin, or install its tools (b2course deps install <id>).", .{ m.backend.?.command[0], @errorName(err) }));
            break :blk;
        };
        defer prep.deinit(gpa);
        const bwrap_path = if (builtin.os.tag == .linux) try findBwrap(gpa, io) else null;
        defer if (bwrap_path) |p| gpa.free(p);
        if (bwrap_path) |bw| {
            sandboxed = true;
            try cmd.appendSlice(gpa, &.{ bw, "--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc", "--tmpfs", "/tmp", "--bind", dir, dir, "--bind", work, work, "--unshare-net", "--die-with-parent", "--new-session" });
        }
        try cmd.appendSlice(gpa, prep.argv);
        var sm = m;
        sm.backend = .{ .command = cmd.items, .protocol = m.backend.?.protocol, .timeout_ms = m.backend.?.timeout_ms };

        // runner/detect
        if (plugin_rpc.callRaw(gpa, io, sm, "runner/detect", "{}")) |resp| {
            defer gpa.free(resp);
            try checks.append(gpa, try std.fmt.allocPrint(gpa, "runner/detect: {s}", .{resp[0..@min(resp.len, 200)]}));
        } else |err| try errors.append(gpa, try std.fmt.allocPrint(gpa, "runner/detect failed: {s}. The backend must read JSON-RPC lines on stdin and answer on stdout.", .{@errorName(err)}));

        const tpl = try std.fs.path.join(gpa, &.{ dir, "templates" });
        defer gpa.free(tpl);
        // Playground must run.
        const pg = try std.fs.path.join(gpa, &.{ tpl, "playground" });
        defer gpa.free(pg);
        if (dirExists(io, pg)) {
            const passed = try runTemplate(gpa, io, sm, "runner/run", "run", pg, "/nonexistent", cache, env_dir, r.default_profile, &checks);
            if (!passed) try errors.append(gpa, try gpa.dupe(u8, "templates/playground does not run successfully."));
        } else try warnings.append(gpa, try gpa.dupe(u8, "No templates/playground/ — the playground will start empty."));

        const ex = try std.fs.path.join(gpa, &.{ tpl, "exercise" });
        defer gpa.free(ex);
        if (dirExists(io, ex)) {
            const sol = try std.fs.path.join(gpa, &.{ ex, "solution" });
            defer gpa.free(sol);
            const st = try std.fs.path.join(gpa, &.{ ex, "starter" });
            defer gpa.free(st);
            const tests = try std.fs.path.join(gpa, &.{ ex, "tests" });
            defer gpa.free(tests);
            if (!try runTemplate(gpa, io, sm, "runner/test", "test", sol, tests, cache, env_dir, r.default_profile, &checks))
                try errors.append(gpa, try gpa.dupe(u8, "templates/exercise/solution does not pass templates/exercise/tests."));
            const starter_passed = try runTemplate(gpa, io, sm, "runner/test", "test", st, tests, cache, env_dir, r.default_profile, &checks);
            if (starter_passed and !std.mem.eql(u8, r.verification, "solution-passes"))
                try errors.append(gpa, try gpa.dupe(u8, "templates/exercise/starter already passes its tests; it must fail until the learner implements it."));
        } else try warnings.append(gpa, try gpa.dupe(u8, "No templates/exercise/ — scaffold_exercise won't work for courses of this kind."));
    }

    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;
    try w.print("{{\"ok\":{s},\"sandboxed\":{s},\"errors\":", .{ if (errors.items.len == 0) "true" else "false", if (sandboxed) "true" else "false" });
    try writeList(w, errors.items);
    try w.writeAll(",\"warnings\":");
    try writeList(w, warnings.items);
    try w.writeAll(",\"checks\":");
    try writeList(w, checks.items);
    try w.writeByte('}');
    return aw.toOwnedSlice();
}

fn writeList(w: *std.Io.Writer, items: []const []u8) !void {
    try w.writeByte('[');
    for (items, 0..) |s, i| {
        if (i > 0) try w.writeByte(',');
        try json_util.writeJsonString(w, s);
    }
    try w.writeByte(']');
}

fn dirExists(io: std.Io, p: []const u8) bool {
    var d = std.Io.Dir.cwd().openDir(io, p, .{}) catch return false;
    d.close(io);
    return true;
}

/// The system's bubblewrap (the sandbox, not a course tool), when it is installed and works.
fn findBwrap(gpa: Allocator, io: std.Io) !?[]u8 {
    for ([_][]const u8{ "/usr/bin/bwrap", "/bin/bwrap", "/usr/local/bin/bwrap" }) |p| {
        const res = std.process.run(gpa, io, .{
            .argv = &.{ p, "--version" },
            .environ_map = core_environ.get(),
            .stdout_limit = .limited(4096),
            .stderr_limit = .limited(4096),
        }) catch continue;
        defer gpa.free(res.stdout);
        defer gpa.free(res.stderr);
        switch (res.term) {
            .exited => |c| if (c == 0) return try gpa.dupe(u8, p),
            else => {},
        }
    }
    return null;
}

fn runTemplate(
    gpa: Allocator,
    io: std.Io,
    plug: manifest_mod.PluginManifest,
    method: []const u8,
    mode: []const u8,
    workspace: []const u8,
    tests: []const u8,
    cache: []const u8,
    env_dir: []const u8,
    profile: []const u8,
    checks: *std.ArrayList([]u8),
) !bool {
    // Work on a copy so the plugin's templates are never modified.
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"workspace_dir\":");
    try json_util.writeJsonString(w, workspace);
    try w.writeAll(",\"tests_dir\":");
    try json_util.writeJsonString(w, tests);
    try w.writeAll(",\"cache_dir\":");
    try json_util.writeJsonString(w, cache);
    try w.writeAll(",\"env_dir\":");
    try json_util.writeJsonString(w, env_dir);
    try w.writeAll(",\"exercise_manifest\":{\"id\":\"template\",\"profiles\":[");
    try json_util.writeJsonString(w, profile);
    try w.writeAll("]},\"profile\":");
    try json_util.writeJsonString(w, profile);
    try w.writeAll(",\"mode\":");
    try json_util.writeJsonString(w, mode);
    try w.writeAll(",\"stdin\":\"\",\"args\":[]}");

    const label = std.fs.path.basename(workspace);
    const resp = plugin_rpc.callRaw(gpa, io, plug, method, aw.writer.buffered()) catch |err| {
        try checks.append(gpa, try std.fmt.allocPrint(gpa, "{s} {s}: {s}", .{ method, label, @errorName(err) }));
        return false;
    };
    defer gpa.free(resp);
    var parsed = std.json.parseFromSlice(std.json.Value, gpa, resp, .{}) catch {
        try checks.append(gpa, try std.fmt.allocPrint(gpa, "{s} {s}: response is not JSON", .{ method, label }));
        return false;
    };
    defer parsed.deinit();
    const res = parsed.value.object.get("result") orelse {
        const msg = if (parsed.value.object.get("error")) |e| json_util.getObjString(e, "message") orelse "error" else "no result";
        try checks.append(gpa, try std.fmt.allocPrint(gpa, "{s} {s}: {s}", .{ method, label, msg }));
        return false;
    };
    const passed = json_util.getObjBool(res, "passed") orelse false;
    const status = json_util.getObjString(res, "status") orelse "?";
    const stderr = json_util.getObjString(res, "stderr") orelse "";
    try checks.append(gpa, try std.fmt.allocPrint(gpa, "{s} {s}: {s}{s}{s}", .{ method, label, status, if (stderr.len > 0) " — " else "", stderr[0..@min(stderr.len, 240)] }));
    return passed;
}

/// Checks the plugin's `requires` (every platform, nothing downloaded) and its `self_test`.
fn checkRequires(
    gpa: Allocator,
    io: std.Io,
    dir: []const u8,
    is_runner: bool,
    errors: *std.ArrayList([]u8),
    warnings: *std.ArrayList([]u8),
    checks: *std.ArrayList([]u8),
) !void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try std.fs.path.join(a, &.{ dir, "plugin.json" });
    const raw = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(2 * 1024 * 1024)) catch return;
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, raw, .{}) catch return;

    if (json_util.getObjArray(root, "requires")) |arr| {
        const issues = try deps_lint.check(a, root, "plugin", false);
        for (issues) |i| try (if (i.severity == .@"error") errors else warnings).append(gpa, try std.fmt.allocPrint(gpa, "requires {s}", .{i.text}));
        try checks.append(gpa, try std.fmt.allocPrint(gpa, "requires: {d} declared, {d} issue(s)", .{ arr.len, issues.len }));
    } else if (is_runner) {
        try warnings.append(gpa, try gpa.dupe(u8, "Runner without \"requires\": list the catalog tools it needs (e.g. \"requires\":[\"go\"]) so courses set them up."));
    }

    const st = root.object.get("self_test") orelse {
        if (is_runner) try warnings.append(gpa, try gpa.dupe(u8, "No \"self_test\": add {\"command\":[\"python3\",\"tests/test_<plugin>.py\"]} so CI can test the plugin on every OS (b2course plugin-test)."));
        return;
    };
    const argv = json_util.cloneStringArray(a, st, "command") catch &.{};
    if (argv.len == 0) {
        try errors.append(gpa, try gpa.dupe(u8, "self_test needs a \"command\" array, e.g. [\"python3\",\"tests/test_<plugin>.py\"]."));
        return;
    }
    const prog = argv[0];
    if (!std.mem.eql(u8, prog, "python3") and !std.mem.eql(u8, prog, "python") and deps_catalog.parseRef(prog) == null)
        try errors.append(gpa, try std.fmt.allocPrint(gpa, "self_test: \"{s}\" must be python3 or the program of a required catalog tool.", .{prog}));
    for (argv[1..]) |arg| {
        // A relative path to a file in the plugin (the test script) must exist.
        if (std.mem.indexOfScalar(u8, arg, '/') == null or std.fs.path.isAbsolute(arg)) continue;
        const p = try std.fs.path.join(a, &.{ dir, arg });
        _ = std.Io.Dir.cwd().statFile(io, p, .{}) catch {
            try errors.append(gpa, try std.fmt.allocPrint(gpa, "self_test: {s} not found in the plugin folder.", .{arg}));
            continue;
        };
    }
    try checks.append(gpa, try std.fmt.allocPrint(gpa, "self_test: {s}", .{try std.mem.join(a, " ", argv)}));
}
