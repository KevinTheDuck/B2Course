//! Process environment captured once at startup, for building child-process environments.
const std = @import("std");

var parent: ?*const std.process.Environ.Map = null;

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
