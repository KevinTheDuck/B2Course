const std = @import("std");
const Allocator = std.mem.Allocator;
const core_environ = @import("environ.zig");

pub const CommandOutput = struct {
    exit_code: i32,
    timed_out: bool,
    stdout: []u8,
    stderr: []u8,

    pub fn deinit(self: *CommandOutput, gpa: Allocator) void {
        gpa.free(self.stdout);
        gpa.free(self.stderr);
    }
};

pub fn runCapture(
    gpa: Allocator,
    io: std.Io,
    argv: []const []const u8,
    cwd_path: ?[]const u8,
    timeout_ms: u64,
    max_output_bytes: usize,
) !CommandOutput {
    return runCaptureEnv(gpa, io, argv, cwd_path, null, timeout_ms, max_output_bytes);
}

/// `runCapture` with a replacement environment (null inherits the parent's).
pub fn runCaptureEnv(
    gpa: Allocator,
    io: std.Io,
    argv: []const []const u8,
    cwd_path: ?[]const u8,
    environ_map: ?*const std.process.Environ.Map,
    timeout_ms: u64,
    max_output_bytes: usize,
) !CommandOutput {
    const cwd: std.process.Child.Cwd = if (cwd_path) |p| .{ .path = p } else .inherit;
    const timeout: std.Io.Timeout = if (timeout_ms > 0)
        .{ .duration = .{ .raw = std.Io.Duration.fromMilliseconds(@intCast(timeout_ms)), .clock = .awake } }
    else
        .none;

    const res = std.process.run(gpa, io, .{
        .argv = argv,
        .cwd = cwd,
        .environ_map = environ_map orelse core_environ.get(),
        .create_no_window = true,
        .stdout_limit = .limited(max_output_bytes),
        .stderr_limit = .limited(max_output_bytes),
        .timeout = timeout,
    }) catch |err| switch (err) {
        error.Timeout => {
            return .{
                .exit_code = -1,
                .timed_out = true,
                .stdout = try gpa.dupe(u8, ""),
                .stderr = try gpa.dupe(u8, "Process timed out"),
            };
        },
        else => return err,
    };

    const code: i32 = switch (res.term) {
        .exited => |c| @intCast(c),
        .signal => |s| -@as(i32, @intCast(@intFromEnum(s))),
        else => -1,
    };

    return .{
        .exit_code = code,
        .timed_out = false,
        .stdout = res.stdout,
        .stderr = res.stderr,
    };
}

pub fn runWithStdin(
    gpa: Allocator,
    io: std.Io,
    argv: []const []const u8,
    cwd_path: ?[]const u8,
    stdin_payload: []const u8,
    timeout_ms: u64,
    max_output_bytes: usize,
) !CommandOutput {
    return runWithStdinEnv(gpa, io, argv, cwd_path, null, stdin_payload, timeout_ms, max_output_bytes);
}

/// `runWithStdin` with a replacement environment (null inherits the parent's).
pub fn runWithStdinEnv(
    gpa: Allocator,
    io: std.Io,
    argv: []const []const u8,
    cwd_path: ?[]const u8,
    environ_map: ?*const std.process.Environ.Map,
    stdin_payload: []const u8,
    timeout_ms: u64,
    max_output_bytes: usize,
) !CommandOutput {
    const cwd: std.process.Child.Cwd = if (cwd_path) |p| .{ .path = p } else .inherit;
    var child = try std.process.spawn(io, .{
        .argv = argv,
        .cwd = cwd,
        .environ_map = environ_map orelse core_environ.get(),
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
        .create_no_window = true,
    });
    defer child.kill(io);

    if (child.stdin) |*stdin_file| {
        if (stdin_payload.len > 0) {
            try stdin_file.writeStreamingAll(io, stdin_payload);
        }
        stdin_file.close(io);
        child.stdin = null;
    }

    var multi_reader_buffer: std.Io.File.MultiReader.Buffer(2) = undefined;
    var multi_reader: std.Io.File.MultiReader = undefined;
    multi_reader.init(gpa, io, multi_reader_buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer multi_reader.deinit();

    const stdout_reader = multi_reader.reader(0);
    const stderr_reader = multi_reader.reader(1);

    const timeout: std.Io.Timeout = if (timeout_ms > 0)
        .{ .duration = .{ .raw = std.Io.Duration.fromMilliseconds(@intCast(timeout_ms)), .clock = .awake } }
    else
        .none;

    var timed_out = false;
    while (multi_reader.fill(64, timeout)) |_| {
        if (stdout_reader.buffered().len > max_output_bytes or stderr_reader.buffered().len > max_output_bytes) {
            return error.StreamTooLong;
        }
    } else |err| switch (err) {
        error.EndOfStream => {},
        error.Timeout => {
            timed_out = true;
        },
        else => return err,
    }

    if (timed_out) {
        return .{
            .exit_code = -1,
            .timed_out = true,
            .stdout = try multi_reader.toOwnedSlice(0),
            .stderr = try multi_reader.toOwnedSlice(1),
        };
    }

    try multi_reader.checkAnyError();
    const term = try child.wait(io);
    const code: i32 = switch (term) {
        .exited => |c| @intCast(c),
        .signal => |s| -@as(i32, @intCast(@intFromEnum(s))),
        else => -1,
    };

    const stdout_slice = try multi_reader.toOwnedSlice(0);
    errdefer gpa.free(stdout_slice);
    const stderr_slice = try multi_reader.toOwnedSlice(1);

    return .{
        .exit_code = code,
        .timed_out = false,
        .stdout = stdout_slice,
        .stderr = stderr_slice,
    };
}
