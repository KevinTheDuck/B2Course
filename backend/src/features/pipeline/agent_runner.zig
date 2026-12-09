const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const core_environ = @import("../../core/environ.zig");
const json_util = @import("../../core/json_util.zig");
const book_ingest = @import("book_ingest.zig");

pub const JobStatus = enum {
    queued,
    running,
    completed,
    failed,
    cancelled,

    pub fn asString(self: JobStatus) []const u8 {
        return switch (self) {
            .queued => "queued",
            .running => "running",
            .completed => "completed",
            .failed => "failed",
            .cancelled => "cancelled",
        };
    }
};

fn isCliInstalled(gpa: Allocator, io: std.Io, bin_name: []const u8) bool {
    const argv_posix = [_][]const u8{ "/bin/sh", "-c", "command -v \"$1\" >/dev/null 2>&1", "sh", bin_name };
    const argv_win = [_][]const u8{ "where", bin_name };
    const argv: []const []const u8 = if (builtin.os.tag == .windows) &argv_win else &argv_posix;
    const res = std.process.run(gpa, io, .{
        .argv = argv,
        .environ_map = core_environ.get(),
        .stdout_limit = .limited(4096),
        .stderr_limit = .limited(4096),
        .timeout = .{ .duration = .{ .raw = std.Io.Duration.fromMilliseconds(1500), .clock = .awake } },
    }) catch return false;
    defer gpa.free(res.stdout);
    defer gpa.free(res.stderr);
    return switch (res.term) {
        .exited => |c| c == 0,
        else => false,
    };
}

fn appendUniqueModel(gpa: Allocator, list: *std.ArrayList([]const u8), model: []const u8) void {
    const trimmed = std.mem.trim(u8, model, " \t\r\n");
    if (trimmed.len == 0) return;
    for (list.items) |existing| {
        if (std.mem.eql(u8, existing, trimmed)) return;
    }
    const dup = gpa.dupe(u8, trimmed) catch return;
    list.append(gpa, dup) catch gpa.free(dup);
}

fn readJsonFileFieldModel(gpa: Allocator, io: std.Io, path: []const u8) ?[]u8 {
    const raw = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(256 * 1024)) catch return null;
    defer gpa.free(raw);
    var parsed = std.json.parseFromSlice(std.json.Value, gpa, raw, .{}) catch return null;
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    if (parsed.value.object.get("model")) |mv| {
        if (mv == .string and mv.string.len > 0) {
            return gpa.dupe(u8, mv.string) catch null;
        }
        if (mv == .object) {
            if (json_util.getObjString(mv, "name")) |nm| {
                if (nm.len > 0) return gpa.dupe(u8, nm) catch null;
            }
        }
    }
    return null;
}

fn readCodexTomlModel(gpa: Allocator, io: std.Io, path: []const u8) ?[]u8 {
    const raw = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(128 * 1024)) catch return null;
    defer gpa.free(raw);
    var lines = std.mem.splitScalar(u8, raw, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0 or trimmed[0] == '#' or trimmed[0] == '[') break_or_cont: {
            if (trimmed.len == 0 or trimmed[0] == '#') break :break_or_cont;
            // stop reading top-level model once a table section begins
            return null;
        }
        if (std.mem.startsWith(u8, trimmed, "model")) {
            if (std.mem.indexOfScalar(u8, trimmed, '=')) |eq_idx| {
                const key = std.mem.trim(u8, trimmed[0..eq_idx], " \t");
                if (std.mem.eql(u8, key, "model")) {
                    var val = std.mem.trim(u8, trimmed[eq_idx + 1 ..], " \t");
                    if (val.len >= 2 and (val[0] == '"' or val[0] == '\'')) {
                        const q = val[0];
                        if (std.mem.indexOfScalarPos(u8, val, 1, q)) |end_q| {
                            val = val[1..end_q];
                            if (val.len > 0) return gpa.dupe(u8, val) catch null;
                        }
                    }
                }
            }
        }
    }
    return null;
}

fn readCodexModelsCache(gpa: Allocator, io: std.Io, path: []const u8, models: *std.ArrayList([]const u8)) void {
    const raw = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1024 * 1024)) catch return;
    defer gpa.free(raw);
    var parsed = std.json.parseFromSlice(std.json.Value, gpa, raw, .{}) catch return;
    defer parsed.deinit();
    if (parsed.value != .object) return;
    const arr = json_util.getObjArray(parsed.value, "models") orelse return;
    for (arr) |item| {
        if (item == .object) {
            if (json_util.getObjString(item, "slug")) |slug| {
                appendUniqueModel(gpa, models, slug);
                if (models.items.len >= 32) break;
            }
        }
    }
}

/// Lists models from `<cli> models` (OpenCode, Antigravity): the first word of each line.
fn queryCliModels(gpa: Allocator, io: std.Io, bin: []const u8, models: *std.ArrayList([]const u8)) void {
    const argv = [_][]const u8{ bin, "models" };
    const res = std.process.run(gpa, io, .{
        .argv = &argv,
        .environ_map = core_environ.get(),
        .stdout_limit = .limited(256 * 1024),
        .stderr_limit = .limited(32 * 1024),
        .timeout = .{ .duration = .{ .raw = std.Io.Duration.fromMilliseconds(8000), .clock = .awake } },
    }) catch return;
    defer gpa.free(res.stdout);
    defer gpa.free(res.stderr);
    const ok = switch (res.term) {
        .exited => |c| c == 0,
        else => false,
    };
    if (!ok) return;
    var lines = std.mem.splitScalar(u8, res.stdout, '\n');
    while (lines.next()) |ln| {
        const t = std.mem.trim(u8, ln, " \t\r");
        if (t.len == 0 or std.mem.startsWith(u8, t, "#") or std.mem.startsWith(u8, t, "Using") or std.mem.startsWith(u8, t, "Fetching")) continue;
        // take first whitespace token if annotated
        var tok_it = std.mem.tokenizeAny(u8, t, " \t");
        if (tok_it.next()) |first_tok| {
            appendUniqueModel(gpa, models, first_tok);
        }
        if (models.items.len >= 40) break;
    }
}

pub fn discoverProvidersJsonAlloc(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"providers\":[");

    const defs = [_]struct { id: []const u8, label: []const u8, bin: []const u8 }{
        .{ .id = "claude", .label = "Claude Code", .bin = "claude" },
        .{ .id = "codex", .label = "Codex CLI", .bin = "codex" },
        .{ .id = "antigravity", .label = "Antigravity", .bin = "agy" },
        .{ .id = "opencode", .label = "OpenCode", .bin = "opencode" },
    };

    for (defs, 0..) |def, idx| {
        if (idx > 0) try w.writeByte(',');
        const installed = isCliInstalled(gpa, io, def.bin);
        var models: std.ArrayList([]const u8) = .empty;
        defer {
            for (models.items) |m| gpa.free(m);
            models.deinit(gpa);
        }

        const default_model: []const u8 = "default";
        var source_label: []const u8 = "harness aliases";

        if (std.mem.eql(u8, def.id, "claude")) {
            appendUniqueModel(gpa, &models, "default");
            if (cfg.home_dir.len > 0) {
                const p = try std.fs.path.join(gpa, &.{ cfg.home_dir, ".claude", "settings.json" });
                defer gpa.free(p);
                if (readJsonFileFieldModel(gpa, io, p)) |m| {
                    defer gpa.free(m);
                    appendUniqueModel(gpa, &models, m);
                    source_label = "~/.claude/settings.json + aliases";
                }
            }
            appendUniqueModel(gpa, &models, "sonnet");
            appendUniqueModel(gpa, &models, "opus");
            appendUniqueModel(gpa, &models, "haiku");
        } else if (std.mem.eql(u8, def.id, "codex")) {
            appendUniqueModel(gpa, &models, "default");
            if (cfg.home_dir.len > 0) {
                const tp = try std.fs.path.join(gpa, &.{ cfg.home_dir, ".codex", "config.toml" });
                defer gpa.free(tp);
                if (readCodexTomlModel(gpa, io, tp)) |m| {
                    defer gpa.free(m);
                    appendUniqueModel(gpa, &models, m);
                    source_label = "~/.codex/config.toml";
                }
                const cp = try std.fs.path.join(gpa, &.{ cfg.home_dir, ".codex", "models_cache.json" });
                defer gpa.free(cp);
                const before = models.items.len;
                readCodexModelsCache(gpa, io, cp, &models);
                if (models.items.len > before) {
                    source_label = "~/.codex/models_cache.json";
                }
            }
        } else if (std.mem.eql(u8, def.id, "antigravity")) {
            appendUniqueModel(gpa, &models, "default");
            if (installed) {
                const before = models.items.len;
                queryCliModels(gpa, io, "agy", &models);
                if (models.items.len > before) {
                    source_label = "`agy models`";
                }
            }
        } else if (std.mem.eql(u8, def.id, "opencode")) {
            appendUniqueModel(gpa, &models, "default");
            if (installed) {
                const before = models.items.len;
                queryCliModels(gpa, io, "opencode", &models);
                if (models.items.len > before) {
                    source_label = "`opencode models`";
                }
            }
        }

        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, def.id);
        try w.writeAll(",\"label\":");
        try json_util.writeJsonString(w, def.label);
        try w.print(",\"installed\":{s},\"default_model\":", .{if (installed) "true" else "false"});
        try json_util.writeJsonString(w, default_model);
        try w.writeAll(",\"source\":");
        try json_util.writeJsonString(w, source_label);
        try w.writeAll(",\"models\":[");
        for (models.items, 0..) |m, mi| {
            if (mi > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, m);
        }
        try w.writeAll("]}");
    }

    try w.writeAll("]}");
    return aw.toOwnedSlice();
}

pub const JobRecord = struct {
    job_id: []const u8,
    book_id: []const u8,
    course_id: []const u8,
    provider: []const u8,
    model: []const u8,
    mode: []const u8,
    feedback: []const u8,
    target_chapter_id: []const u8,
    status: JobStatus,
    current_slice: []const u8,
    completed_slices: usize,
    total_slices: usize,
    cancel_requested: bool = false,
    logs: std.ArrayList([]const u8),

    pub fn appendLog(self: *JobRecord, gpa: Allocator, msg: []const u8) void {
        const dup = gpa.dupe(u8, msg) catch return;
        self.logs.append(gpa, dup) catch {
            gpa.free(dup);
            return;
        };
        if (self.logs.items.len > 500) {
            const old = self.logs.orderedRemove(0);
            gpa.free(old);
        }
    }

    pub fn writeJson(self: *const JobRecord, w: *std.Io.Writer) !void {
        try w.writeAll("{\"job_id\":");
        try json_util.writeJsonString(w, self.job_id);
        try w.writeAll(",\"book_id\":");
        try json_util.writeJsonString(w, self.book_id);
        try w.writeAll(",\"course_id\":");
        try json_util.writeJsonString(w, self.course_id);
        try w.writeAll(",\"provider\":");
        try json_util.writeJsonString(w, self.provider);
        try w.writeAll(",\"model\":");
        try json_util.writeJsonString(w, self.model);
        try w.writeAll(",\"mode\":");
        try json_util.writeJsonString(w, self.mode);
        try w.writeAll(",\"feedback\":");
        try json_util.writeJsonString(w, self.feedback);
        try w.writeAll(",\"target_chapter_id\":");
        try json_util.writeJsonString(w, self.target_chapter_id);
        try w.writeAll(",\"status\":");
        try json_util.writeJsonString(w, self.status.asString());
        try w.writeAll(",\"current_slice\":");
        try json_util.writeJsonString(w, self.current_slice);
        try w.print(",\"completed_slices\":{d},\"total_slices\":{d},\"logs\":[", .{
            self.completed_slices,
            self.total_slices,
        });
        for (self.logs.items, 0..) |l, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, l);
        }
        try w.writeAll("]}");
    }
};

pub const JobManager = struct {
    gpa: Allocator,
    io: std.Io,
    cfg: config_mod.AppConfig,
    mutex: std.Io.Mutex = .init,
    jobs: std.ArrayList(*JobRecord) = .empty,
    next_id: usize = 1,

    pub fn init(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig) JobManager {
        return .{
            .gpa = gpa,
            .io = io,
            .cfg = cfg,
        };
    }

    pub fn deinit(self: *JobManager) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        for (self.jobs.items) |j| {
            self.gpa.free(j.job_id);
            self.gpa.free(j.book_id);
            self.gpa.free(j.course_id);
            self.gpa.free(j.provider);
            self.gpa.free(j.model);
            self.gpa.free(j.mode);
            self.gpa.free(j.feedback);
            self.gpa.free(j.target_chapter_id);
            self.gpa.free(j.current_slice);
            for (j.logs.items) |l| self.gpa.free(l);
            j.logs.deinit(self.gpa);
            self.gpa.destroy(j);
        }
        self.jobs.deinit(self.gpa);
    }

    pub fn startJob(
        self: *JobManager,
        book_id: []const u8,
        course_id: []const u8,
        provider: []const u8,
        model: []const u8,
        mode: []const u8,
        feedback: []const u8,
        target_chapter_id: []const u8,
        chapter_filter: []const []const u8,
    ) !*JobRecord {
        const is_revise = std.mem.eql(u8, mode, "revise");
        var target_slices: std.ArrayList([]const u8) = .empty;
        errdefer {
            for (target_slices.items) |s| self.gpa.free(s);
            target_slices.deinit(self.gpa);
        }

        if (!is_revise) {
            var idx = try book_ingest.loadBookIndex(self.gpa, self.io, self.cfg.sources_dir, book_id);
            defer idx.deinit(self.gpa);

            for (idx.slices) |s| {
                if (chapter_filter.len > 0) {
                    var matched = false;
                    for (chapter_filter) |cf| {
                        if (std.mem.eql(u8, cf, s.chapter_id)) {
                            matched = true;
                            break;
                        }
                    }
                    if (!matched) continue;
                }
                try target_slices.append(self.gpa, try self.gpa.dupe(u8, s.slice_id));
            }
        } else {
            const label = if (target_chapter_id.len > 0) target_chapter_id else course_id;
            try target_slices.append(self.gpa, try self.gpa.dupe(u8, label));
        }

        self.mutex.lockUncancelable(self.io);
        const jid = try std.fmt.allocPrint(self.gpa, "job-{d}", .{self.next_id});
        self.next_id += 1;

        const job = try self.gpa.create(JobRecord);
        job.* = .{
            .job_id = jid,
            .book_id = try self.gpa.dupe(u8, book_id),
            .course_id = try self.gpa.dupe(u8, course_id),
            .provider = try self.gpa.dupe(u8, provider),
            .model = try self.gpa.dupe(u8, model),
            .mode = try self.gpa.dupe(u8, if (is_revise) "revise" else "convert"),
            .feedback = try self.gpa.dupe(u8, feedback),
            .target_chapter_id = try self.gpa.dupe(u8, target_chapter_id),
            .status = .queued,
            .current_slice = try self.gpa.dupe(u8, if (target_slices.items.len > 0) target_slices.items[0] else ""),
            .completed_slices = 0,
            .total_slices = target_slices.items.len,
            .logs = .empty,
        };
        job.appendLog(self.gpa, if (is_revise) "Revision queued" else "Conversion queued");
        try self.jobs.append(self.gpa, job);
        self.mutex.unlock(self.io);

        const slice_list = try target_slices.toOwnedSlice(self.gpa);
        const ctx = try self.gpa.create(WorkerCtx);
        ctx.* = .{
            .mgr = self,
            .job = job,
            .slices = slice_list,
        };

        const t = try std.Thread.spawn(.{}, workerMain, .{ctx});
        t.detach();

        return job;
    }

    pub fn listJobsJsonAlloc(self: *JobManager, gpa: Allocator) ![]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        var aw: std.Io.Writer.Allocating = .init(gpa);
        errdefer aw.deinit();
        const w = &aw.writer;
        try w.writeAll("{\"jobs\":[");
        for (self.jobs.items, 0..) |j, i| {
            if (i > 0) try w.writeByte(',');
            try j.writeJson(w);
        }
        try w.writeAll("]}");
        return aw.toOwnedSlice();
    }

    pub fn getJobJsonAlloc(self: *JobManager, gpa: Allocator, job_id: []const u8) !?[]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        for (self.jobs.items) |j| {
            if (std.mem.eql(u8, j.job_id, job_id)) {
                var aw: std.Io.Writer.Allocating = .init(gpa);
                errdefer aw.deinit();
                try j.writeJson(&aw.writer);
                return try aw.toOwnedSlice();
            }
        }
        return null;
    }

    pub fn cancelJob(self: *JobManager, job_id: []const u8) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        for (self.jobs.items) |j| {
            if (std.mem.eql(u8, j.job_id, job_id)) {
                j.cancel_requested = true;
                if (j.status == .queued) j.status = .cancelled;
                j.appendLog(self.gpa, "Cancellation requested");
                return true;
            }
        }
        return false;
    }
};

// Helper extension on JobRecord
const JobRecordHelper = struct {};
fn appendLogFmt(job: *JobRecord, gpa: Allocator, comptime fmt: []const u8, args: anytype) void {
    const msg = std.fmt.allocPrint(gpa, fmt, args) catch return;
    defer gpa.free(msg);
    job.appendLog(gpa, msg);
}

// Add method via free helper
fn appendLogAlloc(job: *JobRecord, gpa: Allocator, msg: []const u8) !void {
    job.appendLog(gpa, msg);
}

const WorkerCtx = struct {
    mgr: *JobManager,
    job: *JobRecord,
    slices: []const []const u8,
};

fn workerMain(ctx: *WorkerCtx) void {
    defer {
        for (ctx.slices) |s| ctx.mgr.gpa.free(s);
        ctx.mgr.gpa.free(ctx.slices);
        ctx.mgr.gpa.destroy(ctx);
    }

    const mgr = ctx.mgr;
    const job = ctx.job;
    const gpa = mgr.gpa;
    const io = mgr.io;

    mgr.mutex.lockUncancelable(io);
    if (job.cancel_requested) {
        job.status = .cancelled;
        mgr.mutex.unlock(io);
        return;
    }
    job.status = .running;
    mgr.mutex.unlock(io);

    // Prepare MCP config file for claude CLI
    const exe_path: [:0]u8 = std.process.executablePathAlloc(io, gpa) catch gpa.dupeSentinel(u8, "b2course", 0) catch return;
    defer gpa.free(exe_path);

    const mcp_cfg_path = std.fs.path.join(gpa, &.{ mgr.cfg.data_dir, "pipeline-mcp.json" }) catch return;
    defer gpa.free(mcp_cfg_path);
    {
        var cfg_aw: std.Io.Writer.Allocating = .init(gpa);
        defer cfg_aw.deinit();
        const w = &cfg_aw.writer;
        w.writeAll("{\"mcpServers\":{\"b2course\":{\"command\":") catch {};
        json_util.writeJsonString(w, exe_path) catch {};
        w.writeAll(",\"args\":[\"mcp\",\"--courses-dir\",") catch {};
        json_util.writeJsonString(w, mgr.cfg.courses_dir) catch {};
        w.writeAll(",\"--plugins-dir\",") catch {};
        json_util.writeJsonString(w, mgr.cfg.plugins_dir) catch {};
        w.writeAll(",\"--sources-dir\",") catch {};
        json_util.writeJsonString(w, mgr.cfg.sources_dir) catch {};
        w.writeAll("]}}}") catch {};
        std.Io.Dir.cwd().writeFile(io, .{ .sub_path = mcp_cfg_path, .data = cfg_aw.writer.buffered() }) catch {};
    }

    const is_revise = std.mem.eql(u8, job.mode, "revise");
    const has_explicit_model = job.model.len > 0 and
        !std.mem.eql(u8, job.model, "default") and
        !std.mem.eql(u8, job.model, "auto");

    for (ctx.slices, 0..) |slice_id, idx| {
        mgr.mutex.lockUncancelable(io);
        if (job.cancel_requested) {
            job.status = .cancelled;
            job.appendLog(gpa, "Job cancelled by user");
            mgr.mutex.unlock(io);
            return;
        }
        gpa.free(job.current_slice);
        job.current_slice = gpa.dupe(u8, slice_id) catch "";
        appendLogFmt(job, gpa, "[{d}/{d}] {s} '{s}' via {s} ({s})...", .{
            idx + 1,
            ctx.slices.len,
            if (is_revise) "Revising" else "Converting slice",
            slice_id,
            job.provider,
            if (has_explicit_model) job.model else "harness default",
        });
        mgr.mutex.unlock(io);

        const prompt = if (is_revise)
            tryRevisePrompt(gpa, job) catch {
                markFailed(mgr, job, "Out of memory constructing revision prompt");
                return;
            }
        else
            tryConvertPrompt(gpa, job, slice_id) catch {
                markFailed(mgr, job, "Out of memory constructing prompt");
                return;
            };
        defer gpa.free(prompt);

        var argv_buf: [10][]const u8 = undefined;
        var argc: usize = 0;

        if (std.mem.eql(u8, job.provider, "codex")) {
            argv_buf[argc] = "codex";
            argc += 1;
            argv_buf[argc] = "exec";
            argc += 1;
            if (has_explicit_model) {
                argv_buf[argc] = "--model";
                argc += 1;
                argv_buf[argc] = job.model;
                argc += 1;
            }
            argv_buf[argc] = prompt;
            argc += 1;
        } else if (std.mem.eql(u8, job.provider, "antigravity")) {
            // Antigravity's headless mode, which Google's Antigravity terms allow other apps to run.
            argv_buf[argc] = "agy";
            argc += 1;
            argv_buf[argc] = "-p";
            argc += 1;
            argv_buf[argc] = prompt;
            argc += 1;
            if (has_explicit_model) {
                argv_buf[argc] = "--model";
                argc += 1;
                argv_buf[argc] = job.model;
                argc += 1;
            }
        } else if (std.mem.eql(u8, job.provider, "opencode")) {
            argv_buf[argc] = "opencode";
            argc += 1;
            argv_buf[argc] = "run";
            argc += 1;
            if (has_explicit_model) {
                argv_buf[argc] = "--model";
                argc += 1;
                argv_buf[argc] = job.model;
                argc += 1;
            }
            argv_buf[argc] = prompt;
            argc += 1;
        } else {
            argv_buf[argc] = "claude";
            argc += 1;
            argv_buf[argc] = "--print";
            argc += 1;
            if (has_explicit_model) {
                argv_buf[argc] = "--model";
                argc += 1;
                argv_buf[argc] = job.model;
                argc += 1;
            }
            argv_buf[argc] = "--mcp-config";
            argc += 1;
            argv_buf[argc] = mcp_cfg_path;
            argc += 1;
            argv_buf[argc] = prompt;
            argc += 1;
        }

        const res = std.process.run(gpa, io, .{
            .argv = argv_buf[0..argc],
            .environ_map = core_environ.get(),
            .stdout_limit = .limited(2 * 1024 * 1024),
            .stderr_limit = .limited(512 * 1024),
            .timeout = .{ .duration = .{ .raw = std.Io.Duration.fromSeconds(600), .clock = .awake } },
        }) catch |err| {
            const msg = std.fmt.allocPrint(gpa, "Failed to invoke '{s}' CLI: {s}. Ensure the harness CLI is installed and authenticated.", .{ job.provider, @errorName(err) }) catch "Failed to invoke CLI";
            defer if (!std.mem.eql(u8, msg, "Failed to invoke CLI")) gpa.free(msg);
            markFailed(mgr, job, msg);
            return;
        };
        defer gpa.free(res.stdout);
        defer gpa.free(res.stderr);

        const ok = switch (res.term) {
            .exited => |c| c == 0,
            else => false,
        };
        if (!ok) {
            const msg = std.fmt.allocPrint(gpa, "CLI failed on {s}: {s}", .{ slice_id, res.stderr }) catch "CLI error";
            defer if (!std.mem.eql(u8, msg, "CLI error")) gpa.free(msg);
            markFailed(mgr, job, msg);
            return;
        }

        mgr.mutex.lockUncancelable(io);
        job.completed_slices += 1;
        appendLogFmt(job, gpa, "[{d}/{d}] Completed {s}", .{ idx + 1, ctx.slices.len, slice_id });
        mgr.mutex.unlock(io);
    }

    mgr.mutex.lockUncancelable(io);
    job.status = .completed;
    job.appendLog(gpa, if (is_revise) "Revision complete!" else "All target slices converted!");
    mgr.mutex.unlock(io);
}

fn tryConvertPrompt(gpa: Allocator, job: *const JobRecord, slice_id: []const u8) ![]u8 {
    if (job.feedback.len > 0) {
        return std.fmt.allocPrint(
            gpa,
            "Convert book slice '{s}' from book '{s}' into course '{s}' using the b2course MCP tools. " ++
                "1) Call get_next_slice(book_id='{s}', course_id='{s}', slice_id='{s}'). " ++
                "2) By default (authoring_mode == 'verbatim-uncompressed'), preserve core prose, code listings, tables (GFM pipes), and alerts verbatim into :::step blocks with diagrams (vertical flowchart TD when >4 nodes) and interactive checks/exercises. " ++
                "3) Additional user instructions: {s}\n" ++
                "4) Call validate_and_test_unit and fix any errors, then call commit_unit with ledger_patch.",
            .{ slice_id, job.book_id, job.course_id, job.book_id, job.course_id, slice_id, job.feedback },
        );
    }
    return std.fmt.allocPrint(
        gpa,
        "Convert book slice '{s}' from book '{s}' into course '{s}' using the b2course MCP tools. " ++
            "1) Call get_next_slice(book_id='{s}', course_id='{s}', slice_id='{s}'). " ++
            "2) By default (authoring_mode == 'verbatim-uncompressed'), preserve core prose, code listings, tables (GFM pipes), and alerts verbatim into :::step blocks with diagrams (vertical flowchart TD when >4 nodes) and interactive checks/exercises. " ++
            "3) Call validate_and_test_unit and fix any errors. " ++
            "4) Call commit_unit with the ledger_patch.",
        .{ slice_id, job.book_id, job.course_id, job.book_id, job.course_id, slice_id },
    );
}

fn tryRevisePrompt(gpa: Allocator, job: *const JobRecord) ![]u8 {
    if (job.target_chapter_id.len > 0) {
        return std.fmt.allocPrint(
            gpa,
            "Revise existing course '{s}', chapter '{s}' using the b2course workspace/MCP tools. " ++
                "User feedback to apply:\n{s}\n\n" ++
                "Inspect courses/{s}/chapters/{s}/lesson.md and exercises/, make clean edits addressing every point in the feedback, " ++
                "run validate_and_test_unit(course_id='{s}', chapter_id='{s}') to ensure zero warnings/errors and passing tests, " ++
                "and summarize what was changed.",
            .{ job.course_id, job.target_chapter_id, job.feedback, job.course_id, job.target_chapter_id, job.course_id, job.target_chapter_id },
        );
    }
    return std.fmt.allocPrint(
        gpa,
        "Revise existing course '{s}' across its chapters/metadata using the b2course workspace/MCP tools. " ++
            "User feedback to apply:\n{s}\n\n" ++
            "Apply the requested corrections cleanly, validate modified chapters via validate_and_test_unit, and summarize what was changed.",
        .{ job.course_id, job.feedback },
    );
}

fn markFailed(mgr: *JobManager, job: *JobRecord, msg: []const u8) void {
    mgr.mutex.lockUncancelable(mgr.io);
    defer mgr.mutex.unlock(mgr.io);
    job.status = .failed;
    job.appendLog(mgr.gpa, msg);
}
