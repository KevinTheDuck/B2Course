const std = @import("std");
const Allocator = std.mem.Allocator;
const process_runner = @import("../../core/process_runner.zig");
const json_util = @import("../../core/json_util.zig");
const manifest = @import("manifest.zig");
const deps_runtime = @import("../deps/runtime.zig");

/// Calls a backend plugin via newline-delimited JSON-RPC 2.0 over stdio.
/// Ensures `params_json` is serialized as a single-line minified JSON frame.
pub fn callRaw(
    gpa: Allocator,
    io: std.Io,
    plugin: manifest.PluginManifest,
    method: []const u8,
    params_json: []const u8,
) ![]u8 {
    const backend = plugin.backend orelse return error.PluginHasNoBackend;

    var req_buf: std.Io.Writer.Allocating = .init(gpa);
    defer req_buf.deinit();
    const w = &req_buf.writer;
    try w.writeAll("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":");
    try json_util.writeJsonString(w, method);
    try w.writeAll(",\"params\":");

    if (params_json.len > 0) {
        var parsed_params = std.json.parseFromSlice(std.json.Value, gpa, params_json, .{}) catch return error.InvalidParamsJson;
        defer parsed_params.deinit();
        var jw: std.json.Stringify = .{ .writer = w, .options = .{} };
        try jw.write(parsed_params.value);
    } else {
        try w.writeAll("{}");
    }
    try w.writeAll("}\n");

    // Managed tools on PATH, `python3` mapped to the resolved interpreter.
    var prep = try deps_runtime.prepare(gpa, io, backend.command);
    defer prep.deinit(gpa);
    var out = try process_runner.runWithStdinEnv(
        gpa,
        io,
        prep.argv,
        plugin.dir_path,
        prep.env,
        req_buf.writer.buffered(),
        backend.timeout_ms,
        4 * 1024 * 1024,
    );
    defer out.deinit(gpa);

    if (out.timed_out) {
        const tail = std.mem.trim(u8, out.stderr[out.stderr.len -| 500..], " \r\n\t");
        std.log.warn("plugin rpc {s}::{s} timed out: {s}", .{ plugin.id, method, tail });
        return error.PluginRpcTimeout;
    }

    // Find the first non-empty JSON line in stdout
    var lines = std.mem.splitScalar(u8, out.stdout, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \r\t");
        if (trimmed.len > 0 and trimmed[0] == '{') {
            return gpa.dupe(u8, trimmed);
        }
    }
    const tail = std.mem.trim(u8, out.stderr[out.stderr.len -| 500..], " \r\n\t");
    std.log.warn("plugin rpc {s}::{s} failed (exit={d}): {s}", .{ plugin.id, method, out.exit_code, tail });
    return error.PluginRpcInvalidResponse;
}
