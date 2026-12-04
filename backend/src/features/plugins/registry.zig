const std = @import("std");
const Allocator = std.mem.Allocator;
const manifest = @import("manifest.zig");

pub const PluginRegistry = struct {
    plugins: []manifest.PluginManifest,

    pub fn load(gpa: Allocator, io: std.Io, plugins_dir: []const u8) !PluginRegistry {
        const cwd = std.Io.Dir.cwd();
        var dir = cwd.openDir(io, plugins_dir, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => return .{ .plugins = &.{} },
            else => return err,
        };
        defer dir.close(io);

        var list: std.ArrayList(manifest.PluginManifest) = .empty;
        errdefer {
            for (list.items) |*p| p.deinit(gpa);
            list.deinit(gpa);
        }

        var it = dir.iterate();
        while (try it.next(io)) |entry| {
            if (entry.kind != .directory) continue;
            const pdir = try std.fs.path.join(gpa, &.{ plugins_dir, entry.name });
            defer gpa.free(pdir);
            const loaded = manifest.PluginManifest.loadFromFile(gpa, io, pdir) catch continue;
            try list.append(gpa, loaded);
        }

        std.mem.sort(manifest.PluginManifest, list.items, {}, struct {
            fn lessThan(_: void, a: manifest.PluginManifest, b: manifest.PluginManifest) bool {
                return std.mem.order(u8, a.id, b.id) == .lt;
            }
        }.lessThan);

        return .{ .plugins = try list.toOwnedSlice(gpa) };
    }

    /// Removes plugins the user switched off on the Plugins page. Used by authoring features (styles,
    /// course kinds, agent hooks); runners keep working for courses that already use them.
    pub fn dropDisabled(self: *PluginRegistry, gpa: Allocator, io: std.Io, data_dir: []const u8) void {
        const disabled = @import("enabled.zig").loadDisabled(gpa, io, data_dir) catch return;
        defer {
            for (disabled) |d| gpa.free(d);
            gpa.free(disabled);
        }
        if (disabled.len == 0) return;
        var kept: std.ArrayList(manifest.PluginManifest) = .empty;
        for (self.plugins) |*p| {
            var off = false;
            for (disabled) |d| if (std.mem.eql(u8, d, p.id)) {
                off = true;
            };
            if (off) {
                p.deinit(gpa);
            } else {
                kept.append(gpa, p.*) catch {
                    p.deinit(gpa);
                };
            }
        }
        gpa.free(self.plugins);
        self.plugins = kept.toOwnedSlice(gpa) catch &.{};
    }

    pub fn deinit(self: *PluginRegistry, gpa: Allocator) void {
        for (self.plugins) |*p| p.deinit(gpa);
        gpa.free(self.plugins);
    }

    pub fn findById(self: PluginRegistry, id: []const u8) ?manifest.PluginManifest {
        for (self.plugins) |p| {
            if (std.mem.eql(u8, p.id, id)) return p;
        }
        return null;
    }

    pub fn hasBlockType(self: PluginRegistry, plugin_id: []const u8, block_type: []const u8) bool {
        const p = self.findById(plugin_id) orelse return false;
        for (p.blocks) |b| {
            if (std.mem.eql(u8, b.type, block_type)) return true;
        }
        return false;
    }

    /// First enabled plugin that declares "authoring-style-override" (it replaces the verbatim default).
    pub fn findStyleOverride(self: PluginRegistry, enabled_ids: []const []const u8) ?manifest.PluginManifest {
        for (enabled_ids) |id| {
            const p = self.findById(id) orelse continue;
            for (p.capabilities) |cap| {
                if (std.mem.eql(u8, cap, "authoring-style-override")) return p;
            }
        }
        return null;
    }

    pub fn hasAuthoringStyleOverride(self: PluginRegistry, enabled_ids: []const []const u8) bool {
        for (enabled_ids) |id| {
            const p = self.findById(id) orelse continue;
            for (p.capabilities) |cap| {
                if (std.mem.eql(u8, cap, "authoring-style-override")) return true;
            }
        }
        return false;
    }

    pub fn collectAuthoringHooksAlloc(self: PluginRegistry, gpa: Allocator, enabled_ids: []const []const u8) ![]u8 {
        var aw: std.Io.Writer.Allocating = .init(gpa);
        errdefer aw.deinit();
        const w = &aw.writer;

        for (enabled_ids) |id| {
            const p = self.findById(id) orelse continue;
            if (p.authoring_prompt) |ap| {
                try w.print("\n[Plugin Authoring Hook: {s}]\n{s}\n", .{ p.id, ap });
            }
        }
        return aw.toOwnedSlice();
    }
};
