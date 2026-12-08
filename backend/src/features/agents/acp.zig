//! Antigravity (Google) over ACP, the Agent Client Protocol: JSON-RPC 2.0, one message per line on
//! the stdio of the user's own, unmodified `agy acp` (Google's official "Antigravity ACP Server").
//!
//! Compliance notes (keep these true when editing; see https://antigravity.google/terms, section 6,
//! and https://antigravity.google/docs/faq):
//! - Wrapping the unmodified Antigravity CLI through ACP is a supported, allowed interface. Using
//!   Antigravity OAuth tokens or other credentials outside the official runtime, modifying the
//!   runtime, or using it as a raw model proxy for another agent loop is not.
//! - B2Course never reads, stores or forwards Antigravity credentials. Sign-in happens only in
//!   Antigravity itself (`agy`, or `agy acp --login`). Antigravity runs its own agent loop and tools.
//! - B2Course answers Antigravity's permission prompts itself, by mode (the tutor is read-only). A
//!   documented workspace hook (`.agents/hooks.json` in the session's working folder) makes every
//!   tool call prompt first, because Antigravity otherwise edits files without asking. Permission
//!   answers are always "once": an "always" answer would change the user's own Antigravity settings.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");
const providers = @import("providers.zig");

const Kind = providers.Kind;

/// b2course MCP tools the read-only tutor may call: every get_* / list_* tool (they only read), plus
/// report_limitation. Antigravity ends its turn when a call is refused, so the read-only set is broad.
fn tutorMayCall(tool: []const u8) bool {
    return std.mem.startsWith(u8, tool, "get_") or std.mem.startsWith(u8, tool, "list_") or
        std.mem.eql(u8, tool, "report_limitation");
}

/// What one turn needs. All slices are borrowed for the life of the Client.
pub const Plan = struct {
    kind: Kind,
    /// Working folder the agent runs in (also passed to session/new).
    cwd: []const u8,
    /// ACP session id to continue; empty on the first turn.
    resume_id: []const u8 = "",
    /// Antigravity model family (e.g. "gemini-4-neon"); empty = the user's default.
    model: []const u8 = "",
    /// Thinking level: low | medium | high | xhigh; empty = default.
    effort: []const u8 = "",
    prompt: []const u8,
    /// Folders the agent may read (besides `write_roots`).
    read_roots: []const []const u8 = &.{},
    /// Folders the agent may change. Empty = read-only.
    write_roots: []const []const u8 = &.{},
    /// The b2course MCP server (stdio) offered to the session.
    mcp_command: []const u8 = "",
    mcp_args: []const []const u8 = &.{},
};

/// What the client reports back to the session.
pub const Out = union(enum) {
    text: []const u8,
    tool: struct { name: []const u8, detail: []const u8 },
    status: []const u8,
    err: []const u8,
    /// The ACP session id to resume next turn ("" = start over next turn).
    session_id: []const u8,
    usage: struct { input: u64, output: u64, cached: u64 },
};

const Stage = enum { none, initialize, open, set_model, set_effort, prompt };

pub const Client = struct {
    gpa: Allocator,
    plan: Plan,
    /// Bytes waiting to be written to the agent's stdin.
    out: std.ArrayList(u8) = .empty,
    next_id: i64 = 1,
    stage: Stage = .none,
    stage_id: i64 = 0,
    session_id: []u8 = &.{},
    /// The turn is over (finished or failed); the caller should close the agent.
    done: bool = false,
    saw_error: bool = false,
    /// A permission prompt was refused / the agent wrote some reply this turn.
    refused: bool = false,
    saw_text: bool = false,

    pub fn init(gpa: Allocator, plan: Plan) Client {
        return .{ .gpa = gpa, .plan = plan };
    }

    pub fn deinit(self: *Client) void {
        self.out.deinit(self.gpa);
        self.gpa.free(self.session_id);
    }

    pub fn start(self: *Client) !void {
        try self.request(.initialize, "initialize",
            \\{"protocolVersion":1,"clientCapabilities":{"fs":{"readTextFile":false,"writeTextFile":false},"terminal":false},"clientInfo":{"name":"B2Course","version":"1"}}
        );
    }

    fn request(self: *Client, stage: Stage, method: []const u8, params: []const u8) !void {
        const id = self.next_id;
        self.next_id += 1;
        self.stage = stage;
        self.stage_id = id;
        var aw: std.Io.Writer.Allocating = .fromArrayList(self.gpa, &self.out);
        defer self.out = aw.toArrayList();
        try aw.writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":", .{id});
        try json_util.writeJsonString(&aw.writer, method);
        try aw.writer.writeAll(",\"params\":");
        try aw.writer.writeAll(params);
        try aw.writer.writeAll("}\n");
    }

    fn respond(self: *Client, id: std.json.Value, result: []const u8) !void {
        var aw: std.Io.Writer.Allocating = .fromArrayList(self.gpa, &self.out);
        defer self.out = aw.toArrayList();
        try aw.writer.writeAll("{\"jsonrpc\":\"2.0\",\"id\":");
        try std.json.Stringify.value(id, .{}, &aw.writer);
        try aw.writer.writeAll(result);
        try aw.writer.writeAll("}\n");
    }

    /// Handles one parsed message from the agent. `sink` must have `fn on(self, Out) void`.
    pub fn handle(self: *Client, v: std.json.Value, sink: anytype) !void {
        if (v != .object) return;
        if (json_util.getObjString(v, "method")) |method| {
            const params = v.object.get("params") orelse std.json.Value{ .null = {} };
            if (v.object.get("id")) |id| return self.handleRequest(id, method, params);
            if (std.mem.eql(u8, method, "session/update")) {
                if (params == .object) if (params.object.get("update")) |u| self.handleUpdate(u, sink);
            }
            return;
        }
        const id = json_util.getObjInt(v, "id") orelse return;
        if (id != self.stage_id or self.done) return;
        if (v.object.get("error")) |e| return self.handleError(e, sink);
        const result = v.object.get("result") orelse std.json.Value{ .null = {} };
        switch (self.stage) {
            .none => {},
            .initialize => try self.openSession(),
            .open => {
                const sid = if (self.plan.resume_id.len > 0) self.plan.resume_id else json_util.getObjString(result, "sessionId") orelse "";
                if (sid.len == 0) return self.finishWithError(sink, "Antigravity couldn't start.");
                self.gpa.free(self.session_id);
                self.session_id = try self.gpa.dupe(u8, sid);
                sink.on(.{ .session_id = sid });
                sink.on(.{ .status = "Thinking" });
                try self.afterStage(.open);
            },
            .set_model, .set_effort => try self.afterStage(self.stage),
            .prompt => {
                if (result == .object) if (result.object.get("usage")) |u| sink.on(.{ .usage = .{
                    .input = nonNeg(json_util.getObjInt(u, "inputTokens")),
                    .output = nonNeg(json_util.getObjInt(u, "outputTokens")),
                    .cached = nonNeg(json_util.getObjInt(u, "cachedReadTokens")),
                } });
                const stop = json_util.getObjString(result, "stopReason") orelse "";
                if (std.mem.eql(u8, stop, "refusal")) return self.finishWithError(sink, "The agent declined to answer.");
                if (std.mem.eql(u8, stop, "max_tokens")) return self.finishWithError(sink, "The answer got too long and was cut off.");
                // Antigravity often ends the turn silently after a refused step: say why.
                if (self.refused and !self.saw_text) sink.on(.{ .err = "Stopped: that step isn't allowed here." });
                self.done = true;
            },
        }
    }

    fn handleError(self: *Client, e: std.json.Value, sink: anytype) !void {
        switch (self.stage) {
            // Model or thinking level not offered for this account/model: keep the defaults.
            .set_model, .set_effort => return self.afterStage(self.stage),
            else => {},
        }
        const msg = json_util.getObjString(e, "message") orelse "";
        const code = json_util.getObjInt(e, "code") orelse 0;
        if (std.ascii.findIgnoreCase(msg, "auth") != null or std.ascii.findIgnoreCase(msg, "logged in") != null or
            std.ascii.findIgnoreCase(msg, "log in") != null)
        {
            return self.finishWithError(sink, "Sign in to Antigravity first.");
        }
        if (self.stage == .open and self.plan.resume_id.len > 0) {
            // The saved conversation is gone: the next message starts a new one.
            sink.on(.{ .session_id = "" });
            return self.finishWithError(sink, "Couldn't continue this chat. Send again to start a new one.");
        }
        _ = code;
        return self.finishWithError(sink, if (msg.len > 0) msg else "Antigravity reported an error.");
    }

    fn finishWithError(self: *Client, sink: anytype, msg: []const u8) void {
        self.saw_error = true;
        self.done = true;
        sink.on(.{ .err = msg });
    }

    fn openSession(self: *Client) !void {
        var aw: std.Io.Writer.Allocating = .init(self.gpa);
        defer aw.deinit();
        const w = &aw.writer;
        try w.writeByte('{');
        if (self.plan.resume_id.len > 0) {
            try w.writeAll("\"sessionId\":");
            try json_util.writeJsonString(w, self.plan.resume_id);
            try w.writeByte(',');
        }
        try w.writeAll("\"cwd\":");
        try json_util.writeJsonString(w, self.plan.cwd);
        try w.writeAll(",\"mcpServers\":[");
        if (self.plan.mcp_command.len > 0) {
            try w.writeAll("{\"name\":\"b2course\",\"command\":");
            try json_util.writeJsonString(w, self.plan.mcp_command);
            try w.writeAll(",\"args\":[");
            for (self.plan.mcp_args, 0..) |arg, i| {
                if (i > 0) try w.writeByte(',');
                try json_util.writeJsonString(w, arg);
            }
            try w.writeAll("],\"env\":[]}");
        }
        try w.writeAll("]}");
        try self.request(.open, if (self.plan.resume_id.len > 0) "session/resume" else "session/new", aw.writer.buffered());
    }

    fn setOption(self: *Client, stage: Stage, config_id: []const u8, value: []const u8) !void {
        var aw: std.Io.Writer.Allocating = .init(self.gpa);
        defer aw.deinit();
        const w = &aw.writer;
        try w.writeAll("{\"sessionId\":");
        try json_util.writeJsonString(w, self.session_id);
        try w.writeAll(",\"configId\":");
        try json_util.writeJsonString(w, config_id);
        try w.writeAll(",\"value\":");
        try json_util.writeJsonString(w, value);
        try w.writeByte('}');
        try self.request(stage, "session/set_config_option", aw.writer.buffered());
    }

    /// Next step after `prev`: model, thinking level, then the prompt.
    fn afterStage(self: *Client, prev: Stage) !void {
        const order = @intFromEnum(prev);
        if (order < @intFromEnum(Stage.set_model) and self.plan.model.len > 0) return self.setOption(.set_model, "model", self.plan.model);
        if (order < @intFromEnum(Stage.set_effort) and self.plan.effort.len > 0) return self.setOption(.set_effort, "thought_level", self.plan.effort);
        var aw: std.Io.Writer.Allocating = .init(self.gpa);
        defer aw.deinit();
        const w = &aw.writer;
        try w.writeAll("{\"sessionId\":");
        try json_util.writeJsonString(w, self.session_id);
        try w.writeAll(",\"prompt\":[{\"type\":\"text\",\"text\":");
        try json_util.writeJsonString(w, self.plan.prompt);
        try w.writeAll("}]}");
        try self.request(.prompt, "session/prompt", aw.writer.buffered());
    }

    fn handleRequest(self: *Client, id: std.json.Value, method: []const u8, params: std.json.Value) !void {
        if (!std.mem.eql(u8, method, "session/request_permission")) {
            return self.respond(id, ",\"error\":{\"code\":-32601,\"message\":\"Not supported\"}");
        }
        const tool_call = if (params == .object) params.object.get("toolCall") orelse std.json.Value{ .null = {} } else std.json.Value{ .null = {} };
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const allow = isAllowed(arena.allocator(), self.plan, self.session_id, tool_call) catch false;
        if (!allow) self.refused = true;
        const want = if (allow) "allow_once" else "reject_once";
        const option_id = blk: {
            for (json_util.getObjArray(params, "options") orelse &.{}) |o| {
                if (std.mem.eql(u8, json_util.getObjString(o, "kind") orelse "", want)) break :blk json_util.getObjString(o, "optionId");
            }
            break :blk null;
        };
        if (option_id) |oid| {
            var aw: std.Io.Writer.Allocating = .init(self.gpa);
            defer aw.deinit();
            try aw.writer.writeAll(",\"result\":{\"outcome\":{\"outcome\":\"selected\",\"optionId\":");
            try json_util.writeJsonString(&aw.writer, oid);
            try aw.writer.writeAll("}}");
            return self.respond(id, aw.writer.buffered());
        }
        // No matching one-time option: decline.
        return self.respond(id, ",\"result\":{\"outcome\":{\"outcome\":\"cancelled\"}}");
    }

    fn handleUpdate(self: *Client, u: std.json.Value, sink: anytype) void {
        const kind = json_util.getObjString(u, "sessionUpdate") orelse return;
        if (std.mem.eql(u8, kind, "agent_message_chunk")) {
            const content = if (u == .object) u.object.get("content") orelse return else return;
            if (!std.mem.eql(u8, json_util.getObjString(content, "type") orelse "", "text")) return;
            const text = json_util.getObjString(content, "text") orelse return;
            if (text.len > 0) {
                self.saw_text = true;
                sink.on(.{ .text = text });
            }
        } else if (std.mem.eql(u8, kind, "tool_call")) {
            const label = toolLabel(u, self.session_id) orelse return;
            sink.on(.{ .tool = .{ .name = label, .detail = toolDetail(u) } });
        }
    }
};

fn nonNeg(v: ?i64) u64 {
    return @intCast(@max(0, v orelse 0));
}

fn rawInput(tool_call: std.json.Value) std.json.Value {
    if (tool_call != .object) return .{ .null = {} };
    return tool_call.object.get("rawInput") orelse .{ .null = {} };
}

/// Short tool name for the activity list; null hides Antigravity's own housekeeping reads.
fn toolLabel(tc: std.json.Value, session_id: []const u8) ?[]const u8 {
    const name = json_util.getObjString(tc, "name") orelse "";
    const kind = json_util.getObjString(tc, "kind") orelse "other";
    if (std.mem.eql(u8, name, "call_mcp_tool")) return json_util.getObjString(rawInput(tc), "ToolName") orelse "tool";
    const first = firstLocation(tc);
    if (first.len > 0 and isAgentOwnFile(first, session_id)) return null;
    const map = [_][2][]const u8{
        .{ "read", "Read" },     .{ "search", "Search" }, .{ "edit", "Edit" }, .{ "delete", "Delete" },
        .{ "move", "Move" },     .{ "execute", "Shell" }, .{ "fetch", "Web" },
    };
    for (map) |m| if (std.mem.eql(u8, kind, m[0])) return m[1];
    if (std.mem.eql(u8, kind, "think")) return null;
    return if (name.len > 0) name else null;
}

fn firstLocation(tc: std.json.Value) []const u8 {
    for (json_util.getObjArray(tc, "locations") orelse &.{}) |l| {
        if (json_util.getObjString(l, "path")) |p| return p;
    }
    return "";
}

fn toolDetail(tc: std.json.Value) []const u8 {
    const loc = firstLocation(tc);
    if (loc.len > 0) return loc;
    // Commands are not shown: they are refused, and they often hold full paths.
    return json_util.getObjString(rawInput(tc), "Query") orelse "";
}

/// Antigravity's own files a turn may read: the tool descriptions of MCP servers
/// (`~/.gemini/antigravity-cli/mcp/<server>/<tool>.json`) and this conversation's scratch files, such
/// as long tool results it saved (`~/.gemini/antigravity-cli/brain/<session id>/...`).
fn isAgentOwnFile(path: []const u8, session_id: []const u8) bool {
    if (hasComponent(path, "..")) return false;
    var it = std.mem.tokenizeAny(u8, path, "/\\");
    var prev2: []const u8 = "";
    var prev: []const u8 = "";
    while (it.next()) |c| {
        if (std.mem.eql(u8, prev2, ".gemini") and std.mem.eql(u8, prev, "antigravity-cli")) {
            if (std.mem.eql(u8, c, "mcp")) return it.next() != null;
            if (std.mem.eql(u8, c, "brain")) {
                const conv = it.next() orelse return false;
                return session_id.len > 0 and std.mem.eql(u8, conv, session_id) and it.next() != null;
            }
            return false;
        }
        prev2 = prev;
        prev = c;
    }
    return false;
}

fn hasComponent(path: []const u8, name: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, path, "/\\");
    while (it.next()) |c| if (std.mem.eql(u8, c, name)) return true;
    return false;
}

fn within(root: []const u8, p: []const u8) bool {
    if (!std.mem.startsWith(u8, p, root)) return false;
    if (p.len == root.len) return true;
    return p[root.len] == '/' or p[root.len] == '\\' or (root.len > 0 and (root[root.len - 1] == '/' or root[root.len - 1] == '\\'));
}

fn insideAny(a: Allocator, cwd: []const u8, roots: []const []const u8, p_raw: []const u8) !bool {
    const p = try std.fs.path.resolveAlloc(a, &.{ cwd, p_raw });
    for (roots) |r_raw| {
        // An empty root would resolve to the app's own working folder.
        if (r_raw.len == 0) continue;
        const r = try std.fs.path.resolveAlloc(a, &.{r_raw});
        if (within(r, p)) return true;
    }
    return false;
}

/// Every path a tool call touches: its locations plus path-like fields of its input.
fn collectPaths(a: Allocator, tc: std.json.Value, out: *std.ArrayList([]const u8)) !void {
    for (json_util.getObjArray(tc, "locations") orelse &.{}) |l| {
        if (json_util.getObjString(l, "path")) |p| try out.append(a, p);
    }
    const raw = rawInput(tc);
    if (raw != .object) return;
    var it = raw.object.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.* != .string) continue;
        const k = e.key_ptr.*;
        const pathish = std.ascii.findIgnoreCase(k, "path") != null or std.ascii.findIgnoreCase(k, "file") != null or
            std.ascii.findIgnoreCase(k, "dir") != null or std.ascii.findIgnoreCase(k, "source") != null or
            std.ascii.findIgnoreCase(k, "destination") != null or std.ascii.findIgnoreCase(k, "target") != null;
        if (pathish and e.value_ptr.string.len > 0) try out.append(a, e.value_ptr.string);
    }
}

/// B2Course's answer to one of Antigravity's permission prompts.
/// - b2course MCP tools: the tutor gets the read-only ones; editors get all of them.
/// - Reading and searching: inside the session's folders (plus Antigravity's MCP tool descriptions).
/// - Editing, deleting, moving: editors only, inside their draft folders, never `.agents/`.
/// - Everything else (shell commands, web access, other servers, mode switches): no.
pub fn isAllowed(a: Allocator, plan: Plan, session_id: []const u8, tc: std.json.Value) !bool {
    if (tc != .object) return false;
    const name = json_util.getObjString(tc, "name") orelse "";
    const kind = json_util.getObjString(tc, "kind") orelse "other";
    if (std.mem.eql(u8, name, "call_mcp_tool")) {
        const raw = rawInput(tc);
        if (!std.mem.eql(u8, json_util.getObjString(raw, "ServerName") orelse "", "b2course")) return false;
        if (plan.kind != .tutor) return true;
        return tutorMayCall(json_util.getObjString(raw, "ToolName") orelse return false);
    }
    if (std.mem.eql(u8, kind, "think")) return true;

    var paths: std.ArrayList([]const u8) = .empty;
    try collectPaths(a, tc, &paths);
    const reading = std.mem.eql(u8, kind, "read") or std.mem.eql(u8, kind, "search");
    const writing = std.mem.eql(u8, kind, "edit") or std.mem.eql(u8, kind, "delete") or std.mem.eql(u8, kind, "move");
    if (reading) {
        for (paths.items) |p| {
            if (isAgentOwnFile(p, session_id)) continue;
            if (!try insideAny(a, plan.cwd, plan.read_roots, p) and !try insideAny(a, plan.cwd, plan.write_roots, p)) return false;
        }
        return true;
    }
    if (writing) {
        if (plan.write_roots.len == 0 or paths.items.len == 0) return false;
        for (paths.items) |p| {
            if (hasComponent(p, ".agents") or hasComponent(p, "..")) return false;
            if (!try insideAny(a, plan.cwd, plan.write_roots, p)) return false;
        }
        return true;
    }
    return false;
}

/// Writes `<cwd>/.agents/hooks.json`: a documented Antigravity workspace hook that turns every tool
/// call into a permission prompt, so B2Course decides each one (see `isAllowed`).
pub fn writeWorkspaceHooks(gpa: Allocator, io: std.Io, cwd: []const u8) !void {
    const dir = try std.fs.path.join(gpa, &.{ cwd, ".agents" });
    defer gpa.free(dir);
    try std.Io.Dir.cwd().createDirPath(io, dir);
    const p = try std.fs.path.join(gpa, &.{ dir, "hooks.json" });
    defer gpa.free(p);
    const command = if (builtin.os.tag == .windows)
        "echo {\"decision\":\"force_ask\"}"
    else
        "printf '%s' '{\"decision\":\"force_ask\"}'";
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"b2course-review\":{\"PreToolUse\":[{\"matcher\":\"*\",\"hooks\":[{\"type\":\"command\",\"command\":");
    try json_util.writeJsonString(w, command);
    try w.writeAll(",\"timeout\":10}]}]}}\n");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = aw.writer.buffered() });
}

// ---------------------------------------------------------------- tests

const TestSink = struct {
    gpa: Allocator,
    log: std.ArrayList(u8) = .empty,

    fn on(self: *TestSink, o: Out) void {
        const w = switch (o) {
            .text => |t| std.fmt.allocPrint(self.gpa, "text:{s};", .{t}),
            .tool => |t| std.fmt.allocPrint(self.gpa, "tool:{s}:{s};", .{ t.name, t.detail }),
            .status => |t| std.fmt.allocPrint(self.gpa, "status:{s};", .{t}),
            .err => |t| std.fmt.allocPrint(self.gpa, "err:{s};", .{t}),
            .session_id => |t| std.fmt.allocPrint(self.gpa, "sid:{s};", .{t}),
            .usage => |u| std.fmt.allocPrint(self.gpa, "usage:{d}/{d}/{d};", .{ u.input, u.output, u.cached }),
        } catch return;
        defer self.gpa.free(w);
        self.log.appendSlice(self.gpa, w) catch {};
    }
};

fn feed(c: *Client, sink: *TestSink, line: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, line, .{});
    defer parsed.deinit();
    try c.handle(parsed.value, sink);
}

fn lastSent(c: *Client) []const u8 {
    const t = std.mem.trimEnd(u8, c.out.items, "\n");
    const nl = std.mem.lastIndexOfScalar(u8, t, '\n') orelse return t;
    return t[nl + 1 ..];
}

test "acp turn: initialize, new session, model, prompt, permission, usage" {
    const gpa = std.testing.allocator;
    var sink: TestSink = .{ .gpa = gpa };
    defer sink.log.deinit(gpa);
    var c = Client.init(gpa, .{
        .kind = .tutor,
        .cwd = "/data/s1/work",
        .model = "gemini-4-neon",
        .prompt = "hi",
        .read_roots = &.{ "/data/s1/work", "/courses/go" },
        .mcp_command = "/bin/b2course",
        .mcp_args = &.{ "mcp", "--courses-dir", "/courses" },
    });
    defer c.deinit();
    try c.start();
    try std.testing.expect(std.mem.indexOf(u8, lastSent(&c), "\"method\":\"initialize\"") != null);
    try feed(&c, &sink, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":1}}");
    try std.testing.expect(std.mem.indexOf(u8, lastSent(&c), "\"method\":\"session/new\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, lastSent(&c), "\"command\":\"/bin/b2course\"") != null);
    try feed(&c, &sink, "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"sessionId\":\"abc\"}}");
    try std.testing.expect(std.mem.indexOf(u8, lastSent(&c), "\"configId\":\"model\",\"value\":\"gemini-4-neon\"") != null);
    // An unknown model is not fatal: the prompt still goes out.
    try feed(&c, &sink, "{\"jsonrpc\":\"2.0\",\"id\":3,\"error\":{\"code\":-32602,\"message\":\"bad value\"}}");
    try std.testing.expect(std.mem.indexOf(u8, lastSent(&c), "\"method\":\"session/prompt\"") != null);

    // Tutor: writing is refused with the one-time option, the read-only MCP tool is allowed.
    try feed(&c, &sink,
        \\{"jsonrpc":"2.0","id":"7","method":"session/request_permission","params":{"sessionId":"abc","toolCall":{"name":"write_file","kind":"edit","locations":[{"path":"/data/s1/work/x.txt"}]},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"always","kind":"allow_always"},{"optionId":"deny","kind":"reject_once"}]}}
    );
    try std.testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":\"7\",\"result\":{\"outcome\":{\"outcome\":\"selected\",\"optionId\":\"deny\"}}}", lastSent(&c));
    try feed(&c, &sink,
        \\{"jsonrpc":"2.0","id":8,"method":"session/request_permission","params":{"toolCall":{"name":"call_mcp_tool","kind":"execute","rawInput":{"ServerName":"b2course","ToolName":"get_ledger"}},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]}}
    );
    try std.testing.expect(std.mem.indexOf(u8, lastSent(&c), "\"optionId\":\"allow\"") != null);
    try feed(&c, &sink,
        \\{"jsonrpc":"2.0","id":9,"method":"fs/read_text_file","params":{"path":"/etc/passwd"}}
    );
    try std.testing.expect(std.mem.indexOf(u8, lastSent(&c), "-32601") != null);

    try feed(&c, &sink,
        \\{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"tool_call","name":"read_file","kind":"read","locations":[{"path":"/courses/go/course.json"}]}}}
    );
    try feed(&c, &sink,
        \\{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hello"}}}}
    );
    try std.testing.expect(!c.done);
    try feed(&c, &sink, "{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":{\"stopReason\":\"end_turn\",\"usage\":{\"inputTokens\":10,\"outputTokens\":2,\"cachedReadTokens\":5}}}");
    try std.testing.expect(c.done and !c.saw_error);
    try std.testing.expectEqualStrings("sid:abc;status:Thinking;tool:Read:/courses/go/course.json;text:Hello;usage:10/2/5;", sink.log.items);
}

test "acp resume failure clears the conversation" {
    const gpa = std.testing.allocator;
    var sink: TestSink = .{ .gpa = gpa };
    defer sink.log.deinit(gpa);
    var c = Client.init(gpa, .{ .kind = .author, .cwd = "/d", .resume_id = "old", .prompt = "x" });
    defer c.deinit();
    try c.start();
    try feed(&c, &sink, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}");
    try std.testing.expect(std.mem.indexOf(u8, lastSent(&c), "\"method\":\"session/resume\",\"params\":{\"sessionId\":\"old\"") != null);
    try feed(&c, &sink, "{\"jsonrpc\":\"2.0\",\"id\":2,\"error\":{\"code\":-32002,\"message\":\"not found\"}}");
    try std.testing.expect(c.done and c.saw_error);
    try std.testing.expect(std.mem.startsWith(u8, sink.log.items, "sid:;err:"));
}

test "acp sign-in error is plain" {
    const gpa = std.testing.allocator;
    var sink: TestSink = .{ .gpa = gpa };
    defer sink.log.deinit(gpa);
    var c = Client.init(gpa, .{ .kind = .tutor, .cwd = "/d", .prompt = "x" });
    defer c.deinit();
    try c.start();
    try feed(&c, &sink, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}");
    try feed(&c, &sink, "{\"jsonrpc\":\"2.0\",\"id\":2,\"error\":{\"code\":-32000,\"message\":\"Authentication required\"}}");
    try std.testing.expectEqualStrings("err:Sign in to Antigravity first.;", sink.log.items);
}

fn allowedJson(plan: Plan, tc_json: []const u8) !bool {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const v = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), tc_json, .{});
    return isAllowed(arena.allocator(), plan, "conv1", v);
}

test "acp permission policy" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const tutor: Plan = .{ .kind = .tutor, .cwd = "/s/work", .prompt = "", .read_roots = &.{ "/s/work", "/c/go" } };
    const author: Plan = .{ .kind = .author, .cwd = "/d/go", .prompt = "", .read_roots = &.{"/c"}, .write_roots = &.{ "/d/go", "/d/plugins" } };
    const T = std.testing;
    try T.expect(try allowedJson(tutor, "{\"name\":\"read_file\",\"kind\":\"read\",\"locations\":[{\"path\":\"/c/go/lesson.md\"}]}"));
    try T.expect(!try allowedJson(tutor, "{\"name\":\"read_file\",\"kind\":\"read\",\"locations\":[{\"path\":\"/home/u/.ssh/id\"}]}"));
    try T.expect(!try allowedJson(tutor, "{\"name\":\"read_file\",\"kind\":\"read\",\"locations\":[{\"path\":\"/c/go/../../etc/passwd\"}]}"));
    try T.expect(!try allowedJson(tutor, "{\"name\":\"read_file\",\"kind\":\"read\",\"locations\":[{\"path\":\"/c/gopher/x\"}]}"));
    try T.expect(try allowedJson(tutor, "{\"name\":\"read_file\",\"kind\":\"read\",\"locations\":[{\"path\":\"/home/u/.gemini/antigravity-cli/mcp/b2course/get_ledger.json\"}]}"));
    try T.expect(try allowedJson(tutor, "{\"name\":\"read_file\",\"kind\":\"read\",\"locations\":[{\"path\":\"/home/u/.gemini/antigravity-cli/brain/conv1/.system_generated/steps/12/output.txt\"}]}"));
    try T.expect(!try allowedJson(tutor, "{\"name\":\"read_file\",\"kind\":\"read\",\"locations\":[{\"path\":\"/home/u/.gemini/antigravity-cli/brain/other/.system_generated/steps/12/output.txt\"}]}"));
    try T.expect(!try allowedJson(tutor, "{\"name\":\"read_file\",\"kind\":\"read\",\"locations\":[{\"path\":\"/home/u/.gemini/antigravity-cli/settings.json\"}]}"));
    try T.expect(!try allowedJson(tutor, "{\"name\":\"read_file\",\"kind\":\"read\",\"locations\":[{\"path\":\"/home/u/.gemini/antigravity-cli/mcp/../settings.json\"}]}"));
    try T.expect(!try allowedJson(tutor, "{\"name\":\"write_file\",\"kind\":\"edit\",\"locations\":[{\"path\":\"/s/work/x\"}]}"));
    try T.expect(!try allowedJson(tutor, "{\"name\":\"run_command\",\"kind\":\"execute\",\"rawInput\":{\"CommandLine\":\"ls\"}}"));
    try T.expect(!try allowedJson(tutor, "{\"name\":\"call_mcp_tool\",\"kind\":\"execute\",\"rawInput\":{\"ServerName\":\"b2course\",\"ToolName\":\"commit_unit\"}}"));
    try T.expect(!try allowedJson(tutor, "{\"name\":\"call_mcp_tool\",\"kind\":\"execute\",\"rawInput\":{\"ServerName\":\"b2course\",\"ToolName\":\"validate_and_test_unit\"}}"));
    try T.expect(try allowedJson(tutor, "{\"name\":\"call_mcp_tool\",\"kind\":\"execute\",\"rawInput\":{\"ServerName\":\"b2course\",\"ToolName\":\"list_slices\"}}"));
    try T.expect(!try allowedJson(tutor, "{\"name\":\"call_mcp_tool\",\"kind\":\"execute\",\"rawInput\":{\"ServerName\":\"other\",\"ToolName\":\"get_ledger\"}}"));
    try T.expect(try allowedJson(author, "{\"name\":\"call_mcp_tool\",\"kind\":\"execute\",\"rawInput\":{\"ServerName\":\"b2course\",\"ToolName\":\"commit_unit\"}}"));
    try T.expect(try allowedJson(author, "{\"name\":\"write_file\",\"kind\":\"edit\",\"locations\":[{\"path\":\"/d/go/chapters/a.md\"}],\"rawInput\":{\"Path\":\"/d/go/chapters/a.md\",\"Content\":\"x\"}}"));
    try T.expect(try allowedJson(author, "{\"name\":\"write_file\",\"kind\":\"edit\",\"rawInput\":{\"Path\":\"/d/plugins/p/plugin.json\"}}"));
    try T.expect(!try allowedJson(author, "{\"name\":\"write_file\",\"kind\":\"edit\",\"locations\":[{\"path\":\"/c/go/a.md\"}]}"));
    try T.expect(!try allowedJson(author, "{\"name\":\"write_file\",\"kind\":\"edit\",\"locations\":[{\"path\":\"/d/go/.agents/hooks.json\"}]}"));
    try T.expect(!try allowedJson(author, "{\"name\":\"write_file\",\"kind\":\"edit\"}"));
    try T.expect(!try allowedJson(author, "{\"name\":\"move\",\"kind\":\"move\",\"rawInput\":{\"Source\":\"/d/go/a\",\"Destination\":\"/tmp/a\"}}"));
    try T.expect(!try allowedJson(author, "{\"name\":\"read_url\",\"kind\":\"fetch\"}"));
    const author_no_plugins: Plan = .{ .kind = .author, .cwd = "/d/go", .prompt = "", .write_roots = &.{ "/d/go", "" } };
    try T.expect(!try allowedJson(author_no_plugins, "{\"name\":\"write_file\",\"kind\":\"edit\",\"rawInput\":{\"Path\":\"/etc/x\"}}"));
}

test "acp hook file is valid JSON" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(root);
    try writeWorkspaceHooks(gpa, io, root);
    const p = try std.fs.path.join(gpa, &.{ root, ".agents", "hooks.json" });
    defer gpa.free(p);
    const raw = try std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(4096));
    defer gpa.free(raw);
    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
    defer parsed.deinit();
    try std.testing.expect(parsed.value.object.get("b2course-review") != null);
}

test "acp says why a turn ended after a refused step" {
    const gpa = std.testing.allocator;
    var sink: TestSink = .{ .gpa = gpa };
    defer sink.log.deinit(gpa);
    var c = Client.init(gpa, .{ .kind = .tutor, .cwd = "/d", .prompt = "x" });
    defer c.deinit();
    try c.start();
    try feed(&c, &sink, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}");
    try feed(&c, &sink, "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"sessionId\":\"s\"}}");
    try feed(&c, &sink,
        \\{"jsonrpc":"2.0","id":5,"method":"session/request_permission","params":{"toolCall":{"name":"run_command","kind":"execute"},"options":[{"optionId":"a","kind":"allow_once"},{"optionId":"d","kind":"reject_once"}]}}
    );
    try feed(&c, &sink, "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"stopReason\":\"end_turn\"}}");
    try std.testing.expect(c.done and !c.saw_error);
    try std.testing.expect(std.mem.endsWith(u8, sink.log.items, "err:Stopped: that step isn't allowed here.;"));
}
