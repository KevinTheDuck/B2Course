//! One setup job per course: everything the course needs, as one list with one combined progress.
//!
//!   1. OS components the tools need (macOS Command Line Tools, through Apple's own dialog)
//!   2. the tools: portable builds from the catalog, up to `parallel` downloading at once
//!   3. the course's own setup commands (course.json `setup`), run with the private tools only
//!   4. the runner plugin's preparation (its `env/setup`, for example building a module cache)
//!
//! Manual software (installer-only, proprietary) is listed with its download page; the learner
//! installs it. Steps after the tools are skipped when a tool they need failed.
//!
//!   "setup": [{ "label": "Install Python packages", "command": ["uv", "sync", "--frozen"] }]
//!
//! The program of a setup command must be one of the course's private tools; `${env}` in an
//! argument is the course's environment folder and `${course}` the course folder. Commands run in
//! the course folder with the tools' environment variables (`${env}` expanded there too).
const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("../../core/config.zig");
const json_util = @import("../../core/json_util.zig");
const process_runner = @import("../../core/process_runner.zig");
const env_svc = @import("../environments/service.zig");
const spec = @import("spec.zig");
const service = @import("service.zig");
const install = @import("install.zig");
const runtime = @import("runtime.zig");

/// Downloads running at the same time.
pub const parallel = 3;
const command_timeout_ms = 30 * 60 * 1000;
const os_component_wait_ms = 60 * 60 * 1000;

pub const Kind = enum { os_component, tool, manual, command, prepare };
pub const StepState = enum { pending, running, done, failed, skipped, waiting };
pub const JobState = enum { running, done, failed };

pub const Step = struct {
    kind: Kind,
    /// Tool or component id, plugin id for `prepare`, index for `command`.
    id: []const u8,
    label: []const u8,
    optional: bool = false,
    state: StepState = .pending,
    /// For tools: "download", "verify", "extract".
    phase: []const u8 = "",
    received: u64 = 0,
    total: u64 = 0,
    /// Download page of manual software.
    url: []const u8 = "",
    message_buf: [400]u8 = undefined,
    message_len: usize = 0,

    // Plan data, not shown.
    tool: ?spec.Tool = null,
    argv: []const []const u8 = &.{},
    /// Commands: what makes a finished run still valid (the command and the tool versions).
    key: []const u8 = "",

    pub fn message(self: *const Step) []const u8 {
        return self.message_buf[0..self.message_len];
    }
    fn setMessage(self: *Step, msg: []const u8) void {
        const n = @min(msg.len, self.message_buf.len);
        @memcpy(self.message_buf[0..n], msg[0..n]);
        self.message_len = n;
    }
};

pub const Job = struct {
    id: u32,
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    mutex: std.Io.Mutex = .init,
    course_id: []const u8,
    course_dir: []const u8,
    env_dir: []const u8,
    cfg: config_mod.AppConfig,
    state: JobState = .running,
    steps: []Step,
    /// Set by the job's thread as its very last action; only then may the job be freed.
    finished: std.atomic.Value(bool) = .init(false),

    fn lock(self: *Job, io: std.Io) void {
        self.mutex.lockUncancelable(io);
    }
    fn unlock(self: *Job, io: std.Io) void {
        self.mutex.unlock(io);
    }
};

const max_jobs = 8;
var jobs: [max_jobs]?*Job = @splat(null);
var next_job_id: u32 = 1;
var jobs_mutex: std.Io.Mutex = .init;

// ---- plan ----

fn hasStep(steps: []const Step, kind: Kind, id: []const u8) bool {
    for (steps) |s| if (s.kind == kind and std.mem.eql(u8, s.id, id)) return true;
    return false;
}

fn componentLabel(name: []const u8) []const u8 {
    if (std.mem.eql(u8, name, "command-line-tools")) return "Apple Command Line Tools";
    return name;
}

/// Where finished setup commands are remembered, so they run again only when they or the
/// course's tools change (or after Free space, which empties the folder).
fn stampPath(a: Allocator, env_dir: []const u8) ![]const u8 {
    return std.fs.path.join(a, &.{ env_dir, "setup-done.json" });
}

fn loadStamps(a: Allocator, io: std.Io, env_dir: []const u8) []const []const u8 {
    const raw = std.Io.Dir.cwd().readFileAlloc(io, stampPath(a, env_dir) catch return &.{}, a, .limited(1024 * 1024)) catch return &.{};
    const v = std.json.parseFromSliceLeaky(std.json.Value, a, raw, .{}) catch return &.{};
    return json_util.cloneStringArray(a, v, "commands") catch &.{};
}

fn saveStamp(a: Allocator, io: std.Io, env_dir: []const u8, key: []const u8) void {
    var list: std.ArrayList([]const u8) = .empty;
    list.appendSlice(a, loadStamps(a, io, env_dir)) catch return;
    for (list.items) |k| if (std.mem.eql(u8, k, key)) return;
    list.append(a, key) catch return;
    var aw: std.Io.Writer.Allocating = .init(a);
    aw.writer.writeAll("{\"commands\":[") catch return;
    for (list.items, 0..) |k, i| {
        if (i > 0) aw.writer.writeByte(',') catch return;
        json_util.writeJsonString(&aw.writer, k) catch return;
    }
    aw.writer.writeAll("]}\n") catch return;
    std.Io.Dir.cwd().createDirPath(io, env_dir) catch return;
    const path = stampPath(a, env_dir) catch return;
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = aw.writer.buffered() }) catch {};
}

/// The course's `setup` commands. Entries without a command are skipped.
fn parseCommands(a: Allocator, root: std.json.Value) ![]const Step {
    var out: std.ArrayList(Step) = .empty;
    const arr = json_util.getObjArray(root, "setup") orelse return out.items;
    for (arr, 0..) |item, i| {
        const argv = try spec.stringOrArray(a, if (item == .object) item.object.get("command") else null);
        if (argv.len == 0) continue;
        const label = json_util.getObjString(item, "label") orelse try std.mem.join(a, " ", argv);
        try out.append(a, .{ .kind = .command, .id = try std.fmt.allocPrint(a, "{d}", .{i}), .label = try a.dupe(u8, label), .argv = argv });
    }
    return out.items;
}

/// Builds the step list: what is already in place is marked done right away.
fn plan(a: Allocator, io: std.Io, cfg: config_mod.AppConfig, course_id: []const u8, course_dir: []const u8, env_dir: []const u8) !Plan {
    const cr = try service.courseRequirements(a, io, cfg, course_id);
    const installed = try runtime.loadInstalled(a, io);
    var steps: std.ArrayList(Step) = .empty;

    // OS components first: compiling may need them while the downloads run.
    for (cr.items) |r| if (r.tool) |t| for (t.os_components) |c| {
        if (hasStep(steps.items, .os_component, c)) continue;
        var s: Step = .{ .kind = .os_component, .id = c, .label = componentLabel(c), .optional = r.optional };
        if (osComponentPresent(a, io, c)) s.state = .done;
        try steps.append(a, s);
    };
    for (cr.items) |r| {
        const res = try service.checkRequirement(a, io, installed, r);
        const label = if (r.label.len > 0) r.label else r.id;
        if (r.isManual()) {
            var s: Step = .{ .kind = .manual, .id = r.id, .label = label, .optional = r.optional, .url = r.manual_url };
            s.state = if (res.status == .ready or res.status == .unknown) .done else .waiting;
            s.setMessage(if (s.state == .done) res.detail else "Install it from its download page, then check again");
            try steps.append(a, s);
            continue;
        }
        var s: Step = .{ .kind = .tool, .id = r.id, .label = label, .optional = r.optional, .tool = r.tool };
        if (r.tool) |t| if (t.file) |f| {
            s.total = f.size;
        };
        switch (res.status) {
            .ready => {
                s.state = .done;
                s.received = s.total;
                s.setMessage("Installed");
            },
            .missing => {},
            .too_old, .unavailable, .unknown => {
                s.state = .failed;
                s.setMessage(res.detail);
            },
        }
        try steps.append(a, s);
    }

    const manifest_path = try std.fs.path.join(a, &.{ course_dir, "course.json" });
    const raw = try std.Io.Dir.cwd().readFileAlloc(io, manifest_path, a, .limited(4 * 1024 * 1024));
    const root = try std.json.parseFromSliceLeaky(std.json.Value, a, raw, .{});
    // A command stays done while it and the tool versions are unchanged.
    var tools_sig: std.Io.Writer.Allocating = .init(a);
    for (steps.items) |st| if (st.tool) |t| try tools_sig.writer.print("{s}@{s} ", .{ t.id, t.version });
    const stamps = loadStamps(a, io, env_dir);
    for (try parseCommands(a, root)) |cmd| {
        var c = cmd;
        c.key = try std.fmt.allocPrint(a, "{s}\x1f{s}", .{ try std.mem.join(a, " ", c.argv), tools_sig.writer.buffered() });
        for (stamps) |k| if (std.mem.eql(u8, k, c.key)) {
            c.state = .done;
            c.setMessage("Done earlier");
        };
        try steps.append(a, c);
    }

    const runner = env_svc.runnerPluginIdAlloc(a, io, cfg, course_id) catch "";
    if (runner.len > 0) try steps.append(a, .{ .kind = .prepare, .id = runner, .label = try a.dupe(u8, "Get the course ready") });
    return .{ .steps = steps.items, .warnings = cr.warnings };
}

const Plan = struct { steps: []Step, warnings: []const spec.Warning };

// ---- jobs ----

/// Starts setting up a course and returns the job id; a course already being set up returns
/// its running job.
pub fn start(gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, course_id: []const u8) !u32 {
    if (!env_svc.isSafeId(course_id)) return error.InvalidId;
    if (runningFor(io, course_id)) |id| return id;

    // Plan outside the lock: it reads manifests and may ask the OS about its components.
    const job = try gpa.create(Job);
    errdefer gpa.destroy(job);
    job.* = .{ .id = 0, .gpa = gpa, .arena = .init(gpa), .course_id = undefined, .course_dir = undefined, .env_dir = undefined, .cfg = cfg, .steps = undefined };
    errdefer job.arena.deinit();
    const a = job.arena.allocator();
    job.course_id = try a.dupe(u8, course_id);
    job.course_dir = try std.fs.path.join(a, &.{ cfg.courses_dir, course_id });
    job.env_dir = try env_svc.getCourseEnvDir(a, cfg.data_dir, course_id);
    job.steps = (try plan(a, io, cfg, course_id, job.course_dir, job.env_dir)).steps;

    jobs_mutex.lockUncancelable(io);
    defer jobs_mutex.unlock(io);
    for (jobs) |jo| if (jo) |j| if (!j.finished.load(.acquire) and std.mem.eql(u8, j.course_id, course_id)) {
        // Started by another request meanwhile.
        job.arena.deinit();
        gpa.destroy(job);
        return j.id;
    };
    // A free slot, else the oldest job whose thread has ended (freed).
    var slot: ?usize = null;
    for (jobs, 0..) |jo, i| if (jo == null) {
        slot = i;
        break;
    };
    if (slot == null) {
        var oldest: u32 = std.math.maxInt(u32);
        for (jobs, 0..) |jo, i| if (jo) |j| if (j.finished.load(.acquire) and j.id < oldest) {
            oldest = j.id;
            slot = i;
        };
    }
    const index = slot orelse return error.TooManySetups;
    job.id = next_job_id;

    const t = try std.Thread.spawn(.{}, run, .{ job, io });
    t.detach();
    if (jobs[index]) |old| {
        old.arena.deinit();
        gpa.destroy(old);
    }
    jobs[index] = job;
    next_job_id += 1;
    return job.id;
}

fn runningFor(io: std.Io, course_id: []const u8) ?u32 {
    jobs_mutex.lockUncancelable(io);
    defer jobs_mutex.unlock(io);
    for (jobs) |jo| if (jo) |j| if (!j.finished.load(.acquire) and std.mem.eql(u8, j.course_id, course_id)) return j.id;
    return null;
}

fn find(id: u32) ?*Job {
    for (jobs) |jo| if (jo) |j| if (j.id == id) return j;
    return null;
}

/// Frees a finished job (the server keeps finished jobs until their slot is needed).
fn release(io: std.Io, id: u32) void {
    jobs_mutex.lockUncancelable(io);
    defer jobs_mutex.unlock(io);
    for (&jobs) |*slot| if (slot.*) |j| if (j.id == id and j.finished.load(.acquire)) {
        slot.* = null;
        const gpa = j.gpa;
        j.arena.deinit();
        gpa.destroy(j);
    };
}

pub const Outcome = struct { state: JobState, steps: []Step };

/// Sets up a course and waits for it (command line). `report` is called once for each step when it
/// settles (done, failed, skipped or waiting), including steps that were already done.
/// The returned steps are copies in `a`.
pub fn runAndWait(a: Allocator, gpa: Allocator, io: std.Io, cfg: config_mod.AppConfig, course_id: []const u8, ctx: anytype, comptime report: fn (@TypeOf(ctx), *const Step) void) !Outcome {
    const id = try start(gpa, io, cfg, course_id);
    var seen: []StepState = &.{};
    while (true) {
        const done = blk: {
            jobs_mutex.lockUncancelable(io);
            defer jobs_mutex.unlock(io);
            const job = find(id) orelse return error.SetupJobLost;
            job.lock(io);
            defer job.unlock(io);
            if (seen.len != job.steps.len) {
                seen = try a.alloc(StepState, job.steps.len);
                @memset(seen, .pending);
            }
            for (job.steps, seen) |*s, *last| {
                if (s.state == last.*) continue;
                last.* = s.state;
                switch (s.state) {
                    .done, .failed, .skipped, .waiting => report(ctx, s),
                    .pending, .running => {},
                }
            }
            if (!job.finished.load(.acquire)) break :blk null;
            const steps = try a.dupe(Step, job.steps);
            for (steps) |*s| {
                s.id = try a.dupe(u8, s.id);
                s.label = try a.dupe(u8, s.label);
                s.url = try a.dupe(u8, s.url);
                s.key = try a.dupe(u8, s.key);
                s.tool = null;
                s.argv = &.{};
            }
            break :blk Outcome{ .state = job.state, .steps = steps };
        };
        if (done) |o| {
            release(io, id);
            return o;
        }
        sleepMs(io, 500);
    }
}

fn run(job: *Job, io: std.Io) void {
    var arena = std.heap.ArenaAllocator.init(job.gpa);
    defer arena.deinit();
    const a = arena.allocator();

    runOsComponents(a, io, job);
    runTools(io, job);
    const tools_ok = !anyFailed(io, job, &.{ .os_component, .tool });
    runCommands(a, io, job, tools_ok);
    runPrepare(a, io, job, tools_ok and !anyFailed(io, job, &.{.command}));

    {
        job.lock(io);
        defer job.unlock(io);
        var failed = false;
        for (job.steps) |s| if (s.state == .failed and !s.optional) {
            failed = true;
        };
        job.state = if (failed) .failed else .done;
    }
    job.finished.store(true, .release);
}

fn anyFailed(io: std.Io, job: *Job, kinds: []const Kind) bool {
    job.lock(io);
    defer job.unlock(io);
    for (job.steps) |s| {
        if (s.optional or (s.state != .failed and s.state != .skipped)) continue;
        for (kinds) |k| if (s.kind == k) return true;
    }
    return false;
}

fn setState(io: std.Io, job: *Job, i: usize, state: StepState, msg: ?[]const u8) void {
    job.lock(io);
    defer job.unlock(io);
    job.steps[i].state = state;
    if (msg) |m| job.steps[i].setMessage(m);
}

fn sleepMs(io: std.Io, ms: i64) void {
    io.sleep(std.Io.Duration.fromMilliseconds(ms), .awake) catch {};
}

// ---- 1. OS components ----

fn osComponentPresent(a: Allocator, io: std.Io, name: []const u8) bool {
    if (std.mem.eql(u8, name, "command-line-tools")) {
        var r = process_runner.runCapture(a, io, &.{ "xcode-select", "-p" }, null, 15_000, 64 * 1024) catch return false;
        defer r.deinit(a);
        return !r.timed_out and r.exit_code == 0;
    }
    return false;
}

fn runOsComponents(a: Allocator, io: std.Io, job: *Job) void {
    for (job.steps, 0..) |s, i| {
        if (s.kind != .os_component or s.state != .pending) continue;
        if (!std.mem.eql(u8, s.id, "command-line-tools")) {
            setState(io, job, i, .failed, "B2Course can't install this one. Install it yourself, then check again");
            continue;
        }
        // Apple's own installer: opens a dialog the learner confirms. Then wait for it.
        var r = process_runner.runCapture(a, io, &.{ "xcode-select", "--install" }, null, 60_000, 64 * 1024) catch null;
        if (r) |*x| x.deinit(a);
        setState(io, job, i, .waiting, "Click Install in the macOS dialog; setup continues when it finishes");
        var waited: i64 = 0;
        while (waited < os_component_wait_ms and !osComponentPresent(a, io, s.id)) : (waited += 5000) sleepMs(io, 5000);
        if (osComponentPresent(a, io, s.id))
            setState(io, job, i, .done, "Installed")
        else
            setState(io, job, i, .failed, "The Command Line Tools were not installed");
    }
}

// ---- 2. tools ----

fn runTools(io: std.Io, job: *Job) void {
    const Running = struct { step: usize, install_id: u32 };
    var running: [parallel]?Running = @splat(null);
    var next: usize = 0;
    while (true) {
        // Fill free slots.
        for (&running) |*slot| {
            if (slot.* != null) continue;
            while (next < job.steps.len) : (next += 1) {
                const s = &job.steps[next];
                if (s.kind != .tool or s.state != .pending) continue;
                const t = s.tool.?;
                const id = install.start(job.gpa, io, t.id, t.version, t.file.?, t.env) catch |err| {
                    setState(io, job, next, .failed, @errorName(err));
                    continue;
                };
                setState(io, job, next, .running, "");
                slot.* = .{ .step = next, .install_id = id };
                next += 1;
                break;
            }
        }
        var busy = false;
        for (&running) |*slot| {
            const r = slot.* orelse continue;
            const snap = install.getJob(io, r.install_id) orelse {
                setState(io, job, r.step, .failed, "The download stopped. Try again");
                slot.* = null;
                continue;
            };
            job.lock(io);
            const s = &job.steps[r.step];
            s.phase = @tagName(snap.phase);
            s.received = snap.received;
            if (snap.total > 0) s.total = snap.total;
            switch (snap.state) {
                .running => busy = true,
                .done => {
                    s.state = .done;
                    s.received = s.total;
                    s.setMessage(snap.message());
                    slot.* = null;
                },
                .failed => {
                    s.state = .failed;
                    s.setMessage(snap.message());
                    slot.* = null;
                },
            }
            job.unlock(io);
        }
        if (!busy and next >= job.steps.len) {
            var idle = true;
            for (running) |slot| if (slot != null) {
                idle = false;
            };
            if (idle) return;
        }
        sleepMs(io, 250);
    }
}

// ---- 3. course commands ----

/// Bin folders and environment of the course's installed tools.
const ToolEnv = struct { bins: []const []const u8, vars: []const runtime.EnvVar };

fn courseToolEnv(a: Allocator, io: std.Io, job: *Job) !ToolEnv {
    const installed = try runtime.loadInstalled(a, io);
    var mine: std.ArrayList(runtime.Installed) = .empty;
    var bins: std.ArrayList([]const u8) = .empty;
    for (job.steps) |s| {
        if (s.kind != .tool) continue;
        const d = runtime.findInstalled(installed, s.id) orelse continue;
        try mine.append(a, d);
        try bins.appendSlice(a, try runtime.binDirsOf(a, d));
    }
    return .{ .bins = bins.items, .vars = try runtime.courseEnvVars(a, mine.items, job.env_dir) };
}

fn tail(text: []const u8, max: usize) []const u8 {
    const t = std.mem.trim(u8, text, " \r\n\t");
    return if (t.len > max) t[t.len - max ..] else t;
}

fn runCommands(a: Allocator, io: std.Io, job: *Job, tools_ok: bool) void {
    var env: ?ToolEnv = null;
    for (job.steps, 0..) |s, i| {
        if (s.kind != .command or s.state == .done) continue;
        if (!tools_ok) {
            setState(io, job, i, .skipped, "Waits for the tools above");
            continue;
        }
        if (env == null) env = courseToolEnv(a, io, job) catch {
            setState(io, job, i, .failed, "Setup couldn't finish. Try again");
            continue;
        };
        const te = env.?;
        const program = (runtime.findExecutable(a, io, te.bins, s.argv[0]) catch null) orelse {
            const msg = std.fmt.allocPrint(a, "This course's setup has a mistake (it uses \"{s}\" without listing it). Let the course author know", .{s.argv[0]}) catch "Unknown program";
            setState(io, job, i, .failed, msg);
            continue;
        };
        var argv: std.ArrayList([]const u8) = .empty;
        argv.append(a, program) catch return;
        for (s.argv[1..]) |arg| {
            const e = std.mem.replaceOwned(u8, a, arg, "${env}", job.env_dir) catch return;
            argv.append(a, std.mem.replaceOwned(u8, a, e, "${course}", job.course_dir) catch return) catch return;
        }
        std.Io.Dir.cwd().createDirPath(io, job.env_dir) catch {};
        setState(io, job, i, .running, "");
        const map = runtime.envFor(a, te.bins, te.vars) catch {
            setState(io, job, i, .failed, "Setup couldn't finish. Try again");
            continue;
        };
        const out = process_runner.runCaptureEnv(a, io, argv.items, job.course_dir, map, command_timeout_ms, 1024 * 1024) catch |err| {
            setState(io, job, i, .failed, @errorName(err));
            continue;
        };
        if (out.timed_out) {
            setState(io, job, i, .failed, "This step took too long and was stopped. Try again");
        } else if (out.exit_code != 0) {
            const why = tail(if (out.stderr.len > 0) out.stderr else out.stdout, 360);
            setState(io, job, i, .failed, std.fmt.allocPrint(a, "This step failed: {s}", .{why}) catch "Failed");
        } else {
            saveStamp(a, io, job.env_dir, s.key);
            setState(io, job, i, .done, tail(out.stdout, 200));
        }
    }
}

// ---- 4. runner preparation ----

fn runPrepare(a: Allocator, io: std.Io, job: *Job, ok: bool) void {
    for (job.steps, 0..) |s, i| {
        if (s.kind != .prepare) continue;
        if (!ok) {
            setState(io, job, i, .skipped, "Waits for the steps above");
            continue;
        }
        setState(io, job, i, .running, "");
        const raw = env_svc.setupCourseEnvironmentJsonAlloc(a, io, job.cfg, job.course_id) catch |err| {
            setState(io, job, i, .failed, @errorName(err));
            continue;
        };
        const v = std.json.parseFromSliceLeaky(std.json.Value, a, raw, .{}) catch .null;
        if (json_util.getObjBool(v, "ready") orelse false) {
            setState(io, job, i, .done, "Ready");
            continue;
        }
        // The plugin says what is still needed.
        var msg: std.Io.Writer.Allocating = .init(a);
        if (json_util.getObjArray(v, "actions_needed")) |acts| for (acts) |act| {
            const text = if (act == .string) act.string else json_util.getObjString(act, "message") orelse json_util.getObjString(act, "label") orelse continue;
            if (msg.writer.buffered().len > 0) msg.writer.writeAll("; ") catch {};
            msg.writer.writeAll(text) catch {};
        };
        setState(io, job, i, .failed, if (msg.writer.buffered().len > 0) msg.writer.buffered() else "The course isn't ready to run labs yet. Try again");
    }
}

// ---- JSON ----

const Totals = struct { received: u64 = 0, total: u64 = 0, ready: bool = true };

/// Bytes still to download (tools installed before the job count neither way) and whether every
/// required step is done.
fn totals(steps: []const Step) Totals {
    var t: Totals = .{};
    for (steps) |s| {
        if (s.kind == .tool and s.total > 0 and s.state != .failed and !(s.state == .done and s.phase.len == 0)) {
            t.total += s.total;
            t.received += @min(s.received, s.total);
        }
        if (!s.optional and s.state != .done) t.ready = false;
    }
    return t;
}

fn writeSteps(w: *std.Io.Writer, steps: []const Step) !void {
    try w.writeAll("\"steps\":[");
    for (steps, 0..) |s, i| {
        if (i > 0) try w.writeByte(',');
        try w.print("{{\"kind\":\"{s}\",\"id\":", .{@tagName(s.kind)});
        try json_util.writeJsonString(w, s.id);
        try w.writeAll(",\"label\":");
        try json_util.writeJsonString(w, s.label);
        try w.print(",\"optional\":{},\"state\":\"{s}\",\"phase\":\"{s}\",\"received\":{d},\"total\":{d},\"url\":", .{ s.optional, @tagName(s.state), s.phase, s.received, s.total });
        try json_util.writeJsonString(w, s.url);
        try w.writeAll(",\"command\":");
        try json_util.writeJsonString(w, if (s.kind == .command) s.key[0 .. std.mem.indexOfScalar(u8, s.key, 0x1f) orelse s.key.len] else "");
        try w.writeAll(",\"message\":");
        try json_util.writeJsonString(w, s.message());
        try w.writeByte('}');
    }
    try w.writeByte(']');
}

/// `{job_id, course_id, state, ready, received, total, steps:[…]}`; null when unknown.
pub fn jobJson(a: Allocator, io: std.Io, id: u32) !?[]u8 {
    jobs_mutex.lockUncancelable(io);
    defer jobs_mutex.unlock(io);
    const job = find(id) orelse return null;
    job.lock(io);
    defer job.unlock(io);

    const t = totals(job.steps);
    var aw: std.Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.print("{{\"job_id\":{d},\"course_id\":", .{job.id});
    try json_util.writeJsonString(w, job.course_id);
    try w.print(",\"state\":\"{s}\",\"ready\":{},\"received\":{d},\"total\":{d},", .{ @tagName(job.state), job.state == .done and t.ready, t.received, t.total });
    try writeSteps(w, job.steps);
    try w.writeByte('}');
    return try aw.toOwnedSlice();
}

/// What setting up the course would do, without doing it:
/// `{course_id, job_id (running job or null), ready, total, steps:[…], warnings:[…]}`.
pub fn planJson(a: Allocator, io: std.Io, cfg: config_mod.AppConfig, course_id: []const u8) ![]u8 {
    if (!env_svc.isSafeId(course_id)) return error.InvalidId;
    const course_dir = try std.fs.path.join(a, &.{ cfg.courses_dir, course_id });
    const env_dir = try env_svc.getCourseEnvDir(a, cfg.data_dir, course_id);
    const p = plan(a, io, cfg, course_id, course_dir, env_dir) catch |err| switch (err) {
        error.FileNotFound => return error.CourseNotFound,
        else => return err,
    };
    // The runner's preparation is done when its own check says so.
    for (p.steps) |*s| if (s.kind == .prepare) {
        const raw = env_svc.checkCourseEnvironmentJsonAlloc(a, io, cfg, course_id) catch continue;
        const v = std.json.parseFromSliceLeaky(std.json.Value, a, raw, .{}) catch continue;
        if (json_util.getObjBool(v, "ready") orelse false) {
            s.state = .done;
            s.setMessage("Ready");
        }
    };
    const t = totals(p.steps);
    var aw: std.Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.writeAll("{\"course_id\":");
    try json_util.writeJsonString(w, course_id);
    try w.writeAll(",\"job_id\":");
    if (runningFor(io, course_id)) |id| try w.print("{d}", .{id}) else try w.writeAll("null");
    try w.print(",\"ready\":{},\"total\":{d},", .{ t.ready, t.total });
    try writeSteps(w, p.steps);
    try w.writeAll(",\"warnings\":[");
    for (p.warnings, 0..) |wa, i| {
        if (i > 0) try w.writeByte(',');
        try json_util.writeJsonString(w, if (wa.dep_id.len > 0) try std.fmt.allocPrint(a, "{s}: {s}", .{ wa.dep_id, wa.text }) else wa.text);
    }
    try w.writeAll("]}");
    return try aw.toOwnedSlice();
}

test "setup commands come from course.json" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a,
        \\{"setup":[{"label":"Python packages","command":["uv","sync","--frozen"]},{"command":"npm"},{"label":"empty"}]}
    , .{});
    const steps = try parseCommands(a, v);
    try std.testing.expectEqual(@as(usize, 2), steps.len);
    try std.testing.expectEqualStrings("Python packages", steps[0].label);
    try std.testing.expectEqualStrings("uv", steps[0].argv[0]);
    try std.testing.expectEqualStrings("npm", steps[1].label);
    try std.testing.expectEqualStrings("1", steps[1].id);
}

test "step messages are clipped" {
    var s: Step = .{ .kind = .tool, .id = "x", .label = "x" };
    const long: [500]u8 = @splat('a');
    s.setMessage(&long);
    try std.testing.expectEqual(@as(usize, 400), s.message().len);
    try std.testing.expectEqualStrings("b", tail("  a\nb  \n", 1));
}
