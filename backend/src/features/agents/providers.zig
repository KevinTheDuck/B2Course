//! Agent CLI providers (Claude Code, Codex, Gemini CLI): detection, sign-in status, and the exact
//! headless command lines B2Course uses to drive them.
//!
//! Compliance notes (keep these true when editing):
//! - B2Course never asks for, stores, or forwards Claude.ai / ChatGPT credentials. It only runs the
//!   user's own, unmodified CLI that the user signed in to themselves (`claude auth login`,
//!   `codex login`). Sign-in always happens in the vendor's own CLI.
//! - Gemini CLI is driven ONLY with a Gemini API key (Google AI Studio). Google's terms forbid
//!   third-party software from using Gemini CLI's Google-account sign-in, so the adapter forces
//!   `gemini-api-key` auth and refuses to run without a key.
const std = @import("std");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");
const process_runner = @import("../../core/process_runner.zig");

pub const Provider = enum {
    claude,
    codex,
    gemini,

    pub fn parse(s: []const u8) ?Provider {
        return std.meta.stringToEnum(Provider, s);
    }

    pub fn label(p: Provider) []const u8 {
        return switch (p) {
            .claude => "Claude Code",
            .codex => "Codex",
            .gemini => "Gemini CLI",
        };
    }

    pub fn bin(p: Provider) []const u8 {
        return switch (p) {
            .claude => "claude",
            .codex => "codex",
            .gemini => "gemini",
        };
    }

    pub fn experimental(p: Provider) bool {
        return p == .gemini;
    }
};

pub const Kind = enum {
    tutor,
    author,
    /// Builds or edits a plugin (in a draft copy of plugins/), reviewed like course edits.
    plugin,

    pub fn parse(s: []const u8) ?Kind {
        return std.meta.stringToEnum(Kind, s);
    }
};

/// User-level agent preferences, stored in `<data>/agents/settings.json`.
pub const Settings = struct {
    /// "subscription" (default: strip API-key env vars so the CLI uses the user's own sign-in) or "api_key".
    claude_auth: []const u8 = "subscription",
    codex_auth: []const u8 = "subscription",
    gemini_api_key: []const u8 = "",
    default_provider: []const u8 = "",
    tutor_model: []const u8 = "",
    author_model: []const u8 = "",

    pub fn path(gpa: Allocator, data_dir: []const u8) ![]u8 {
        return std.fs.path.join(gpa, &.{ data_dir, "agents", "settings.json" });
    }

    pub fn load(gpa: Allocator, io: std.Io, data_dir: []const u8) !Settings {
        const p = try path(gpa, data_dir);
        defer gpa.free(p);
        var s: Settings = .{};
        const raw = std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(64 * 1024)) catch return s.dupeAll(gpa);
        defer gpa.free(raw);
        var parsed = std.json.parseFromSlice(std.json.Value, gpa, raw, .{}) catch return s.dupeAll(gpa);
        defer parsed.deinit();
        const v = parsed.value;
        s.claude_auth = json_util.getObjString(v, "claude_auth") orelse s.claude_auth;
        s.codex_auth = json_util.getObjString(v, "codex_auth") orelse s.codex_auth;
        s.gemini_api_key = json_util.getObjString(v, "gemini_api_key") orelse "";
        s.default_provider = json_util.getObjString(v, "default_provider") orelse "";
        s.tutor_model = json_util.getObjString(v, "tutor_model") orelse "";
        s.author_model = json_util.getObjString(v, "author_model") orelse "";
        return s.dupeAll(gpa);
    }

    fn dupeAll(s: Settings, gpa: Allocator) !Settings {
        return .{
            .claude_auth = try gpa.dupe(u8, s.claude_auth),
            .codex_auth = try gpa.dupe(u8, s.codex_auth),
            .gemini_api_key = try gpa.dupe(u8, s.gemini_api_key),
            .default_provider = try gpa.dupe(u8, s.default_provider),
            .tutor_model = try gpa.dupe(u8, s.tutor_model),
            .author_model = try gpa.dupe(u8, s.author_model),
        };
    }

    pub fn deinit(s: *Settings, gpa: Allocator) void {
        gpa.free(s.claude_auth);
        gpa.free(s.codex_auth);
        gpa.free(s.gemini_api_key);
        gpa.free(s.default_provider);
        gpa.free(s.tutor_model);
        gpa.free(s.author_model);
    }

    pub fn save(s: Settings, gpa: Allocator, io: std.Io, data_dir: []const u8) !void {
        const p = try path(gpa, data_dir);
        defer gpa.free(p);
        if (std.fs.path.dirname(p)) |d| try std.Io.Dir.cwd().createDirPath(io, d);
        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();
        const w = &aw.writer;
        try w.writeAll("{\"claude_auth\":");
        try json_util.writeJsonString(w, s.claude_auth);
        try w.writeAll(",\"codex_auth\":");
        try json_util.writeJsonString(w, s.codex_auth);
        try w.writeAll(",\"gemini_api_key\":");
        try json_util.writeJsonString(w, s.gemini_api_key);
        try w.writeAll(",\"default_provider\":");
        try json_util.writeJsonString(w, s.default_provider);
        try w.writeAll(",\"tutor_model\":");
        try json_util.writeJsonString(w, s.tutor_model);
        try w.writeAll(",\"author_model\":");
        try json_util.writeJsonString(w, s.author_model);
        try w.writeAll("}\n");
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = aw.writer.buffered() });
    }

    /// Public view: never echoes the Gemini key back to the browser.
    pub fn writePublicJson(s: Settings, w: *std.Io.Writer) !void {
        try w.writeAll("{\"claude_auth\":");
        try json_util.writeJsonString(w, s.claude_auth);
        try w.writeAll(",\"codex_auth\":");
        try json_util.writeJsonString(w, s.codex_auth);
        try w.print(",\"gemini_api_key_set\":{s}", .{if (s.gemini_api_key.len > 0) "true" else "false"});
        try w.writeAll(",\"default_provider\":");
        try json_util.writeJsonString(w, s.default_provider);
        try w.writeAll(",\"tutor_model\":");
        try json_util.writeJsonString(w, s.tutor_model);
        try w.writeAll(",\"author_model\":");
        try json_util.writeJsonString(w, s.author_model);
        try w.writeByte('}');
    }
};

/// Environment variables removed from the child process in subscription mode, so the CLI falls back
/// to the user's own signed-in plan instead of silently billing an API key.
pub fn strippedEnvKeys(p: Provider, s: Settings) []const []const u8 {
    return switch (p) {
        .claude => if (std.mem.eql(u8, s.claude_auth, "api_key")) &.{} else &.{ "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN" },
        .codex => if (std.mem.eql(u8, s.codex_auth, "api_key")) &.{} else &.{ "OPENAI_API_KEY", "CODEX_API_KEY" },
        // Gemini must never fall back to Google-account OAuth / Code Assist.
        .gemini => &.{ "GOOGLE_GENAI_USE_GCA", "GOOGLE_GENAI_USE_VERTEXAI", "GOOGLE_CLOUD_ACCESS_TOKEN" },
    };
}

const ModelOption = struct { id: []const u8, label: []const u8 };

fn modelOptions(p: Provider) []const ModelOption {
    return switch (p) {
        .claude => &.{
            .{ .id = "", .label = "Default" },
            .{ .id = "claude-fable-5-2", .label = "Fable 5.2" },
            .{ .id = "claude-opus-5-5", .label = "Opus 5.5" },
            .{ .id = "claude-sonnet-5-5", .label = "Sonnet 5.5" },
            .{ .id = "claude-haiku-5-5", .label = "Haiku 5.5" },
        },
        .codex => &.{
            .{ .id = "", .label = "Default" },
        },
        .gemini => &.{
            .{ .id = "", .label = "Default" },
            .{ .id = "pro", .label = "Pro" },
            .{ .id = "flash", .label = "Flash" },
            .{ .id = "flash-lite", .label = "Flash-Lite" },
        },
    };
}

/// Reasoning effort levels each CLI accepts ("" = the CLI's default).
fn effortOptions(p: Provider) []const []const u8 {
    return switch (p) {
        .claude, .codex => &.{ "low", "medium", "high", "xhigh", "max" },
        .gemini => &.{},
    };
}

fn firstLine(s: []const u8) []const u8 {
    const t = std.mem.trim(u8, s, " \r\n\t");
    const nl = std.mem.indexOfScalar(u8, t, '\n') orelse t.len;
    return std.mem.trim(u8, t[0..nl], " \r\t");
}

/// Detects one provider. Runs the CLI's own `--version` and sign-in status commands only.
pub fn writeDetectionJson(
    gpa: Allocator,
    io: std.Io,
    p: Provider,
    s: Settings,
    environ: ?*const std.process.Environ.Map,
    w: *std.Io.Writer,
) !void {
    var installed = false;
    var version: []const u8 = "";
    var ver_out: ?process_runner.CommandOutput = process_runner.runCapture(gpa, io, &.{ p.bin(), "--version" }, null, 6000, 64 * 1024) catch null;
    defer if (ver_out) |*o| o.deinit(gpa);
    if (ver_out) |o| {
        if (o.exit_code == 0) {
            installed = true;
            version = firstLine(o.stdout);
        }
    }

    var signed_in = false;
    var auth: []const u8 = "none";
    var auth_label: []const u8 = "Not signed in";
    var login_cmd: []const u8 = "";
    var note: []const u8 = "";
    var extra_out: ?process_runner.CommandOutput = null;
    defer if (extra_out) |*o| o.deinit(gpa);

    switch (p) {
        .claude => {
            login_cmd = "claude auth login";
            if (installed) {
                extra_out = process_runner.runCapture(gpa, io, &.{ "claude", "auth", "status" }, null, 8000, 64 * 1024) catch null;
                if (extra_out) |o| {
                    if (std.json.parseFromSlice(std.json.Value, gpa, o.stdout, .{})) |parsed_const| {
                        var parsed = parsed_const;
                        defer parsed.deinit();
                        signed_in = json_util.getObjBool(parsed.value, "loggedIn") orelse false;
                    } else |_| {}
                }
            }
            const has_key = if (environ) |e| e.get("ANTHROPIC_API_KEY") != null else false;
            if (std.mem.eql(u8, s.claude_auth, "api_key")) {
                auth = if (has_key) "api_key" else "none";
                auth_label = if (has_key) "Using ANTHROPIC_API_KEY from your environment" else "API-key mode, but ANTHROPIC_API_KEY is not set";
                signed_in = has_key;
            } else if (signed_in) {
                auth = "subscription";
                auth_label = "Signed in to Claude Code";
            }
            note = "B2Course runs your own Claude Code; sign-in happens in Claude Code itself.";
        },
        .codex => {
            login_cmd = "codex login";
            if (installed) {
                extra_out = process_runner.runCapture(gpa, io, &.{ "codex", "login", "status" }, null, 8000, 64 * 1024) catch null;
                if (extra_out) |o| {
                    const text = if (o.stdout.len > 0) o.stdout else o.stderr;
                    if (o.exit_code == 0 and std.ascii.findIgnoreCase(text, "logged in") != null) {
                        signed_in = true;
                        if (std.ascii.findIgnoreCase(text, "chatgpt") != null) {
                            auth = "subscription";
                            auth_label = "Signed in with ChatGPT";
                        } else {
                            auth = "api_key";
                            auth_label = "Signed in with an API key";
                        }
                    }
                }
            }
            note = "B2Course runs your own Codex CLI; sign-in happens in Codex itself.";
        },
        .gemini => {
            const env_key = if (environ) |e| e.get("GEMINI_API_KEY") != null else false;
            signed_in = s.gemini_api_key.len > 0 or env_key;
            auth = if (signed_in) "api_key" else "none";
            auth_label = if (signed_in) "Using a Gemini API key" else "Needs a Gemini API key";
            login_cmd = "";
            note = "Experimental. Runs only with a Gemini API key from Google AI Studio — Google's terms don't allow apps like this to use Gemini CLI's Google sign-in.";
        },
    }

    try w.writeAll("{\"id\":");
    try json_util.writeJsonString(w, @tagName(p));
    try w.writeAll(",\"label\":");
    try json_util.writeJsonString(w, p.label());
    try w.print(",\"installed\":{s},\"signed_in\":{s},\"experimental\":{s},\"ready\":{s}", .{
        if (installed) "true" else "false",
        if (signed_in) "true" else "false",
        if (p.experimental()) "true" else "false",
        if (installed and signed_in) "true" else "false",
    });
    try w.writeAll(",\"version\":");
    try json_util.writeJsonString(w, version);
    try w.writeAll(",\"auth\":");
    try json_util.writeJsonString(w, auth);
    try w.writeAll(",\"auth_label\":");
    try json_util.writeJsonString(w, auth_label);
    try w.writeAll(",\"login_command\":");
    try json_util.writeJsonString(w, login_cmd);
    try w.writeAll(",\"note\":");
    try json_util.writeJsonString(w, note);
    try w.writeAll(",\"models\":[");
    for (modelOptions(p), 0..) |m, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, m.id);
        try w.writeAll(",\"label\":");
        try json_util.writeJsonString(w, m.label);
        try w.writeByte('}');
    }
    if (p == .codex) try writeCodexCachedModels(gpa, io, environ, w);
    try w.writeAll("],\"efforts\":[");
    for (effortOptions(p), 0..) |e, i| {
        if (i > 0) try w.writeByte(',');
        try json_util.writeJsonString(w, e);
    }
    try w.writeAll("]}");
}

/// Codex keeps the models available to the signed-in account in `$CODEX_HOME/models_cache.json`.
/// Listing them lets users pick one their plan supports (the config default may not be).
fn writeCodexCachedModels(gpa: Allocator, io: std.Io, environ: ?*const std.process.Environ.Map, w: *std.Io.Writer) !void {
    const e = environ orelse return;
    const codex_home = if (e.get("CODEX_HOME")) |h| try gpa.dupe(u8, h) else blk: {
        const home = e.get("HOME") orelse e.get("USERPROFILE") orelse return;
        break :blk try std.fs.path.join(gpa, &.{ home, ".codex" });
    };
    defer gpa.free(codex_home);
    const p = try std.fs.path.join(gpa, &.{ codex_home, "models_cache.json" });
    defer gpa.free(p);
    const raw = std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(2 * 1024 * 1024)) catch return;
    defer gpa.free(raw);
    var parsed = std.json.parseFromSlice(std.json.Value, gpa, raw, .{}) catch return;
    defer parsed.deinit();
    for (json_util.getObjArray(parsed.value, "models") orelse return) |m| {
        const slug = json_util.getObjString(m, "slug") orelse continue;
        const vis = json_util.getObjString(m, "visibility") orelse "list";
        if (!std.mem.eql(u8, vis, "list")) continue;
        const name = json_util.getObjString(m, "display_name") orelse slug;
        try w.writeAll(",{\"id\":");
        try json_util.writeJsonString(w, slug);
        try w.writeAll(",\"label\":");
        try json_util.writeJsonString(w, name);
        try w.writeByte('}');
    }
}

/// Everything needed to build one headless turn.
pub const TurnSpec = struct {
    provider: Provider,
    kind: Kind,
    model: []const u8,
    /// "" = CLI default; otherwise low | medium | high | xhigh | max.
    effort: []const u8 = "",
    /// Provider conversation id to resume; empty on the first turn.
    resume_id: []const u8,
    /// Fresh UUID for providers that let us choose the id up front (Claude, Gemini).
    new_session_id: []const u8,
    prompt: []const u8,
    /// Claude: path of an MCP config JSON file.
    mcp_config_path: []const u8,
    /// Absolute path of the b2course binary + dirs its MCP server should use.
    b2course_exe: []const u8,
    mcp_courses_dir: []const u8,
    plugins_dir: []const u8,
    sources_dir: []const u8,
    data_dir: []const u8 = "",
    /// Gemini tutor: extra read-only directory (the course) outside the session cwd.
    include_dir: []const u8 = "",
    /// Extra writable folder (an Edit session's plugins/ draft) next to the course draft.
    extra_write_dir: []const u8 = "",
};

fn tomlString(gpa: Allocator, s: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    try aw.writer.writeByte('"');
    for (s) |c| switch (c) {
        '"' => try aw.writer.writeAll("\\\""),
        '\\' => try aw.writer.writeAll("\\\\"),
        '\n' => try aw.writer.writeAll("\\n"),
        else => try aw.writer.writeByte(c),
    };
    try aw.writer.writeByte('"');
    return aw.toOwnedSlice();
}

/// Builds argv into `out`; every string appended is owned by `arena`.
pub fn buildArgv(arena: Allocator, spec: TurnSpec, out: *std.ArrayList([]const u8)) !void {
    const a = arena;
    switch (spec.provider) {
        .claude => {
            try out.appendSlice(a, &.{ "claude", "-p", "--output-format", "stream-json", "--verbose" });
            if (spec.resume_id.len > 0) {
                try out.appendSlice(a, &.{ "--resume", spec.resume_id });
            } else {
                try out.appendSlice(a, &.{ "--session-id", spec.new_session_id });
            }
            try out.appendSlice(a, &.{ "--mcp-config", spec.mcp_config_path, "--strict-mcp-config" });
            switch (spec.kind) {
                // --restricted: no code-running tools, user hooks/plugins/settings are not loaded (faster,
                // fewer tokens), file tools are confined to the working folder. --tools keeps the tool
                // schema list minimal so every turn carries less overhead.
                .tutor => try out.appendSlice(a, &.{
                    "--restricted",
                    "--tools",           "Read,Glob,Grep",
                    "--permission-mode", "default",
                    "--allowedTools",    "Read,Glob,Grep,mcp__b2course__get_ledger,mcp__b2course__get_chapter,mcp__b2course__report_limitation",
                }),
                .author, .plugin => try out.appendSlice(a, &.{
                    "--restricted",
                    "--tools",           "Read,Glob,Grep,Edit,Write",
                    "--permission-mode", "acceptEdits",
                    "--allowedTools",    "Read,Glob,Grep,Edit,Write,mcp__b2course",
                }),
            }
            if (spec.extra_write_dir.len > 0) try out.appendSlice(a, &.{ "--add-dir", spec.extra_write_dir });
            if (spec.model.len > 0) try out.appendSlice(a, &.{ "--model", spec.model });
            if (spec.effort.len > 0) try out.appendSlice(a, &.{ "--effort", spec.effort });
            // "--" ends options: --allowedTools takes a variable-length list and would otherwise
            // swallow the prompt when no other flag follows it.
            try out.appendSlice(a, &.{ "--", spec.prompt });
        },
        .codex => {
            const sandbox = if (spec.kind != .tutor) "workspace-write" else "read-only";
            try out.appendSlice(a, &.{ "codex", "exec" });
            if (spec.resume_id.len > 0) try out.append(a, "resume");
            try out.appendSlice(a, &.{ "--json", "--skip-git-repo-check" });
            try out.appendSlice(a, &.{ "-c", try std.fmt.allocPrint(a, "sandbox_mode=\"{s}\"", .{sandbox}) });
            try out.appendSlice(a, &.{ "-c", "approval_policy=\"never\"" });
            if (spec.extra_write_dir.len > 0) {
                try out.appendSlice(a, &.{ "-c", try std.fmt.allocPrint(a, "sandbox_workspace_write.writable_roots=[{s}]", .{try tomlString(a, spec.extra_write_dir)}) });
            }
            try out.appendSlice(a, &.{ "-c", try std.fmt.allocPrint(a, "mcp_servers.b2course.command={s}", .{try tomlString(a, spec.b2course_exe)}) });
            const args_toml = try std.fmt.allocPrint(a, "mcp_servers.b2course.args=[\"mcp\",\"--courses-dir\",{s},\"--plugins-dir\",{s},\"--sources-dir\",{s},\"--data-dir\",{s}]", .{
                try tomlString(a, spec.mcp_courses_dir),
                try tomlString(a, spec.plugins_dir),
                try tomlString(a, spec.sources_dir),
                try tomlString(a, spec.data_dir),
            });
            try out.appendSlice(a, &.{ "-c", args_toml });
            if (spec.model.len > 0) try out.appendSlice(a, &.{ "-m", spec.model });
            if (spec.effort.len > 0) try out.appendSlice(a, &.{ "-c", try std.fmt.allocPrint(a, "model_reasoning_effort=\"{s}\"", .{spec.effort}) });
            if (spec.resume_id.len > 0) try out.append(a, spec.resume_id);
            try out.append(a, spec.prompt);
        },
        .gemini => {
            try out.appendSlice(a, &.{ "gemini", "-o", "stream-json", "--skip-trust", "--allowed-mcp-server-names", "b2course" });
            try out.appendSlice(a, &.{ "--approval-mode", if (spec.kind != .tutor) "auto_edit" else "plan" });
            // Each B2Course session has its own working folder, so "latest" is always this conversation.
            if (spec.resume_id.len > 0) try out.appendSlice(a, &.{ "--resume", "latest" });
            if (spec.include_dir.len > 0) try out.appendSlice(a, &.{ "--include-directories", spec.include_dir });
            if (spec.extra_write_dir.len > 0) try out.appendSlice(a, &.{ "--include-directories", spec.extra_write_dir });
            if (spec.model.len > 0) try out.appendSlice(a, &.{ "-m", spec.model });
            try out.appendSlice(a, &.{ "-p", spec.prompt });
        },
    }
}

/// Gemini reads MCP servers and auth type from `<cwd>/.gemini/settings.json`. We pin auth to the
/// API key so Gemini never uses Google-account sign-in for this app.
pub fn writeGeminiWorkspaceSettings(gpa: Allocator, io: std.Io, cwd: []const u8, spec: TurnSpec) !void {
    const dir = try std.fs.path.join(gpa, &.{ cwd, ".gemini" });
    defer gpa.free(dir);
    try std.Io.Dir.cwd().createDirPath(io, dir);
    const p = try std.fs.path.join(gpa, &.{ dir, "settings.json" });
    defer gpa.free(p);
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"security\":{\"auth\":{\"selectedType\":\"gemini-api-key\"}},\"mcpServers\":{\"b2course\":{\"command\":");
    try json_util.writeJsonString(w, spec.b2course_exe);
    try w.writeAll(",\"args\":[\"mcp\",\"--courses-dir\",");
    try json_util.writeJsonString(w, spec.mcp_courses_dir);
    try w.writeAll(",\"--plugins-dir\",");
    try json_util.writeJsonString(w, spec.plugins_dir);
    try w.writeAll(",\"--sources-dir\",");
    try json_util.writeJsonString(w, spec.sources_dir);
    try w.writeAll(",\"--data-dir\",");
    try json_util.writeJsonString(w, spec.data_dir);
    try w.writeAll("]}}}\n");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = aw.writer.buffered() });
}

pub fn writeClaudeMcpConfig(gpa: Allocator, io: std.Io, path: []const u8, spec: TurnSpec) !void {
    if (std.fs.path.dirname(path)) |d| try std.Io.Dir.cwd().createDirPath(io, d);
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"mcpServers\":{\"b2course\":{\"command\":");
    try json_util.writeJsonString(w, spec.b2course_exe);
    try w.writeAll(",\"args\":[\"mcp\",\"--courses-dir\",");
    try json_util.writeJsonString(w, spec.mcp_courses_dir);
    try w.writeAll(",\"--plugins-dir\",");
    try json_util.writeJsonString(w, spec.plugins_dir);
    try w.writeAll(",\"--sources-dir\",");
    try json_util.writeJsonString(w, spec.sources_dir);
    try w.writeAll(",\"--data-dir\",");
    try json_util.writeJsonString(w, spec.data_dir);
    try w.writeAll("]}}}\n");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = aw.writer.buffered() });
}

test "codex resume argv keeps options before positionals" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var argv: std.ArrayList([]const u8) = .empty;
    try buildArgv(a, .{
        .provider = .codex,
        .kind = .tutor,
        .model = "",
        .resume_id = "thread-1",
        .new_session_id = "",
        .prompt = "hi",
        .mcp_config_path = "",
        .b2course_exe = "/x/b2course",
        .mcp_courses_dir = "/c",
        .plugins_dir = "/p",
        .sources_dir = "/s",
    }, &argv);
    try std.testing.expectEqualStrings("resume", argv.items[2]);
    try std.testing.expectEqualStrings("thread-1", argv.items[argv.items.len - 2]);
    try std.testing.expectEqualStrings("hi", argv.items[argv.items.len - 1]);
}
