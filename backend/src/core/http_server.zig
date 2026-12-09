const std = @import("std");
const Allocator = std.mem.Allocator;
const json_util = @import("json_util.zig");

pub const CorsHeaders = [_]std.http.Header{
    .{ .name = "access-control-allow-origin", .value = "*" },
    .{ .name = "access-control-allow-methods", .value = "GET, POST, PUT, DELETE, OPTIONS" },
    .{ .name = "access-control-allow-headers", .value = "Content-Type, Authorization" },
};

/// Sends everything written to a streaming response so far. `BodyWriter.flush` alone only
/// flushes the connection, leaving whatever sits in the body writer's own buffer (such as the
/// server-sent event just written) behind until that buffer fills or the response ends.
pub fn flushStream(bw: *std.http.BodyWriter) std.http.BodyWriter.Error!void {
    try bw.writer.flush();
    try bw.flush();
}

pub fn sendJson(
    req: *std.http.Server.Request,
    status: std.http.Status,
    body: []const u8,
) !void {
    const headers = [_]std.http.Header{
        .{ .name = "content-type", .value = "application/json; charset=utf-8" },
        .{ .name = "cache-control", .value = "no-store" },
        .{ .name = "access-control-allow-origin", .value = "*" },
        .{ .name = "access-control-allow-methods", .value = "GET, POST, PUT, DELETE, OPTIONS" },
        .{ .name = "access-control-allow-headers", .value = "Content-Type, Authorization" },
    };
    try req.respond(body, .{
        .status = status,
        .extra_headers = &headers,
    });
}

pub fn sendError(
    gpa: Allocator,
    req: *std.http.Server.Request,
    status: std.http.Status,
    code: []const u8,
    message: []const u8,
    details: ?[]const u8,
) !void {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"error\":{\"code\":");
    try json_util.writeJsonString(w, code);
    try w.writeAll(",\"message\":");
    // Handlers sometimes pass a Zig error name ("AccessDenied"); people see a sentence instead and
    // the name goes into details.
    const raw_name = isErrorName(message);
    try json_util.writeJsonString(w, if (raw_name) friendlyError(message) else message);
    if (raw_name and details == null) {
        try w.writeAll(",\"details\":");
        try json_util.writeJsonString(w, message);
    } else if (details) |d| {
        try w.writeAll(",\"details\":");
        try json_util.writeJsonString(w, d);
    }
    try w.writeAll("}}");
    try sendJson(req, status, aw.writer.buffered());
}

/// "AccessDenied", "FileNotFound": one CamelCase word, as `@errorName` gives.
fn isErrorName(text: []const u8) bool {
    if (text.len < 3 or !std.ascii.isUpper(text[0])) return false;
    for (text) |c| if (!std.ascii.isAlphanumeric(c)) return false;
    for (text[1..]) |c| if (std.ascii.isLower(c)) return true;
    return false;
}

fn friendlyError(name: []const u8) []const u8 {
    const eql = std.mem.eql;
    if (eql(u8, name, "AccessDenied") or eql(u8, name, "PermissionDenied") or eql(u8, name, "ReadOnlyFileSystem"))
        return "B2Course isn't allowed to change these files.";
    if (eql(u8, name, "NoSpaceLeft") or eql(u8, name, "DiskQuota")) return "Your disk is full. Free some space and try again.";
    if (eql(u8, name, "FileNotFound") or eql(u8, name, "NotDir")) return "Something B2Course needs is missing. Try again.";
    if (eql(u8, name, "OutOfMemory")) return "Your computer ran out of memory. Close some programs and try again.";
    if (eql(u8, name, "UnknownHostName") or eql(u8, name, "ConnectionRefused") or eql(u8, name, "NetworkUnreachable") or eql(u8, name, "ConnectionTimedOut"))
        return "Couldn't connect. Check your internet connection.";
    if (eql(u8, name, "FileTooBig") or eql(u8, name, "StreamTooLong")) return "That file is too large.";
    if (eql(u8, name, "InvalidZip") or eql(u8, name, "InvalidBundle") or eql(u8, name, "MissingCourseJson") or eql(u8, name, "InvalidCourseManifest") or eql(u8, name, "SyntaxError"))
        return "This file isn't a B2Course course.";
    return "Something went wrong. Try again.";
}

test "error names become sentences" {
    try std.testing.expect(isErrorName("AccessDenied"));
    try std.testing.expect(!isErrorName("Course not found"));
    try std.testing.expect(!isErrorName("OK"));
    try std.testing.expectEqualStrings("Something went wrong. Try again.", friendlyError("Unexpected"));
}

pub fn staticCacheControl(rel_path: []const u8) []const u8 {
    if (std.mem.startsWith(u8, rel_path, "assets/")) return "public, max-age=31536000, immutable";
    if (std.mem.eql(u8, rel_path, "index.html")) return "no-cache";
    return "public, max-age=3600";
}

pub fn sendBytesCached(
    req: *std.http.Server.Request,
    status: std.http.Status,
    content_type: []const u8,
    bytes: []const u8,
    cache_control: []const u8,
) !void {
    const headers = [_]std.http.Header{
        .{ .name = "content-type", .value = content_type },
        .{ .name = "cache-control", .value = cache_control },
        .{ .name = "access-control-allow-origin", .value = "*" },
    };
    try req.respond(bytes, .{ .status = status, .extra_headers = &headers });
}

pub fn sendBytes(
    req: *std.http.Server.Request,
    status: std.http.Status,
    content_type: []const u8,
    bytes: []const u8,
    extra_disposition: ?[]const u8,
) !void {
    if (extra_disposition) |disp| {
        const headers = [_]std.http.Header{
            .{ .name = "content-type", .value = content_type },
            .{ .name = "content-disposition", .value = disp },
            .{ .name = "access-control-allow-origin", .value = "*" },
        };
        try req.respond(bytes, .{ .status = status, .extra_headers = &headers });
    } else {
        const headers = [_]std.http.Header{
            .{ .name = "content-type", .value = content_type },
            .{ .name = "access-control-allow-origin", .value = "*" },
        };
        try req.respond(bytes, .{ .status = status, .extra_headers = &headers });
    }
}

pub fn readRequestBody(gpa: Allocator, req: *std.http.Server.Request, max_bytes: usize) ![]u8 {
    if (req.head.transfer_encoding == .none) {
        const cl = req.head.content_length orelse return gpa.dupe(u8, "");
        if (cl == 0) return gpa.dupe(u8, "");
        if (cl > max_bytes) return error.BodyTooLarge;
    }

    var buf: [4096]u8 = undefined;
    const reader = try req.readerExpectContinue(&buf);
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();

    var chunk: [4096]u8 = undefined;
    var total: usize = 0;
    while (true) {
        if (req.head.content_length) |cl| {
            if (total >= cl) break;
        }
        const to_read = if (req.head.content_length) |cl|
            @min(chunk.len, cl - total)
        else
            chunk.len;
        const n = reader.readSliceShort(chunk[0..to_read]) catch |err| switch (err) {
            else => return err,
        };
        if (n == 0) break;
        total += n;
        if (total > max_bytes) return error.BodyTooLarge;
        try aw.writer.writeAll(chunk[0..n]);
    }
    return aw.toOwnedSlice();
}

pub fn splitTarget(target: []const u8) struct { path: []const u8, query: []const u8 } {
    if (std.mem.indexOfScalar(u8, target, '?')) |idx| {
        return .{ .path = target[0..idx], .query = target[idx + 1 ..] };
    }
    return .{ .path = target, .query = "" };
}

pub fn getQueryParam(gpa: Allocator, query: []const u8, key: []const u8) !?[]u8 {
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |pair| {
        if (pair.len == 0) continue;
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        if (std.mem.eql(u8, pair[0..eq], key)) {
            return try urlDecodeAlloc(gpa, pair[eq + 1 ..]);
        }
    }
    return null;
}

pub fn urlDecodeAlloc(gpa: Allocator, raw: []const u8) ![]u8 {
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(gpa);
    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] == '+') {
            try list.append(gpa, ' ');
            i += 1;
        } else if (raw[i] == '%' and i + 2 < raw.len) {
            const val = std.fmt.parseInt(u8, raw[i + 1 .. i + 3], 16) catch {
                try list.append(gpa, raw[i]);
                i += 1;
                continue;
            };
            try list.append(gpa, val);
            i += 3;
        } else {
            try list.append(gpa, raw[i]);
            i += 1;
        }
    }
    return list.toOwnedSlice(gpa);
}

pub fn guessContentType(path: []const u8) []const u8 {
    if (std.mem.endsWith(u8, path, ".js") or std.mem.endsWith(u8, path, ".mjs")) return "application/javascript; charset=utf-8";
    if (std.mem.endsWith(u8, path, ".css")) return "text/css; charset=utf-8";
    if (std.mem.endsWith(u8, path, ".html")) return "text/html; charset=utf-8";
    if (std.mem.endsWith(u8, path, ".json") or std.mem.endsWith(u8, path, ".map")) return "application/json; charset=utf-8";
    if (std.mem.endsWith(u8, path, ".svg")) return "image/svg+xml";
    if (std.mem.endsWith(u8, path, ".png")) return "image/png";
    if (std.mem.endsWith(u8, path, ".webp")) return "image/webp";
    if (std.mem.endsWith(u8, path, ".ico")) return "image/x-icon";
    if (std.mem.endsWith(u8, path, ".woff2")) return "font/woff2";
    if (std.mem.endsWith(u8, path, ".woff")) return "font/woff";
    if (std.mem.endsWith(u8, path, ".wasm")) return "application/wasm";
    if (std.mem.endsWith(u8, path, ".txt")) return "text/plain; charset=utf-8";
    return "application/octet-stream";
}
