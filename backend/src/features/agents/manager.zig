//! Agent sessions: persistent, resumable conversations with a local agent CLI.
//!
//! Two kinds:
//! - tutor:  read-only study companion that answers learner questions about the current step.
//! - author: edits a DRAFT copy of the course; the owner reviews changes and accepts or discards them.
//!
//! Token economy:
//! - One session per (course, kind, provider) is reused across turns (provider-side resume), so the
//!   course primer is sent once and later turns send only the new question + where the learner is.
//! - Agents read only the files they need; nothing is stuffed into the prompt up front.
//! - Sessions roll over to a fresh conversation after MAX_TURNS to keep context small.
const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const json_util = @import("../../core/json_util.zig");
const process_runner = @import("../../core/process_runner.zig");
const course_svc = @import("../courses/service.zig");
const ws_svc = @import("../workspaces/service.zig");
const providers = @import("providers.zig");
const acp = @import("acp.zig");

pub const Provider = providers.Provider;
pub const Kind = providers.Kind;

/// Target id used by plugin sessions: their draft/live folder is the whole plugins/ directory.
pub const PLUGINS_TARGET = "_plugins";

const MAX_TURNS_PER_SESSION: u32 = 30;

/// Sent once at the start of an Antigravity conversation: refused steps end its turn, so it is told
/// up front what it can't do; it otherwise links files as file:// URLs with full paths.
const ANTIGRAVITY_TUTOR_NOTE =
    \\You can't run shell commands or change files here; read and search files and use the b2course get_ and list_ tools instead.
    \\Mention files by their path inside the course, as plain text, never as file:// links or full paths.
    \\
    \\
;
const ANTIGRAVITY_EDITOR_NOTE =
    \\You can't run shell commands here; use your file tools and the b2course tools instead. Only change files inside the current folder (and the plugins folder, if one is named).
    \\Mention files by their path inside the folder, as plain text, never as file:// links or full paths.
    \\
    \\
;
const MAX_EVENTS_KEPT: usize = 3000;
const IDLE_TIMEOUT_MS: i64 = 15 * 60 * 1000;

const core_environ = @import("../../core/environ.zig");
const plugin_carry = @import("../plugins/carry.zig");

/// Called once from main with the process environment (used to build child environments).
pub fn setParentEnviron(env: *const std.process.Environ.Map) void {
    core_environ.set(env);
}

fn nowMs(io: std.Io) i64 {
    return @intCast(std.Io.Timestamp.now(io, .real).toMilliseconds());
}

fn newUuid(io: std.Io, out: *[36]u8) void {
    var b: [16]u8 = undefined;
    io.random(&b);
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    const hex = "0123456789abcdef";
    var j: usize = 0;
    for (b, 0..) |byte, i| {
        if (i == 4 or i == 6 or i == 8 or i == 10) {
            out[j] = '-';
            j += 1;
        }
        out[j] = hex[byte >> 4];
        out[j + 1] = hex[byte & 0x0f];
        j += 2;
    }
}

pub const Session = struct {
    id: []u8,
    course_id: []u8,
    kind: Kind,
    provider: Provider,
    model: []u8,
    effort: []u8,
    provider_session_id: []u8,
    title: []u8,
    created_ms: i64,
    updated_ms: i64,
    turn_count: u32 = 0,
    running: bool = false,
    cancel_requested: bool = false,
    last_error: []u8,
    input_tokens: u64 = 0,
    output_tokens: u64 = 0,
    cached_tokens: u64 = 0,
    cost_usd: f64 = 0,
    discarded_since_last_turn: bool = false,
    last_activity_ms: i64 = 0,
    events: std.ArrayList([]u8) = .empty,
    next_seq: u64 = 1,

    fn deinit(self: *Session, gpa: Allocator) void {
        gpa.free(self.id);
        gpa.free(self.course_id);
        gpa.free(self.model);
        gpa.free(self.effort);
        gpa.free(self.provider_session_id);
        gpa.free(self.title);
        gpa.free(self.last_error);
        for (self.events.items) |e| gpa.free(e);
        self.events.deinit(gpa);
    }

    fn setStr(gpa: Allocator, field: *[]u8, value: []const u8) void {
        const dup = gpa.dupe(u8, value) catch return;
        gpa.free(field.*);
        field.* = dup;
    }
};

pub const EventInput = struct {
    kind: []const u8, // user | text | tool | status | error | done | usage
    text: []const u8 = "",
    tool: []const u8 = "",
    detail: []const u8 = "",
    delta: bool = false,
};

pub const Manager = struct {
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    mutex: std.Io.Mutex = .init,
    sessions: std.ArrayList(*Session) = .empty,
    detect_cache: ?[]u8 = null,
    detect_cache_ms: i64 = 0,

    pub fn init(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig) Manager {
        var m: Manager = .{ .gpa = gpa, .io = io, .cfg = cfg };
        m.loadPersisted();
        return m;
    }

    pub fn deinit(self: *Manager) void {
        for (self.sessions.items) |s| {
            s.deinit(self.gpa);
            self.gpa.destroy(s);
        }
        self.sessions.deinit(self.gpa);
        if (self.detect_cache) |c| self.gpa.free(c);
    }

    pub fn agentsDir(self: *Manager, parts: []const []const u8) ![]u8 {
        var list: std.ArrayList([]const u8) = .empty;
        defer list.deinit(self.gpa);
        try list.appendSlice(self.gpa, &.{ self.cfg.data_dir, "agents" });
        try list.appendSlice(self.gpa, parts);
        return std.fs.path.join(self.gpa, list.items);
    }

    // ---------------------------------------------------------------- providers / settings

    pub fn providersJsonAlloc(self: *Manager, refresh: bool) ![]u8 {
        const now = nowMs(self.io);
        self.mutex.lockUncancelable(self.io);
        if (!refresh and self.detect_cache != null and now - self.detect_cache_ms < 60_000) {
            const copy = try self.gpa.dupe(u8, self.detect_cache.?);
            self.mutex.unlock(self.io);
            return copy;
        }
        self.mutex.unlock(self.io);

        var settings = try providers.Settings.load(self.gpa, self.io, self.cfg.data_dir);
        defer settings.deinit(self.gpa);

        var aw: std.Io.Writer.Allocating = .init(self.gpa);
        errdefer aw.deinit();
        const w = &aw.writer;
        try w.writeAll("{\"providers\":[");
        inline for (.{ Provider.claude, Provider.codex, Provider.antigravity }, 0..) |p, i| {
            if (i > 0) try w.writeByte(',');
            try providers.writeDetectionJson(self.gpa, self.io, p, settings, core_environ.get(), w);
        }
        try w.writeAll("],\"settings\":");
        try settings.writePublicJson(w);
        try w.writeByte('}');
        const out = try aw.toOwnedSlice();

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.detect_cache) |c| self.gpa.free(c);
        self.detect_cache = self.gpa.dupe(u8, out) catch null;
        self.detect_cache_ms = now;
        return out;
    }

    pub fn invalidateDetection(self: *Manager) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.detect_cache_ms = 0;
    }

    // ---------------------------------------------------------------- persistence

    fn sessionFilePath(self: *Manager, id: []const u8) ![]u8 {
        return self.agentsDir(&.{ "sessions", id, "session.json" });
    }

    fn persistLocked(self: *Manager, s: *Session) void {
        const p = self.sessionFilePath(s.id) catch return;
        defer self.gpa.free(p);
        if (std.fs.path.dirname(p)) |d| std.Io.Dir.cwd().createDirPath(self.io, d) catch return;
        var aw: std.Io.Writer.Allocating = .init(self.gpa);
        defer aw.deinit();
        self.writeSessionJson(s, &aw.writer, 0, true, true) catch return;
        std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = p, .data = aw.writer.buffered() }) catch {};
    }

    fn loadPersisted(self: *Manager) void {
        const dir_path = self.agentsDir(&.{"sessions"}) catch return;
        defer self.gpa.free(dir_path);
        var dir = std.Io.Dir.cwd().openDir(self.io, dir_path, .{ .iterate = true }) catch return;
        defer dir.close(self.io);
        var it = dir.iterate();
        while (it.next(self.io) catch null) |entry| {
            if (entry.kind != .directory) continue;
            self.loadOne(entry.name) catch continue;
        }
        std.mem.sort(*Session, self.sessions.items, {}, struct {
            fn lt(_: void, a: *Session, b: *Session) bool {
                return a.updated_ms > b.updated_ms;
            }
        }.lt);
    }

    fn loadOne(self: *Manager, id: []const u8) !void {
        const gpa = self.gpa;
        const p = try self.sessionFilePath(id);
        defer gpa.free(p);
        const raw = try std.Io.Dir.cwd().readFileAlloc(self.io, p, gpa, .limited(64 * 1024 * 1024));
        defer gpa.free(raw);
        var parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
        defer parsed.deinit();
        const v = parsed.value;
        const kind = Kind.parse(json_util.getObjString(v, "kind") orelse "") orelse return error.Invalid;
        const provider = Provider.parse(json_util.getObjString(v, "provider") orelse "") orelse return error.Invalid;
        const s = try gpa.create(Session);
        errdefer gpa.destroy(s);
        s.* = .{
            .id = try gpa.dupe(u8, json_util.getObjString(v, "id") orelse id),
            .course_id = try gpa.dupe(u8, json_util.getObjString(v, "course_id") orelse ""),
            .kind = kind,
            .provider = provider,
            .model = try gpa.dupe(u8, json_util.getObjString(v, "model") orelse ""),
            .effort = try gpa.dupe(u8, json_util.getObjString(v, "effort") orelse ""),
            .provider_session_id = try gpa.dupe(u8, json_util.getObjString(v, "provider_session_id") orelse ""),
            .title = try gpa.dupe(u8, json_util.getObjString(v, "title") orelse ""),
            .created_ms = json_util.getObjInt(v, "created_ms") orelse 0,
            .updated_ms = json_util.getObjInt(v, "updated_ms") orelse 0,
            .turn_count = @intCast(@max(0, json_util.getObjInt(v, "turn_count") orelse 0)),
            .last_error = try gpa.dupe(u8, json_util.getObjString(v, "last_error") orelse ""),
            .discarded_since_last_turn = json_util.getObjBool(v, "discarded_since_last_turn") orelse false,
        };
        if (v.object.get("usage")) |u| {
            s.input_tokens = @intCast(@max(0, json_util.getObjInt(u, "input_tokens") orelse 0));
            s.output_tokens = @intCast(@max(0, json_util.getObjInt(u, "output_tokens") orelse 0));
            s.cached_tokens = @intCast(@max(0, json_util.getObjInt(u, "cached_tokens") orelse 0));
            if (u.object.get("cost_usd")) |c| s.cost_usd = switch (c) {
                .float => |f| f,
                .integer => |i| @floatFromInt(i),
                else => 0,
            };
        }
        for (json_util.getObjArray(v, "events") orelse &.{}) |ev| {
            var aw: std.Io.Writer.Allocating = .init(gpa);
            errdefer aw.deinit();
            var jw: std.json.Stringify = .{ .writer = &aw.writer };
            try jw.write(ev);
            try s.events.append(gpa, try aw.toOwnedSlice());
            const seq = json_util.getObjInt(ev, "seq") orelse 0;
            if (seq >= 0 and @as(u64, @intCast(seq)) >= s.next_seq) s.next_seq = @as(u64, @intCast(seq)) + 1;
        }
        try self.sessions.append(gpa, s);
    }

    // ---------------------------------------------------------------- session JSON

    pub fn writeSessionJson(self: *Manager, s: *Session, w: *std.Io.Writer, since_seq: u64, include_events: bool, internal: bool) !void {
        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, s.id);
        try w.writeAll(",\"course_id\":");
        try json_util.writeJsonString(w, s.course_id);
        try w.writeAll(",\"kind\":");
        try json_util.writeJsonString(w, @tagName(s.kind));
        try w.writeAll(",\"provider\":");
        try json_util.writeJsonString(w, @tagName(s.provider));
        try w.writeAll(",\"provider_label\":");
        try json_util.writeJsonString(w, s.provider.label());
        try w.writeAll(",\"model\":");
        try json_util.writeJsonString(w, s.model);
        try w.writeAll(",\"effort\":");
        try json_util.writeJsonString(w, s.effort);
        if (internal) {
            try w.writeAll(",\"provider_session_id\":");
            try json_util.writeJsonString(w, s.provider_session_id);
            try w.print(",\"discarded_since_last_turn\":{s}", .{if (s.discarded_since_last_turn) "true" else "false"});
        }
        try w.writeAll(",\"title\":");
        try json_util.writeJsonString(w, s.title);
        try w.print(",\"created_ms\":{d},\"updated_ms\":{d},\"turn_count\":{d},\"max_turns\":{d},\"running\":{s}", .{
            s.created_ms,
            s.updated_ms,
            s.turn_count,
            MAX_TURNS_PER_SESSION,
            if (s.running) "true" else "false",
        });
        try w.writeAll(",\"last_error\":");
        try json_util.writeJsonString(w, s.last_error);
        try w.print(",\"usage\":{{\"input_tokens\":{d},\"output_tokens\":{d},\"cached_tokens\":{d},\"cost_usd\":{d}}}", .{
            s.input_tokens,
            s.output_tokens,
            s.cached_tokens,
            s.cost_usd,
        });
        if (!internal) {
            const has_draft = self.draftExists(s.id);
            try w.print(",\"has_draft\":{s}", .{if (has_draft) "true" else "false"});
        }
        try w.print(",\"next_seq\":{d}", .{s.next_seq});
        if (include_events) {
            try w.writeAll(",\"events\":[");
            var first = true;
            for (s.events.items) |e| {
                if (since_seq > 0) {
                    if (eventSeq(e) <= since_seq) continue;
                }
                if (!first) try w.writeByte(',');
                first = false;
                try w.writeAll(e);
            }
            try w.writeByte(']');
        }
        try w.writeByte('}');
    }

    fn eventSeq(e: []const u8) u64 {
        // events always start with {"seq":N,
        const prefix = "{\"seq\":";
        if (!std.mem.startsWith(u8, e, prefix)) return 0;
        var end: usize = prefix.len;
        while (end < e.len and e[end] >= '0' and e[end] <= '9') end += 1;
        return std.fmt.parseInt(u64, e[prefix.len..end], 10) catch 0;
    }

    pub fn findLocked(self: *Manager, id: []const u8) ?*Session {
        for (self.sessions.items) |s| {
            if (std.mem.eql(u8, s.id, id)) return s;
        }
        return null;
    }

    pub fn listJsonAlloc(self: *Manager, course_filter: []const u8, kind_filter: []const u8) ![]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        var aw: std.Io.Writer.Allocating = .init(self.gpa);
        errdefer aw.deinit();
        const w = &aw.writer;
        try w.writeAll("{\"sessions\":[");
        var first = true;
        for (self.sessions.items) |s| {
            if (course_filter.len > 0 and !std.mem.eql(u8, s.course_id, course_filter)) continue;
            if (kind_filter.len > 0 and !std.mem.eql(u8, @tagName(s.kind), kind_filter)) continue;
            if (!first) try w.writeByte(',');
            first = false;
            try self.writeSessionJson(s, w, 0, false, false);
        }
        try w.writeAll("]}");
        return aw.toOwnedSlice();
    }

    pub fn sessionJsonAlloc(self: *Manager, id: []const u8, since: u64) !?[]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const s = self.findLocked(id) orelse return null;
        var aw: std.Io.Writer.Allocating = .init(self.gpa);
        errdefer aw.deinit();
        try self.writeSessionJson(s, &aw.writer, since, true, false);
        return try aw.toOwnedSlice();
    }

    /// Reuses the most recent matching session (token-efficient) unless `force_new` or it is full.
    pub fn openSession(self: *Manager, course_id_in: []const u8, kind: Kind, provider: Provider, model: []const u8, effort: []const u8, force_new: bool) !*Session {
        const course_id = if (kind == .plugin) PLUGINS_TARGET else course_id_in;
        if (!course_svc.isSafeId(course_id)) return error.InvalidId;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (!force_new) {
            for (self.sessions.items) |s| {
                if (s.kind == kind and s.provider == provider and std.mem.eql(u8, s.course_id, course_id) and s.turn_count < MAX_TURNS_PER_SESSION) {
                    if (!std.mem.eql(u8, s.model, model)) Session.setStr(self.gpa, &s.model, model);
                    if (!std.mem.eql(u8, s.effort, effort)) Session.setStr(self.gpa, &s.effort, effort);
                    return s;
                }
            }
        }
        var idbuf: [36]u8 = undefined;
        newUuid(self.io, &idbuf);
        const now = nowMs(self.io);
        const s = try self.gpa.create(Session);
        errdefer self.gpa.destroy(s);
        s.* = .{
            .id = try self.gpa.dupe(u8, &idbuf),
            .course_id = try self.gpa.dupe(u8, course_id),
            .kind = kind,
            .provider = provider,
            .model = try self.gpa.dupe(u8, model),
            .effort = try self.gpa.dupe(u8, effort),
            .provider_session_id = try self.gpa.dupe(u8, ""),
            .title = try self.gpa.dupe(u8, ""),
            .created_ms = now,
            .updated_ms = now,
            .last_error = try self.gpa.dupe(u8, ""),
        };
        try self.sessions.insert(self.gpa, 0, s);
        self.persistLocked(s);
        return s;
    }

    pub fn deleteSession(self: *Manager, id: []const u8) !bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        for (self.sessions.items, 0..) |s, i| {
            if (!std.mem.eql(u8, s.id, id)) continue;
            if (s.running) return error.SessionBusy;
            const dir = try self.agentsDir(&.{ "sessions", id });
            defer self.gpa.free(dir);
            std.Io.Dir.cwd().deleteTree(self.io, dir) catch {};
            const draft = try self.agentsDir(&.{ "drafts", id });
            defer self.gpa.free(draft);
            std.Io.Dir.cwd().deleteTree(self.io, draft) catch {};
            _ = self.sessions.orderedRemove(i);
            s.deinit(self.gpa);
            self.gpa.destroy(s);
            return true;
        }
        return false;
    }

    /// Appends an event; caller must hold the mutex.
    pub fn emitLocked(self: *Manager, s: *Session, ev: EventInput) void {
        const gpa = self.gpa;
        // Providers sometimes report the same failure twice (e.g. an error item plus turn.failed).
        if (std.mem.eql(u8, ev.kind, "error") and s.events.items.len > 0) {
            const last = s.events.items[s.events.items.len - 1];
            if (std.mem.indexOf(u8, last, "\"kind\":\"error\"") != null) {
                if (std.json.parseFromSlice(std.json.Value, gpa, last, .{})) |pl_const| {
                    var pl = pl_const;
                    defer pl.deinit();
                    if (std.mem.eql(u8, json_util.getObjString(pl.value, "text") orelse "", ev.text)) return;
                } else |_| {}
            }
        }
        // Merge streaming text deltas into the previous text event to keep history compact.
        if (ev.delta and s.events.items.len > 0) {
            const last = s.events.items[s.events.items.len - 1];
            if (std.mem.indexOf(u8, last, "\"kind\":\"text\"") != null and std.mem.indexOf(u8, last, "\"delta\":true") != null) {
                if (mergeDelta(gpa, last, ev.text)) |merged| {
                    gpa.free(last);
                    s.events.items[s.events.items.len - 1] = merged;
                    s.last_activity_ms = nowMs(self.io);
                    return;
                } else |_| {}
            }
        }
        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();
        const w = &aw.writer;
        w.print("{{\"seq\":{d},\"ts\":{d},\"kind\":", .{ s.next_seq, nowMs(self.io) }) catch return;
        json_util.writeJsonString(w, ev.kind) catch return;
        if (ev.text.len > 0) {
            w.writeAll(",\"text\":") catch return;
            json_util.writeJsonString(w, ev.text) catch return;
        }
        if (ev.tool.len > 0) {
            w.writeAll(",\"tool\":") catch return;
            json_util.writeJsonString(w, ev.tool) catch return;
        }
        if (ev.detail.len > 0) {
            w.writeAll(",\"detail\":") catch return;
            json_util.writeJsonString(w, ev.detail) catch return;
        }
        if (ev.delta) w.writeAll(",\"delta\":true") catch return;
        w.writeByte('}') catch return;
        const owned = gpa.dupe(u8, aw.writer.buffered()) catch return;
        s.events.append(gpa, owned) catch {
            gpa.free(owned);
            return;
        };
        s.next_seq += 1;
        s.last_activity_ms = nowMs(self.io);
        if (s.events.items.len > MAX_EVENTS_KEPT) {
            gpa.free(s.events.orderedRemove(0));
        }
    }

    fn mergeDelta(gpa: Allocator, last: []const u8, more: []const u8) ![]u8 {
        var parsed = try std.json.parseFromSlice(std.json.Value, gpa, last, .{});
        defer parsed.deinit();
        const prev = json_util.getObjString(parsed.value, "text") orelse "";
        const seq = json_util.getObjInt(parsed.value, "seq") orelse 0;
        const ts = json_util.getObjInt(parsed.value, "ts") orelse 0;
        var aw: std.Io.Writer.Allocating = .init(gpa);
        errdefer aw.deinit();
        const w = &aw.writer;
        try w.print("{{\"seq\":{d},\"ts\":{d},\"kind\":\"text\",\"text\":", .{ seq, ts });
        const joined = try std.mem.concat(gpa, u8, &.{ prev, more });
        defer gpa.free(joined);
        try json_util.writeJsonString(w, joined);
        try w.writeAll(",\"delta\":true}");
        return aw.toOwnedSlice();
    }

    // ---------------------------------------------------------------- turns

    pub const TurnContext = struct {
        chapter_id: []const u8 = "",
        step_id: []const u8 = "",
        step_title: []const u8 = "",
        selection: []const u8 = "",
    };

    pub fn startTurn(self: *Manager, session_id: []const u8, user_text: []const u8, tctx: TurnContext) !void {
        const gpa = self.gpa;
        var settings = try providers.Settings.load(gpa, self.io, self.cfg.data_dir);
        defer settings.deinit(gpa);

        self.mutex.lockUncancelable(self.io);
        const s = self.findLocked(session_id) orelse {
            self.mutex.unlock(self.io);
            return error.SessionNotFound;
        };
        if (s.running) {
            self.mutex.unlock(self.io);
            return error.SessionBusy;
        }
        s.running = true;
        s.cancel_requested = false;
        Session.setStr(gpa, &s.last_error, "");
        if (s.title.len == 0) {
            const t = std.mem.trim(u8, user_text, " \r\n\t");
            Session.setStr(gpa, &s.title, t[0..@min(t.len, 72)]);
        }
        self.emitLocked(s, .{ .kind = "user", .text = user_text, .detail = tctx.step_title });
        const first_turn = s.provider_session_id.len == 0;
        const discarded = s.discarded_since_last_turn;
        s.discarded_since_last_turn = false;
        const kind = s.kind;
        const provider = s.provider;
        const course_id = try gpa.dupe(u8, s.course_id);
        defer gpa.free(course_id);
        const model_owned = try gpa.dupe(u8, s.model);
        defer gpa.free(model_owned);
        const effort_owned = try gpa.dupe(u8, s.effort);
        defer gpa.free(effort_owned);
        const resume_owned = try gpa.dupe(u8, s.provider_session_id);
        defer gpa.free(resume_owned);
        self.persistLocked(s);
        self.mutex.unlock(self.io);

        errdefer {
            self.mutex.lockUncancelable(self.io);
            s.running = false;
            self.emitLocked(s, .{ .kind = "error", .text = "Couldn't start the agent." });
            self.emitLocked(s, .{ .kind = "done" });
            self.persistLocked(s);
            self.mutex.unlock(self.io);
        }

        // Turn-local arena: argv, env, paths, prompt — freed by the worker.
        const arena_ptr = try gpa.create(std.heap.ArenaAllocator);
        arena_ptr.* = .init(gpa);
        errdefer {
            arena_ptr.deinit();
            gpa.destroy(arena_ptr);
        }
        const a = arena_ptr.allocator();

        const live_course_dir = try std.fs.path.join(a, &.{ self.cfg.courses_dir, course_id });
        const session_dir = try self.agentsDir(&.{ "sessions", session_id });
        defer gpa.free(session_dir);
        const session_dir_a = try a.dupe(u8, session_dir);
        try std.Io.Dir.cwd().createDirPath(self.io, session_dir_a);

        var cwd: []const u8 = live_course_dir;
        var mcp_courses_dir: []const u8 = self.cfg.courses_dir;
        var mcp_plugins_dir: []const u8 = self.cfg.plugins_dir;
        var extra_dir: []const u8 = "";
        var include_dir: []const u8 = "";
        if (kind == .plugin) {
            try self.ensureDraft(session_id, PLUGINS_TARGET);
            const d = try self.draftCourseDir(session_id, PLUGINS_TARGET);
            defer gpa.free(d);
            cwd = try a.dupe(u8, d);
            mcp_plugins_dir = cwd;
        } else if (kind == .author) {
            // The agent may reuse or build a plugin for this course: give it a plugins/ draft too.
            try self.ensureDraft(session_id, PLUGINS_TARGET);
            const pd = try self.draftCourseDir(session_id, PLUGINS_TARGET);
            defer gpa.free(pd);
            mcp_plugins_dir = try a.dupe(u8, pd);
            extra_dir = mcp_plugins_dir;
            try self.ensureDraft(session_id, course_id);
            const draft_root = try self.agentsDir(&.{ "drafts", session_id, "courses" });
            defer gpa.free(draft_root);
            mcp_courses_dir = try a.dupe(u8, draft_root);
            cwd = try std.fs.path.join(a, &.{ draft_root, course_id });
        } else if (provider == .antigravity) {
            // Antigravity's read-only tutor works in its own folder, so the course is only ever read.
            cwd = try std.fs.path.join(a, &.{ session_dir_a, "work" });
            try std.Io.Dir.cwd().createDirPath(self.io, cwd);
            include_dir = live_course_dir;
        }

        // Linux reports "<path> (deleted)" after the binary is replaced by an update/rebuild; the new
        // binary lives at the same path, so strip the suffix.
        const exe_raw: [:0]u8 = std.process.executablePathAlloc(self.io, a) catch try a.dupeSentinel(u8, "b2course", 0);
        const exe = if (std.mem.endsWith(u8, exe_raw, " (deleted)")) exe_raw[0 .. exe_raw.len - " (deleted)".len] else exe_raw;
        var new_id_buf: [36]u8 = undefined;
        newUuid(self.io, &new_id_buf);
        const new_id = try a.dupe(u8, &new_id_buf);

        const prompt = try self.buildPrompt(a, kind, course_id, live_course_dir, first_turn, discarded, user_text, tctx);

        const spec: providers.TurnSpec = .{
            .provider = provider,
            .kind = kind,
            .model = try a.dupe(u8, model_owned),
            .effort = try a.dupe(u8, effort_owned),
            .resume_id = try a.dupe(u8, resume_owned),
            .new_session_id = new_id,
            .prompt = prompt,
            .mcp_config_path = try std.fs.path.join(a, &.{ session_dir_a, "mcp.json" }),
            .b2course_exe = exe,
            .mcp_courses_dir = mcp_courses_dir,
            .plugins_dir = mcp_plugins_dir,
            .sources_dir = self.cfg.sources_dir,
            .data_dir = self.cfg.data_dir,
            .include_dir = include_dir,
            .extra_write_dir = extra_dir,
        };
        switch (provider) {
            .claude => try providers.writeClaudeMcpConfig(gpa, self.io, spec.mcp_config_path, spec),
            .antigravity => try acp.writeWorkspaceHooks(gpa, self.io, cwd),
            .codex => {},
        }

        var acp_client: ?*acp.Client = null;
        if (provider == .antigravity) {
            const write_roots: []const []const u8 = switch (kind) {
                .tutor => &.{},
                .author => try a.dupe([]const u8, &.{ cwd, extra_dir }),
                .plugin => try a.dupe([]const u8, &.{cwd}),
            };
            const read_roots: []const []const u8 = if (kind == .tutor) try a.dupe([]const u8, &.{ cwd, live_course_dir }) else &.{};
            const client = try a.create(acp.Client);
            client.* = .init(gpa, .{
                .kind = kind,
                .cwd = cwd,
                .resume_id = spec.resume_id,
                .model = spec.model,
                .effort = spec.effort,
                .prompt = if (first_turn) try std.mem.concat(a, u8, &.{ if (kind == .tutor) ANTIGRAVITY_TUTOR_NOTE else ANTIGRAVITY_EDITOR_NOTE, prompt }) else prompt,
                .read_roots = read_roots,
                .write_roots = write_roots,
                .mcp_command = exe,
                .mcp_args = try a.dupe([]const u8, &.{ "mcp", "--courses-dir", mcp_courses_dir, "--plugins-dir", mcp_plugins_dir, "--sources-dir", self.cfg.sources_dir, "--data-dir", self.cfg.data_dir }),
            });
            acp_client = client;
        }
        errdefer if (acp_client) |c| c.deinit();

        var argv: std.ArrayList([]const u8) = .empty;
        try providers.buildArgv(a, spec, &argv);

        const env = try a.create(std.process.Environ.Map);
        env.* = std.process.Environ.Map.init(a);
        var have_env = false;
        if (core_environ.get()) |pe| {
            have_env = true;
            const strip = providers.strippedEnvKeys(provider, settings);
            outer: for (pe.keys(), pe.values()) |k, v| {
                for (strip) |sk| if (std.mem.eql(u8, k, sk)) continue :outer;
                try env.put(k, v);
            }
        }

        const ctx = try gpa.create(Worker);
        ctx.* = .{
            .mgr = self,
            .session = s,
            .arena = arena_ptr,
            .argv = argv.items,
            .cwd = cwd,
            .env = if (have_env) env else null,
            .first_turn_new_id = if (provider == .claude and first_turn) new_id else "",
            .include_dir = include_dir,
            .acp = acp_client,
        };
        const t = std.Thread.spawn(.{}, Worker.run, .{ctx}) catch |err| {
            gpa.destroy(ctx);
            return err;
        };
        t.detach();
    }

    fn buildPrompt(
        self: *Manager,
        a: Allocator,
        kind: Kind,
        course_id: []const u8,
        live_course_dir: []const u8,
        first_turn: bool,
        discarded: bool,
        user_text: []const u8,
        tctx: TurnContext,
    ) ![]u8 {
        var aw: std.Io.Writer.Allocating = .init(a);
        const w = &aw.writer;
        if (first_turn) {
            var summary_opt: ?@import("../courses/model.zig").CourseSummary = course_svc.loadCourseSummary(self.gpa, self.io, live_course_dir) catch null;
            defer if (summary_opt) |*cs| cs.deinit(self.gpa);
            const title = if (summary_opt) |cs| cs.title else course_id;
            switch (kind) {
                .tutor => {
                    try w.print(
                        \\You are the study companion inside B2Course, a local interactive course app. Course: "{s}" (id {s}).
                        \\Course files: course.json, ledger.json (concepts taught so far), chapters/<chapter-id>/lesson.md (steps marked :::step{{id="..."}}), chapters/<chapter-id>/exercises/<id>/ (exercise.json, starter/, tests/, solution/).
                        \\{s}
                        \\How to help:
                        \\- The learner may be non-technical. Explain plainly with short, concrete examples. When useful, end with one quick question to check understanding.
                        \\- Read only what you need (usually just the current step in that chapter's lesson.md). Never read whole folders.
                        \\- Stay within what the course has taught so far unless the learner asks to go further.
                        \\- Don't reveal an exercise's solution/ unless the learner explicitly asks for it; give hints first.
                        \\- If code won't run or a tool is missing, point the learner to Set up (the button on the course page or its Library card): it installs everything the course needs with one click.
                        \\- You are read-only: you cannot change files.
                        \\- If the learner hits something the app can't do (a feature, platform or tool it doesn't support) — not a mistake in their code — tell them plainly and call the MCP tool report_limitation (area, one-line summary, details, agent "tutor", course_id) so it gets fixed.
                        \\- Keep answers under ~250 words unless asked for more. Use Markdown.
                        \\
                        \\
                    , .{ title, course_id, if (std.mem.eql(u8, live_course_dir, "")) "" else try std.fmt.allocPrint(a, "They are in: {s}", .{live_course_dir}) });
                },
                .plugin => {
                    try w.writeAll(
                        \\You are the plugin-building assistant inside B2Course. The current folder is a DRAFT copy of the app's plugins/ folder; the owner reviews your files in the app and accepts or discards them.
                        \\At the start of this conversation call the b2course MCP tool get_plugin_guide() ONCE: it explains what plugins can do (runners, course kinds, lesson blocks, writing styles, authoring hooks), the plugin.json format, the runner JSON-RPC protocol, and lists the installed plugins you can copy from.
                        \\Rules:
                        \\- Build the smallest plugin that does the job, in a new folder <plugin-id>/. Prefer adapting an existing plugin (e.g. go-runner for a new language). Don't change other plugins unless asked.
                        \\- Declare every tool the plugin needs (compiler, interpreter, app) in plugin.json "requires", following the guide's Dependencies section: catalog ids like "cxx" or "blender@4.5"; for a tool the catalog lacks, a whole entry with the publisher's portable build for each platform and its real sha256 (never invent one), then check it with b2course deps verify --from plugin.json --all-platforms. Installers, package managers and tools already on the computer are never used. Learners get everything with one Set up click. Python for "python3" backends is provided by the app.
                        \\- Find tools only through B2COURSE_TOOL_PATH (the private tools' bin folders), never the system PATH.
                        \\- Add a "self_test" (e.g. ["python3","tests/test_<plugin>.py"]) that exercises the runner on its own templates; it must pass with b2course plugin-test <plugin-id>.
                        \\- Runner methods (runner/*) must never download anything.
                        \\- If B2Course itself can't do something you need (an install method, archive format or platform, a lesson/markdown feature, a plugin capability or protocol field, a sandbox rule, a missing tool or MCP tool), don't silently work around it, drop it or invent unsupported fields: call the MCP tool report_limitation (area, one-line summary, details, the workaround you used, agent "plugin", plugin_id), then continue with what is supported and list it under "Not supported yet" in your summary. Also do this for every "not supported" warning validate_plugin reports that matters to the plugin.
                        \\- After writing files, call validate_plugin(plugin_id) and fix every problem it reports until it passes.
                        \\- End with a short plain-language summary: what the plugin does, what it needs (learners get it with Set up), and how to use it (for a course kind: choose it under Author → New → Kind).
                        \\
                        \\
                    );
                },
                .author => {
                    try w.print(
                        \\You are the course-authoring assistant inside B2Course. You are editing a DRAFT copy of course "{s}" (id {s}) in the current folder; the course owner reviews your changes in the app and accepts or discards them.
                        \\At the start of this conversation call the b2course MCP tool get_authoring_brief(course_id="{s}") ONCE: it gives the writing style (verbatim by default — the book's words 1:1, never compressed or summarized, unless a style plugin says otherwise), the format rules, plugin blocks, runner, ledger and open review comments. Follow it exactly.
                        \\If the brief reports no course_kind, decide it yourself before writing lessons: reuse a fitting kind with set_course_kind, or — only when none fits — build a plugin in the plugins folder the brief names (get_plugin_guide, then validate_plugin until it passes), then set_course_kind with it. The owner reviews plugin files with your other changes.
                        \\To convert a book chapter, use get_source_chapter. For exercises, use scaffold_exercise, then fill in starter/, tests/ and solution/.
                        \\If lessons need a tool that the course's plugins don't already declare (e.g. a specific library, a newer version, a sample-data pack), add it to course.json "requires" (same schema as plugins; see get_plugin_guide) instead of only mentioning it in the text.
                        \\Rules:
                        \\- Only edit files inside this folder. Make focused edits for exactly what was asked; don't rewrite unrelated content.
                        \\- After editing a chapter, call validate_and_test_unit and fix every issue it reports. When converting a chapter, finish with commit_unit.
                        \\- When you address a review comment, call resolve_comment with a one-line note.
                        \\- If B2Course itself can't do something you need (an install method, archive format or platform, a lesson/markdown feature, a plugin capability or protocol field, a sandbox rule, a missing tool or MCP tool), don't silently work around it, drop it or invent unsupported fields: call the MCP tool report_limitation (area, one-line summary, details, the workaround you used, agent "author", course_id), keep the book's content intact as plain text where possible, and list it under "Not supported yet" in your summary.
                        \\- End with a short plain-language summary for a non-technical reviewer: what changed and where (chapter / step), and anything you couldn't do.
                        \\
                        \\
                    , .{ title, course_id, course_id });
                },
            }
        }
        if (discarded) try w.writeAll("Note: the reviewer discarded your previous changes; the files are back to the accepted version.\n\n");
        if (tctx.chapter_id.len > 0) {
            try w.print("[Where: chapter {s}", .{tctx.chapter_id});
            if (tctx.step_id.len > 0) try w.print(", step {s}", .{tctx.step_id});
            if (tctx.step_title.len > 0) try w.print(" (\"{s}\")", .{tctx.step_title});
            try w.writeAll("]\n");
        }
        if (tctx.selection.len > 0) {
            const sel = tctx.selection[0..@min(tctx.selection.len, 4000)];
            try w.writeAll("[Selected text]\n");
            var lines = std.mem.splitScalar(u8, sel, '\n');
            while (lines.next()) |ln| try w.print("> {s}\n", .{ln});
        }
        try w.writeAll(user_text);
        return aw.toOwnedSlice();
    }

    pub fn cancel(self: *Manager, id: []const u8) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const s = self.findLocked(id) orelse return false;
        if (s.running) s.cancel_requested = true;
        return true;
    }

    // ---------------------------------------------------------------- drafts & review

    fn draftCourseDir(self: *Manager, session_id: []const u8, course_id: []const u8) ![]u8 {
        if (std.mem.eql(u8, course_id, PLUGINS_TARGET)) return self.agentsDir(&.{ "drafts", session_id, "plugins" });
        return self.agentsDir(&.{ "drafts", session_id, "courses", course_id });
    }

    /// Live folder a session edits: a course folder, or plugins/ for plugin sessions.
    fn liveDir(self: *Manager, course_id: []const u8) ![]u8 {
        if (std.mem.eql(u8, course_id, PLUGINS_TARGET)) return self.gpa.dupe(u8, self.cfg.plugins_dir);
        return std.fs.path.join(self.gpa, &.{ self.cfg.courses_dir, course_id });
    }

    pub fn draftExists(self: *Manager, session_id: []const u8) bool {
        const d = self.agentsDir(&.{ "drafts", session_id }) catch return false;
        defer self.gpa.free(d);
        var dir = std.Io.Dir.cwd().openDir(self.io, d, .{}) catch return false;
        dir.close(self.io);
        return true;
    }

    fn ensureDraft(self: *Manager, session_id: []const u8, course_id: []const u8) !void {
        const draft = try self.draftCourseDir(session_id, course_id);
        defer self.gpa.free(draft);
        if (std.Io.Dir.cwd().openDir(self.io, draft, .{})) |d| {
            var dd = d;
            dd.close(self.io);
            return;
        } else |_| {}
        const live = try self.liveDir(course_id);
        defer self.gpa.free(live);
        try copyTreeSkippingDot(self.gpa, self.io, live, draft);
    }

    pub const ChangeStatus = enum { added, modified, deleted };
    pub const Change = struct { path: []u8, status: ChangeStatus };

    /// Lists files that differ between the draft and the live course (dot-folders are ignored).
    pub fn listChanges(self: *Manager, session_id: []const u8, course_id: []const u8, out: *std.ArrayList(Change)) !void {
        const gpa = self.gpa;
        const draft = try self.draftCourseDir(session_id, course_id);
        defer gpa.free(draft);
        const live = try self.liveDir(course_id);
        defer gpa.free(live);

        var draft_files = try listFilesRel(gpa, self.io, draft);
        defer freeList(gpa, &draft_files);
        var live_files = try listFilesRel(gpa, self.io, live);
        defer freeList(gpa, &live_files);
        // A course's carried plugins/ folder is managed by the app (refreshed on accept and export),
        // so it never shows up as a change to review.
        if (!std.mem.eql(u8, course_id, PLUGINS_TARGET)) {
            dropCarried(gpa, &draft_files);
            dropCarried(gpa, &live_files);
        }

        var live_set = std.StringHashMap(void).init(gpa);
        defer live_set.deinit();
        for (live_files.items) |p| try live_set.put(p, {});
        var draft_set = std.StringHashMap(void).init(gpa);
        defer draft_set.deinit();
        for (draft_files.items) |p| try draft_set.put(p, {});

        for (draft_files.items) |rel| {
            if (!live_set.contains(rel)) {
                try out.append(gpa, .{ .path = try gpa.dupe(u8, rel), .status = .added });
                continue;
            }
            if (!try filesEqual(gpa, self.io, draft, live, rel)) {
                try out.append(gpa, .{ .path = try gpa.dupe(u8, rel), .status = .modified });
            }
        }
        for (live_files.items) |rel| {
            if (!draft_set.contains(rel)) try out.append(gpa, .{ .path = try gpa.dupe(u8, rel), .status = .deleted });
        }
        std.mem.sort(Change, out.items, {}, struct {
            fn lt(_: void, x: Change, y: Change) bool {
                return std.mem.order(u8, x.path, y.path) == .lt;
            }
        }.lt);
    }

    /// Prefix under which an Edit session's plugin changes are listed alongside course changes.
    pub const PLUGINS_PREFIX = "plugins/";

    fn pluginsDraftExists(self: *Manager, session_id: []const u8) bool {
        const d = self.draftCourseDir(session_id, PLUGINS_TARGET) catch return false;
        defer self.gpa.free(d);
        var dir = std.Io.Dir.cwd().openDir(self.io, d, .{}) catch return false;
        dir.close(self.io);
        return true;
    }

    /// Course changes (relative to the course) plus, for Edit sessions that touched plugins,
    /// plugin changes prefixed with "plugins/".
    pub fn listAllChanges(self: *Manager, session_id: []const u8, course_id: []const u8, out: *std.ArrayList(Change)) !void {
        try self.listChanges(session_id, course_id, out);
        if (std.mem.eql(u8, course_id, PLUGINS_TARGET) or !self.pluginsDraftExists(session_id)) return;
        var plug: std.ArrayList(Change) = .empty;
        defer plug.deinit(self.gpa);
        try self.listChanges(session_id, PLUGINS_TARGET, &plug);
        for (plug.items) |c| {
            defer self.gpa.free(c.path);
            try out.append(self.gpa, .{ .path = try std.mem.concat(self.gpa, u8, &.{ PLUGINS_PREFIX, c.path }), .status = c.status });
        }
    }

    pub fn sessionCourse(self: *Manager, id: []const u8, out_course: *[]u8, out_running: *bool) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const s = self.findLocked(id) orelse return error.SessionNotFound;
        out_course.* = try self.gpa.dupe(u8, s.course_id);
        out_running.* = s.running;
    }

    pub fn readSide(self: *Manager, session_id: []const u8, course_id_in: []const u8, rel_in: []const u8, draft_side: bool) !?[]u8 {
        const to_plugins = !std.mem.eql(u8, course_id_in, PLUGINS_TARGET) and std.mem.startsWith(u8, rel_in, PLUGINS_PREFIX);
        const course_id = if (to_plugins) PLUGINS_TARGET else course_id_in;
        const rel = if (to_plugins) rel_in[PLUGINS_PREFIX.len..] else rel_in;
        try ws_svc.sanitizeRelPath(rel);
        const base = if (draft_side)
            try self.draftCourseDir(session_id, course_id)
        else
            try self.liveDir(course_id);
        defer self.gpa.free(base);
        const full = try std.fs.path.join(self.gpa, &.{ base, rel });
        defer self.gpa.free(full);
        return std.Io.Dir.cwd().readFileAlloc(self.io, full, self.gpa, .limited(8 * 1024 * 1024)) catch null;
    }

    /// Copies accepted draft files into the live course, after snapshotting the live versions so the
    /// owner can undo. Commits to git too when the course folder is a git repository.
    pub fn accept(self: *Manager, session_id: []const u8, only_paths: []const []const u8, message: []const u8) !AcceptResult {
        const gpa = self.gpa;
        var course_id: []u8 = undefined;
        var running = false;
        try self.sessionCourse(session_id, &course_id, &running);
        defer gpa.free(course_id);
        if (running) return error.SessionBusy;

        // One timestamp for every target, so Undo reverts the course and its plugins together.
        const stamp = nowMs(self.io);
        var applied = try self.applyTarget(session_id, course_id, "", only_paths, stamp, message);
        var plugins_applied: usize = 0;
        if (!std.mem.eql(u8, course_id, PLUGINS_TARGET) and self.pluginsDraftExists(session_id)) {
            plugins_applied = try self.applyTarget(session_id, PLUGINS_TARGET, PLUGINS_PREFIX, only_paths, stamp, message);
            applied += plugins_applied;
        }
        const live = try self.liveDir(course_id);
        defer gpa.free(live);
        // Keep the course's carried plugins current so a git push or export shares a working course.
        if (applied > 0 and !std.mem.eql(u8, course_id, PLUGINS_TARGET)) {
            _ = plugin_carry.vendorIntoCourse(gpa, self.io, self.cfg.plugins_dir, live) catch 0;
        }
        const committed = if (applied > 0) gitCommitIfRepo(gpa, self.io, live, message) else false;
        return .{ .applied = applied, .plugins_applied = plugins_applied, .checkpoint_ms = if (applied > 0) stamp else 0, .git_committed = committed };
    }

    /// Applies one target's draft changes (course or plugins/) after snapshotting live files.
    /// `prefix` is how this target's paths appear in `only_paths` ("" or "plugins/").
    fn applyTarget(self: *Manager, session_id: []const u8, target: []const u8, prefix: []const u8, only_paths: []const []const u8, stamp: i64, message: []const u8) !usize {
        const gpa = self.gpa;
        var changes: std.ArrayList(Change) = .empty;
        defer {
            for (changes.items) |c| gpa.free(c.path);
            changes.deinit(gpa);
        }
        try self.listChanges(session_id, target, &changes);

        const draft = try self.draftCourseDir(session_id, target);
        defer gpa.free(draft);
        const live = try self.liveDir(target);
        defer gpa.free(live);

        var stamp_buf: [32]u8 = undefined;
        const stamp_s = try std.fmt.bufPrint(&stamp_buf, "{d}", .{stamp});
        const cp_dir = try self.agentsDir(&.{ "checkpoints", target, stamp_s });
        defer gpa.free(cp_dir);

        var manifest: std.Io.Writer.Allocating = .init(gpa);
        defer manifest.deinit();
        const mw = &manifest.writer;
        try mw.writeAll("{\"message\":");
        try json_util.writeJsonString(mw, message);
        try mw.print(",\"created_ms\":{d},\"files\":[", .{stamp});

        var applied: usize = 0;
        for (changes.items) |c| {
            if (only_paths.len > 0) {
                var wanted = false;
                for (only_paths) |op| {
                    if (op.len == prefix.len + c.path.len and std.mem.startsWith(u8, op, prefix) and std.mem.eql(u8, op[prefix.len..], c.path)) {
                        wanted = true;
                        break;
                    }
                }
                if (!wanted) continue;
            }
            const live_path = try std.fs.path.join(gpa, &.{ live, c.path });
            defer gpa.free(live_path);
            const draft_path = try std.fs.path.join(gpa, &.{ draft, c.path });
            defer gpa.free(draft_path);

            const existed = c.status != .added;
            if (existed) {
                const snap = try std.fs.path.join(gpa, &.{ cp_dir, "files", c.path });
                defer gpa.free(snap);
                try copyFile(gpa, self.io, live_path, snap);
            }
            if (applied > 0) try mw.writeByte(',');
            try mw.writeAll("{\"path\":");
            try json_util.writeJsonString(mw, c.path);
            try mw.print(",\"existed\":{s}}}", .{if (existed) "true" else "false"});

            switch (c.status) {
                .added, .modified => try copyFile(gpa, self.io, draft_path, live_path),
                .deleted => std.Io.Dir.cwd().deleteFile(self.io, live_path) catch {},
            }
            applied += 1;
        }
        try mw.writeAll("]}\n");
        if (applied > 0) {
            try std.Io.Dir.cwd().createDirPath(self.io, cp_dir);
            const mp = try std.fs.path.join(gpa, &.{ cp_dir, "manifest.json" });
            defer gpa.free(mp);
            try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = mp, .data = manifest.writer.buffered() });
        }
        return applied;
    }

    pub const AcceptResult = struct { applied: usize, plugins_applied: usize = 0, checkpoint_ms: i64, git_committed: bool };

    pub fn discard(self: *Manager, session_id: []const u8) !void {
        var course_id: []u8 = undefined;
        var running = false;
        try self.sessionCourse(session_id, &course_id, &running);
        defer self.gpa.free(course_id);
        if (running) return error.SessionBusy;
        const d = try self.agentsDir(&.{ "drafts", session_id });
        defer self.gpa.free(d);
        std.Io.Dir.cwd().deleteTree(self.io, d) catch {};
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.findLocked(session_id)) |s| {
            s.discarded_since_last_turn = true;
            self.emitLocked(s, .{ .kind = "status", .text = "Changes discarded" });
            self.persistLocked(s);
        }
    }

    /// Restores the most recent checkpoint for a course (undo the last accepted change set).
    /// Restores the most recent accepted change set for a course (and the plugin files accepted with it).
    pub fn undoLast(self: *Manager, course_id: []const u8) !usize {
        const gpa = self.gpa;
        if (!course_svc.isSafeId(course_id)) return error.InvalidId;
        const root = try self.agentsDir(&.{ "checkpoints", course_id });
        defer gpa.free(root);
        const latest = (try latestChild(gpa, self.io, root)) orelse return error.NothingToUndo;
        defer gpa.free(latest);
        var restored = try self.restoreCheckpoint(course_id, latest);
        if (!std.mem.eql(u8, course_id, PLUGINS_TARGET)) restored += self.restoreCheckpoint(PLUGINS_TARGET, latest) catch 0;
        const live = try self.liveDir(course_id);
        defer gpa.free(live);
        _ = gitCommitIfRepo(gpa, self.io, live, "Undo last accepted agent change");
        return restored;
    }

    fn restoreCheckpoint(self: *Manager, target: []const u8, stamp_name: []const u8) !usize {
        const gpa = self.gpa;
        const cp_dir = try self.agentsDir(&.{ "checkpoints", target, stamp_name });
        defer gpa.free(cp_dir);
        const mp = try std.fs.path.join(gpa, &.{ cp_dir, "manifest.json" });
        defer gpa.free(mp);
        const raw = try std.Io.Dir.cwd().readFileAlloc(self.io, mp, gpa, .limited(16 * 1024 * 1024));
        defer gpa.free(raw);
        var parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
        defer parsed.deinit();
        const live = try self.liveDir(target);
        defer gpa.free(live);
        var restored: usize = 0;
        for (json_util.getObjArray(parsed.value, "files") orelse &.{}) |f| {
            const rel = json_util.getObjString(f, "path") orelse continue;
            ws_svc.sanitizeRelPath(rel) catch continue;
            const live_path = try std.fs.path.join(gpa, &.{ live, rel });
            defer gpa.free(live_path);
            if (json_util.getObjBool(f, "existed") orelse false) {
                const snap = try std.fs.path.join(gpa, &.{ cp_dir, "files", rel });
                defer gpa.free(snap);
                try copyFile(gpa, self.io, snap, live_path);
            } else {
                std.Io.Dir.cwd().deleteFile(self.io, live_path) catch {};
            }
            restored += 1;
        }
        std.Io.Dir.cwd().deleteTree(self.io, cp_dir) catch {};
        return restored;
    }

    pub fn checkpointsJsonAlloc(self: *Manager, course_id: []const u8) ![]u8 {
        const gpa = self.gpa;
        if (!course_svc.isSafeId(course_id)) return error.InvalidId;
        const root = try self.agentsDir(&.{ "checkpoints", course_id });
        defer gpa.free(root);
        const live = try self.liveDir(course_id);
        defer gpa.free(live);
        const git_dir = try std.fs.path.join(gpa, &.{ live, ".git" });
        defer gpa.free(git_dir);
        const has_git = blk: {
            var d = std.Io.Dir.cwd().openDir(self.io, git_dir, .{}) catch break :blk false;
            d.close(self.io);
            break :blk true;
        };
        var aw: std.Io.Writer.Allocating = .init(gpa);
        errdefer aw.deinit();
        const w = &aw.writer;
        try w.print("{{\"storage\":\"{s}\",\"has_git\":{s},\"checkpoints\":[", .{ if (has_git) "git" else "files", if (has_git) "true" else "false" });
        var names: std.ArrayList([]u8) = .empty;
        defer freeList(gpa, &names);
        if (std.Io.Dir.cwd().openDir(self.io, root, .{ .iterate = true })) |d| {
            var dir = d;
            defer dir.close(self.io);
            var it = dir.iterate();
            while (it.next(self.io) catch null) |e| {
                if (e.kind == .directory) try names.append(gpa, try gpa.dupe(u8, e.name));
            }
        } else |_| {}
        std.mem.sort([]u8, names.items, {}, struct {
            fn lt(_: void, x: []u8, y: []u8) bool {
                return (std.fmt.parseInt(i64, x, 10) catch 0) > (std.fmt.parseInt(i64, y, 10) catch 0);
            }
        }.lt);
        for (names.items, 0..) |n, i| {
            if (i > 0) try w.writeByte(',');
            const mp = try std.fs.path.join(gpa, &.{ root, n, "manifest.json" });
            defer gpa.free(mp);
            const raw = std.Io.Dir.cwd().readFileAlloc(self.io, mp, gpa, .limited(16 * 1024 * 1024)) catch {
                try w.print("{{\"id\":\"{s}\",\"message\":\"\",\"files\":0}}", .{n});
                continue;
            };
            defer gpa.free(raw);
            var parsed = std.json.parseFromSlice(std.json.Value, gpa, raw, .{}) catch {
                try w.print("{{\"id\":\"{s}\",\"message\":\"\",\"files\":0}}", .{n});
                continue;
            };
            defer parsed.deinit();
            try w.print("{{\"id\":\"{s}\",\"created_ms\":{d},\"message\":", .{ n, json_util.getObjInt(parsed.value, "created_ms") orelse 0 });
            try json_util.writeJsonString(w, json_util.getObjString(parsed.value, "message") orelse "");
            try w.print(",\"files\":{d}}}", .{if (json_util.getObjArray(parsed.value, "files")) |arr| arr.len else 0});
        }
        try w.writeAll("]}");
        return aw.toOwnedSlice();
    }

    /// "Share with git": turns the course folder into a git repository with an initial commit.
    pub fn gitInit(self: *Manager, course_id: []const u8) !bool {
        if (!course_svc.isSafeId(course_id)) return error.InvalidId;
        const live = try self.liveDir(course_id);
        defer self.gpa.free(live);
        var out = try process_runner.runCapture(self.gpa, self.io, &.{ "git", "init" }, live, 20_000, 64 * 1024);
        defer out.deinit(self.gpa);
        if (out.exit_code != 0) return error.GitInitFailed;
        _ = plugin_carry.vendorIntoCourse(self.gpa, self.io, self.cfg.plugins_dir, live) catch 0;
        return gitCommitIfRepo(self.gpa, self.io, live, "Initial course snapshot (B2Course)");
    }
};

const Worker = struct {
    mgr: *Manager,
    session: *Session,
    arena: *std.heap.ArenaAllocator,
    argv: []const []const u8,
    cwd: []const u8,
    env: ?*std.process.Environ.Map,
    first_turn_new_id: []const u8,
    /// Extra read-only folder (shown relative in the activity list too).
    include_dir: []const u8 = "",
    /// Antigravity: the ACP conversation driven over the agent's stdin/stdout (lives in the arena).
    acp: ?*acp.Client = null,
    stderr_tail: std.ArrayList(u8) = .empty,
    saw_result: bool = false,
    saw_error: bool = false,

    fn run(self: *Worker) void {
        const mgr = self.mgr;
        const gpa = mgr.gpa;
        const io = mgr.io;
        defer {
            if (self.acp) |c| c.deinit();
            self.stderr_tail.deinit(gpa);
            self.arena.deinit();
            gpa.destroy(self.arena);
            gpa.destroy(self);
        }

        mgr.mutex.lockUncancelable(io);
        // The provider conversation id is recorded only when the CLI confirms it (init event), so a
        // turn that fails before starting never leaves a dangling id that later resumes would hit.
        mgr.emitLocked(self.session, .{ .kind = "status", .text = "Starting" });
        mgr.mutex.unlock(io);

        const exit_code = self.drive() catch |err| blk: {
            self.fail(switch (err) {
                error.FileNotFound => "The agent CLI isn't installed or isn't on your PATH.",
                else => @errorName(err),
            });
            break :blk -1;
        };

        mgr.mutex.lockUncancelable(io);
        defer mgr.mutex.unlock(io);
        const s = self.session;
        if (s.cancel_requested) {
            mgr.emitLocked(s, .{ .kind = "status", .text = "Stopped" });
        } else if (exit_code != 0 and !self.saw_error) {
            const tail = std.mem.trim(u8, self.stderr_tail.items, " \r\n\t");
            const msg = if (tail.len > 0) tail[tail.len -| 800..] else "The agent exited with an error.";
            Session.setStr(gpa, &s.last_error, msg);
            mgr.emitLocked(s, .{ .kind = "error", .text = msg });
        }
        s.running = false;
        s.cancel_requested = false;
        s.turn_count += 1;
        s.updated_ms = nowMs(io);
        mgr.emitLocked(s, .{ .kind = "done" });
        mgr.persistLocked(s);
    }

    fn fail(self: *Worker, msg: []const u8) void {
        const mgr = self.mgr;
        mgr.mutex.lockUncancelable(mgr.io);
        defer mgr.mutex.unlock(mgr.io);
        self.saw_error = true;
        Session.setStr(mgr.gpa, &self.session.last_error, msg);
        mgr.emitLocked(self.session, .{ .kind = "error", .text = msg });
    }

    fn drive(self: *Worker) !i32 {
        const mgr = self.mgr;
        const gpa = mgr.gpa;
        const io = mgr.io;
        var child = try std.process.spawn(io, .{
            .argv = self.argv,
            .cwd = .{ .path = self.cwd },
            .environ_map = self.env,
            .stdin = if (self.acp != null) .pipe else .ignore,
            .stdout = .pipe,
            .stderr = .pipe,
            .create_no_window = true,
        });
        var killed = false;
        // ACP: the turn is over once the agent answers the prompt; then the agent is closed.
        var acp_done_ms: i64 = 0;
        if (self.acp) |c| {
            c.start() catch |err| {
                child.kill(io);
                return err;
            };
            self.flushAcp(&child);
        }
        {
            var mr_buf: std.Io.File.MultiReader.Buffer(2) = undefined;
            var mr: std.Io.File.MultiReader = undefined;
            mr.init(gpa, io, mr_buf.toStreams(), &.{ child.stdout.?, child.stderr.? });
            defer mr.deinit();
            const out_r = mr.reader(0);
            const err_r = mr.reader(1);
            const tick: std.Io.Timeout = .{ .duration = .{ .raw = std.Io.Duration.fromMilliseconds(500), .clock = .awake } };
            while (true) {
                if (mr.fill(256, tick)) |_| {} else |err| switch (err) {
                    error.EndOfStream => break,
                    error.Timeout => {},
                    else => return err,
                }
                while (std.mem.indexOfScalar(u8, out_r.buffered(), '\n')) |nl| {
                    self.handleLine(std.mem.trim(u8, out_r.buffered()[0..nl], " \r\t"));
                    out_r.toss(nl + 1);
                }
                if (self.acp) |c| {
                    self.flushAcp(&child);
                    if (c.done) {
                        if (acp_done_ms == 0) {
                            acp_done_ms = nowMs(io);
                            if (child.stdin) |f| {
                                f.close(io);
                                child.stdin = null;
                            }
                        } else if (nowMs(io) - acp_done_ms > 3000) {
                            killed = true;
                            break;
                        }
                    }
                }
                const eb = err_r.buffered();
                if (eb.len > 0) {
                    self.stderr_tail.appendSlice(gpa, eb) catch {};
                    if (self.stderr_tail.items.len > 16 * 1024) {
                        const drop = self.stderr_tail.items.len - 8 * 1024;
                        self.stderr_tail.replaceRange(gpa, 0, drop, &.{}) catch {};
                    }
                    err_r.toss(eb.len);
                }
                mgr.mutex.lockUncancelable(io);
                const cancel = self.session.cancel_requested;
                const idle = nowMs(io) - self.session.last_activity_ms > IDLE_TIMEOUT_MS;
                mgr.mutex.unlock(io);
                if (cancel or idle) {
                    if (idle and !cancel) self.fail("The agent stopped responding for 15 minutes, so it was stopped.");
                    killed = true;
                    break;
                }
            }
            const rest = std.mem.trim(u8, out_r.buffered(), " \r\n\t");
            if (rest.len > 0) self.handleLine(rest);
        }
        if (killed) {
            child.kill(io);
            return if (self.acp) |c| (if (c.done) 0 else -1) else -1;
        }
        if (self.acp) |c| {
            const term = try child.wait(io);
            _ = term;
            // A finished conversation counts as success even if the agent exits oddly when closed.
            return if (c.done) 0 else -1;
        }
        const term = try child.wait(io);
        return switch (term) {
            .exited => |c| @intCast(c),
            else => -1,
        };
    }

    fn handleLine(self: *Worker, line: []const u8) void {
        if (line.len == 0 or line[0] != '{') return;
        const gpa = self.mgr.gpa;
        var parsed = std.json.parseFromSlice(std.json.Value, gpa, line, .{}) catch return;
        defer parsed.deinit();
        const v = parsed.value;
        if (v != .object) return;
        const mgr = self.mgr;
        mgr.mutex.lockUncancelable(mgr.io);
        defer mgr.mutex.unlock(mgr.io);
        switch (self.session.provider) {
            .claude => self.claudeEvent(v),
            .codex => self.codexEvent(v),
            .antigravity => if (self.acp) |c| {
                var sink: AcpSink = .{ .worker = self };
                c.handle(v, &sink) catch {};
                if (c.saw_error) self.saw_error = true;
                if (c.done and !c.saw_error) self.saw_result = true;
            },
        }
    }

    /// Writes queued ACP messages to the agent's stdin (outside the session mutex).
    fn flushAcp(self: *Worker, child: *std.process.Child) void {
        const c = self.acp orelse return;
        if (c.out.items.len == 0) return;
        defer c.out.clearRetainingCapacity();
        const f = child.stdin orelse return;
        f.writeStreamingAll(self.mgr.io, c.out.items) catch {};
    }

    const AcpSink = struct {
        worker: *Worker,

        pub fn on(self: *AcpSink, o: acp.Out) void {
            const w = self.worker;
            const gpa = w.mgr.gpa;
            switch (o) {
                .text => |t| w.emit(.{ .kind = "text", .text = t, .delta = true }),
                .tool => |t| {
                    // Paths outside the session's folders show as just the file name.
                    const rel = w.relativize(t.detail);
                    const detail = if (std.fs.path.isAbsolute(rel)) std.fs.path.basename(rel) else rel;
                    w.emit(.{ .kind = "tool", .tool = t.name, .detail = detail });
                },
                .status => |t| w.emit(.{ .kind = "status", .text = t }),
                .err => |t| {
                    Session.setStr(gpa, &w.session.last_error, t);
                    w.emit(.{ .kind = "error", .text = t });
                },
                .session_id => |sid| Session.setStr(gpa, &w.session.provider_session_id, sid),
                .usage => |u| {
                    w.session.input_tokens += u.input;
                    w.session.output_tokens += u.output;
                    w.session.cached_tokens += u.cached;
                },
            }
        }
    };

    fn emit(self: *Worker, ev: EventInput) void {
        self.mgr.emitLocked(self.session, ev);
    }

    fn toolDetail(self: *Worker, input: ?std.json.Value) []const u8 {
        const v = input orelse return "";
        if (v != .object) return "";
        const keys = [_][]const u8{ "file_path", "path", "absolute_path", "pattern", "command", "chapter_id", "query", "url" };
        for (keys) |k| {
            if (json_util.getObjString(v, k)) |s| return self.relativize(s);
        }
        return "";
    }

    /// Shows paths relative to the working folder so the UI never exposes absolute paths.
    fn relativize(self: *Worker, s: []const u8) []const u8 {
        for ([_][]const u8{ self.cwd, self.include_dir }) |root| {
            if (root.len > 0 and std.mem.startsWith(u8, s, root)) {
                const rest = s[root.len..];
                return std.mem.trimStart(u8, rest, "/\\");
            }
        }
        return s[0..@min(s.len, 200)];
    }

    fn claudeEvent(self: *Worker, v: std.json.Value) void {
        const t = json_util.getObjString(v, "type") orelse return;
        if (std.mem.eql(u8, t, "system")) {
            const sub = json_util.getObjString(v, "subtype") orelse "";
            if (!std.mem.eql(u8, sub, "init")) return;
            if (json_util.getObjString(v, "session_id")) |sid| Session.setStr(self.mgr.gpa, &self.session.provider_session_id, sid);
            self.emit(.{ .kind = "status", .text = "Thinking" });
        } else if (std.mem.eql(u8, t, "assistant")) {
            const msg = v.object.get("message") orelse return;
            for (json_util.getObjArray(msg, "content") orelse &.{}) |c| {
                const ct = json_util.getObjString(c, "type") orelse continue;
                if (std.mem.eql(u8, ct, "text")) {
                    const text = json_util.getObjString(c, "text") orelse "";
                    if (text.len > 0) self.emit(.{ .kind = "text", .text = text });
                } else if (std.mem.eql(u8, ct, "tool_use")) {
                    const name = json_util.getObjString(c, "name") orelse "tool";
                    self.emit(.{ .kind = "tool", .tool = name, .detail = self.toolDetail(c.object.get("input")) });
                }
            }
        } else if (std.mem.eql(u8, t, "result")) {
            self.saw_result = true;
            if (json_util.getObjString(v, "session_id")) |sid| Session.setStr(self.mgr.gpa, &self.session.provider_session_id, sid);
            if (v.object.get("usage")) |u| {
                self.session.input_tokens += @intCast(@max(0, json_util.getObjInt(u, "input_tokens") orelse 0));
                self.session.output_tokens += @intCast(@max(0, json_util.getObjInt(u, "output_tokens") orelse 0));
                self.session.cached_tokens += @intCast(@max(0, json_util.getObjInt(u, "cache_read_input_tokens") orelse 0));
            }
            if (v.object.get("total_cost_usd")) |c| switch (c) {
                .float => |f| self.session.cost_usd += f,
                else => {},
            };
            if (json_util.getObjBool(v, "is_error") orelse false) {
                self.saw_error = true;
                const r = json_util.getObjString(v, "result") orelse "The agent reported an error.";
                Session.setStr(self.mgr.gpa, &self.session.last_error, r);
                self.emit(.{ .kind = "error", .text = r });
            }
        }
    }

    fn codexEvent(self: *Worker, v: std.json.Value) void {
        const t = json_util.getObjString(v, "type") orelse return;
        if (std.mem.eql(u8, t, "thread.started")) {
            if (json_util.getObjString(v, "thread_id")) |tid| Session.setStr(self.mgr.gpa, &self.session.provider_session_id, tid);
            self.emit(.{ .kind = "status", .text = "Thinking" });
        } else if (std.mem.eql(u8, t, "item.started") or std.mem.eql(u8, t, "item.completed")) {
            const item = v.object.get("item") orelse return;
            const it = json_util.getObjString(item, "type") orelse return;
            const completed = std.mem.eql(u8, t, "item.completed");
            if (std.mem.eql(u8, it, "agent_message") and completed) {
                const text = json_util.getObjString(item, "text") orelse "";
                if (text.len > 0) self.emit(.{ .kind = "text", .text = text });
            } else if (std.mem.eql(u8, it, "command_execution") and !completed) {
                self.emit(.{ .kind = "tool", .tool = "Shell", .detail = json_util.getObjString(item, "command") orelse "" });
            } else if (std.mem.eql(u8, it, "mcp_tool_call") and !completed) {
                self.emit(.{ .kind = "tool", .tool = json_util.getObjString(item, "tool") orelse "mcp", .detail = "" });
            } else if (std.mem.eql(u8, it, "file_change") and completed) {
                for (json_util.getObjArray(item, "changes") orelse &.{}) |c| {
                    self.emit(.{ .kind = "tool", .tool = "Edit", .detail = self.relativize(json_util.getObjString(c, "path") orelse "") });
                }
            }
        } else if (std.mem.eql(u8, t, "turn.completed")) {
            self.saw_result = true;
            if (v.object.get("usage")) |u| {
                self.session.input_tokens += @intCast(@max(0, json_util.getObjInt(u, "input_tokens") orelse 0));
                self.session.output_tokens += @intCast(@max(0, json_util.getObjInt(u, "output_tokens") orelse 0));
                self.session.cached_tokens += @intCast(@max(0, json_util.getObjInt(u, "cached_input_tokens") orelse 0));
            }
        } else if (std.mem.eql(u8, t, "turn.failed") or std.mem.eql(u8, t, "error")) {
            self.saw_error = true;
            const msg = blk: {
                if (json_util.getObjString(v, "message")) |m| break :blk m;
                if (v.object.get("error")) |e| if (json_util.getObjString(e, "message")) |m| break :blk m;
                break :blk "Codex reported an error.";
            };
            Session.setStr(self.mgr.gpa, &self.session.last_error, msg);
            self.emit(.{ .kind = "error", .text = msg });
        }
    }

};

// ---------------------------------------------------------------- filesystem helpers

fn freeList(gpa: Allocator, list: *std.ArrayList([]u8)) void {
    for (list.items) |p| gpa.free(p);
    list.deinit(gpa);
}

fn isHiddenRel(rel: []const u8) bool {
    if (rel.len > 0 and rel[0] == '.') return true;
    return std.mem.indexOf(u8, rel, "/.") != null or std.mem.indexOf(u8, rel, "\\.") != null;
}

fn listFilesRel(gpa: Allocator, io: std.Io, root: []const u8) !std.ArrayList([]u8) {
    var out: std.ArrayList([]u8) = .empty;
    errdefer freeList(gpa, &out);
    var dir = std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch return out;
    defer dir.close(io);
    var walker = try dir.walk(gpa);
    defer walker.deinit();
    while (try walker.next(io)) |e| {
        if (e.kind != .file) continue;
        if (isHiddenRel(e.path)) continue;
        const p = try gpa.dupe(u8, e.path);
        for (p) |*c| if (c.* == '\\') {
            c.* = '/';
        };
        try out.append(gpa, p);
    }
    return out;
}

fn filesEqual(gpa: Allocator, io: std.Io, a_root: []const u8, b_root: []const u8, rel: []const u8) !bool {
    const ap = try std.fs.path.join(gpa, &.{ a_root, rel });
    defer gpa.free(ap);
    const bp = try std.fs.path.join(gpa, &.{ b_root, rel });
    defer gpa.free(bp);
    const a = std.Io.Dir.cwd().readFileAlloc(io, ap, gpa, .limited(64 * 1024 * 1024)) catch return false;
    defer gpa.free(a);
    const b = std.Io.Dir.cwd().readFileAlloc(io, bp, gpa, .limited(64 * 1024 * 1024)) catch return false;
    defer gpa.free(b);
    return std.mem.eql(u8, a, b);
}

fn copyFile(gpa: Allocator, io: std.Io, src: []const u8, dst: []const u8) !void {
    const data = try std.Io.Dir.cwd().readFileAlloc(io, src, gpa, .limited(64 * 1024 * 1024));
    defer gpa.free(data);
    if (std.fs.path.dirname(dst)) |d| try std.Io.Dir.cwd().createDirPath(io, d);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = dst, .data = data });
}

/// Removes `plugins/…` entries (a course's carried plugins) from a relative file list.
fn dropCarried(gpa: Allocator, list: *std.ArrayList([]u8)) void {
    var i: usize = 0;
    while (i < list.items.len) {
        const p = list.items[i];
        if (std.mem.startsWith(u8, p, plugin_carry.CARRIED_DIR ++ "/")) {
            gpa.free(p);
            _ = list.orderedRemove(i);
        } else i += 1;
    }
}

fn copyTreeSkippingDot(gpa: Allocator, io: std.Io, src: []const u8, dst: []const u8) !void {
    var files = try listFilesRel(gpa, io, src);
    defer freeList(gpa, &files);
    try std.Io.Dir.cwd().createDirPath(io, dst);
    for (files.items) |rel| {
        const s = try std.fs.path.join(gpa, &.{ src, rel });
        defer gpa.free(s);
        const d = try std.fs.path.join(gpa, &.{ dst, rel });
        defer gpa.free(d);
        try copyFile(gpa, io, s, d);
    }
}

fn latestChild(gpa: Allocator, io: std.Io, root: []const u8) !?[]u8 {
    var dir = std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var best: ?[]u8 = null;
    var best_n: i64 = -1;
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (e.kind != .directory) continue;
        const n = std.fmt.parseInt(i64, e.name, 10) catch continue;
        if (n > best_n) {
            if (best) |b| gpa.free(b);
            best = try gpa.dupe(u8, e.name);
            best_n = n;
        }
    }
    return best;
}

fn gitCommitIfRepo(gpa: Allocator, io: std.Io, dir: []const u8, message: []const u8) bool {
    const git_dir = std.fs.path.join(gpa, &.{ dir, ".git" }) catch return false;
    defer gpa.free(git_dir);
    var d = std.Io.Dir.cwd().openDir(io, git_dir, .{}) catch return false;
    d.close(io);
    var add = process_runner.runCapture(gpa, io, &.{ "git", "add", "-A" }, dir, 30_000, 256 * 1024) catch return false;
    defer add.deinit(gpa);
    if (add.exit_code != 0) return false;
    const msg = if (message.len > 0) message else "Accept agent changes (B2Course)";
    var commit = process_runner.runCapture(gpa, io, &.{ "git", "-c", "user.name=B2Course", "-c", "user.email=b2course@localhost", "commit", "-q", "-m", msg }, dir, 30_000, 256 * 1024) catch return false;
    defer commit.deinit(gpa);
    return commit.exit_code == 0;
}
