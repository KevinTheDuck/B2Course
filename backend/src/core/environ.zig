//! Process environment captured once at startup, for building child-process environments.
//! On Windows `refreshPath` adds PATH folders saved since then, so a tool installed while the
//! app runs (winget, an installer) is found without a restart.
const std = @import("std");
const builtin = @import("builtin");

var parent: ?*const std.process.Environ.Map = null;
var refresh_mutex: std.Io.Mutex = .init;

pub fn set(env: *const std.process.Environ.Map) void {
    @atomicStore(?*const std.process.Environ.Map, &parent, env, .release);
}

pub fn get() ?*const std.process.Environ.Map {
    return @atomicLoad(?*const std.process.Environ.Map, &parent, .acquire);
}

/// Copy of the parent environment (empty map if unknown). Caller owns it (`deinit`).
pub fn cloneAlloc(gpa: std.mem.Allocator) !std.process.Environ.Map {
    var m = std.process.Environ.Map.init(gpa);
    errdefer m.deinit();
    if (get()) |p| for (p.keys(), p.values()) |k, v| try m.put(k, v);
    return m;
}

/// Windows only: appends the folders of the saved user and system PATH that this process does not
/// have yet, to both the captured map and the live process environment (which Windows searches
/// for programs and children inherit). Existing entries keep their order. Best effort.
pub fn refreshPath(io: std.Io) void {
    if (builtin.os.tag != .windows) return;
    refresh_mutex.lockUncancelable(io);
    defer refresh_mutex.unlock(io);
    // Each refresh that changes PATH makes a new map, and readers may still hold the old one, so
    // neither is freed. That happens once per install, not per call.
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    const changed = refreshLocked(arena.allocator()) catch false;
    if (!changed) arena.deinit();
}

/// Whether PATH changed (and a new map was set).
fn refreshLocked(a: std.mem.Allocator) !bool {
    const old = get() orelse return false;
    const current = old.get("PATH") orelse "";
    const merged = try withSavedPath(a, current, &.{
        try win.readPath(a, win.HKEY_LOCAL_MACHINE, "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"),
        try win.readPath(a, win.HKEY_CURRENT_USER, "Environment"),
    }) orelse return false;

    if (!win.setProcessPath(a, merged)) return false;
    const m = try a.create(std.process.Environ.Map);
    m.* = .init(a);
    for (old.keys(), old.values()) |k, v| try m.put(k, v);
    try m.put("PATH", merged);
    set(m);
    return true;
}

/// `current` with every folder from `saved` that it lacks appended (case and a trailing slash
/// ignored), or null when it lacks none.
fn withSavedPath(a: std.mem.Allocator, current: []const u8, saved: []const []const u8) !?[]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    try out.writer.writeAll(current);
    var added = false;
    for (saved) |list| {
        var it = std.mem.tokenizeScalar(u8, list, ';');
        while (it.next()) |dir| {
            if (std.mem.trim(u8, dir, " ").len == 0 or hasDir(out.writer.buffered(), dir)) continue;
            if (out.writer.buffered().len > 0) try out.writer.writeByte(';');
            try out.writer.writeAll(dir);
            added = true;
        }
    }
    return if (added) out.writer.buffered() else null;
}

fn hasDir(list: []const u8, dir: []const u8) bool {
    const want = std.mem.trimEnd(u8, dir, "\\/");
    var it = std.mem.tokenizeScalar(u8, list, ';');
    while (it.next()) |d| if (std.ascii.eqlIgnoreCase(std.mem.trimEnd(u8, d, "\\/"), want)) return true;
    return false;
}

const win = struct {
    const w = std.os.windows;
    const HKEY_LOCAL_MACHINE = w.HKEY_LOCAL_MACHINE;
    const HKEY_CURRENT_USER = w.HKEY_CURRENT_USER;
    /// Accept REG_SZ, and REG_EXPAND_SZ expanded to REG_SZ.
    const RRF_RT_REG_SZ: u32 = 0x2;

    extern "advapi32" fn RegGetValueW(hkey: w.HKEY, sub_key: ?[*:0]const u16, value: ?[*:0]const u16, flags: u32, kind: ?*u32, data: ?*anyopaque, size: ?*u32) callconv(.winapi) i32;
    extern "kernel32" fn SetEnvironmentVariableW(name: [*:0]const u16, value: ?[*:0]const u16) callconv(.winapi) w.BOOL;

    /// The `Path` value under `key\sub_key`, or "" when it is missing.
    fn readPath(a: std.mem.Allocator, key: w.HKEY, comptime sub_key: []const u8) ![]const u8 {
        const sub = std.unicode.utf8ToUtf16LeStringLiteral(sub_key);
        const name = std.unicode.utf8ToUtf16LeStringLiteral("Path");
        var size: u32 = 0;
        if (RegGetValueW(key, sub, name, RRF_RT_REG_SZ, null, null, &size) != 0 or size < 2) return "";
        const buf = try a.alloc(u16, size / 2);
        if (RegGetValueW(key, sub, name, RRF_RT_REG_SZ, null, buf.ptr, &size) != 0) return "";
        return std.unicode.wtf16LeToWtf8Alloc(a, std.mem.sliceTo(buf, 0));
    }

    fn setProcessPath(a: std.mem.Allocator, value: []const u8) bool {
        const v = std.unicode.wtf8ToWtf16LeAllocZ(a, value) catch return false;
        return SetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("PATH"), v).toBool();
    }
};

test "withSavedPath appends only folders the current PATH lacks" {
    const a = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    try std.testing.expect((try withSavedPath(aa, "C:\\a;C:\\B\\", &.{ "c:\\A\\", "C:\\b;;" })) == null);
    try std.testing.expectEqualStrings(
        "C:\\a;C:\\gcc\\bin;C:\\x",
        (try withSavedPath(aa, "C:\\a", &.{ "C:\\a;C:\\gcc\\bin", "C:\\x;c:\\GCC\\bin\\" })).?,
    );
    try std.testing.expectEqualStrings("C:\\x", (try withSavedPath(aa, "", &.{"C:\\x"})).?);
}
