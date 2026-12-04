const std = @import("std");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");

pub const FrontendSpec = struct {
    entry: []const u8,
    styles: []const []const u8 = &.{},
};

pub const BackendSpec = struct {
    command: []const []const u8,
    protocol: []const u8 = "json-rpc-stdio",
    timeout_ms: u64 = 30_000,
};

pub const DeclarativeRunner = struct {
    compile_cmd: []const []const u8 = &.{},
    run_cmd: []const []const u8 = &.{},
    test_cmd: []const []const u8 = &.{},
    timeout_ms: u64 = 15_000,
};

pub const RunnerSpec = struct {
    language: []const u8,
    profiles: []const []const u8 = &.{},
    default_profile: []const u8 = "default",
    declarative: ?DeclarativeRunner = null,
    /// How exercises are verified: "solution-passes-starter-fails" (default) or "solution-passes".
    verification: []const u8 = "solution-passes-starter-fails",
};

pub const BlockSpec = struct {
    type: []const u8,
    title: []const u8,
    description: []const u8 = "",
    required_fields: []const []const u8 = &.{},
};

pub const PluginManifest = struct {
    id: []const u8,
    name: []const u8,
    version: []const u8,
    description: []const u8,
    dir_path: []const u8,
    capabilities: []const []const u8,
    frontend: ?FrontendSpec = null,
    backend: ?BackendSpec = null,
    runner: ?RunnerSpec = null,
    blocks: []const BlockSpec = &.{},
    authoring_prompt: ?[]const u8 = null,
    /// Optional "course kind" this plugin offers (capability "course-kit"): raw JSON object with
    /// name, description, language, plugins, runner_profiles, environment, requirements.
    kit_json: ?[]const u8 = null,

    pub fn loadFromFile(gpa: Allocator, io: std.Io, plugin_dir: []const u8) !PluginManifest {
        const manifest_path = try std.fs.path.join(gpa, &.{ plugin_dir, "plugin.json" });
        defer gpa.free(manifest_path);

        const raw = try std.Io.Dir.cwd().readFileAlloc(io, manifest_path, gpa, .limited(2 * 1024 * 1024));
        defer gpa.free(raw);

        var parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
        defer parsed.deinit();

        const root = parsed.value;
        if (root != .object) return error.InvalidPluginManifest;

        const id = json_util.getObjString(root, "id") orelse return error.InvalidPluginManifest;
        const name = json_util.getObjString(root, "name") orelse id;
        const version = json_util.getObjString(root, "version") orelse "0.1.0";
        const description = json_util.getObjString(root, "description") orelse "";

        const capabilities = try json_util.cloneStringArray(gpa, root, "capabilities");

        var frontend: ?FrontendSpec = null;
        if (root.object.get("frontend")) |fv| {
            if (fv == .object) {
                if (json_util.getObjString(fv, "entry")) |entry| {
                    frontend = .{
                        .entry = try gpa.dupe(u8, entry),
                        .styles = try json_util.cloneStringArray(gpa, fv, "styles"),
                    };
                }
            }
        }

        var backend: ?BackendSpec = null;
        if (root.object.get("backend")) |bv| {
            if (bv == .object) {
                const cmd = try json_util.cloneStringArray(gpa, bv, "command");
                if (cmd.len > 0) {
                    const proto = json_util.getObjString(bv, "protocol") orelse "json-rpc-stdio";
                    const timeout_i = json_util.getObjInt(bv, "timeout_ms") orelse 30_000;
                    backend = .{
                        .command = cmd,
                        .protocol = try gpa.dupe(u8, proto),
                        .timeout_ms = @intCast(@max(1000, timeout_i)),
                    };
                }
            }
        }

        var runner: ?RunnerSpec = null;
        if (root.object.get("runner")) |rv| {
            if (rv == .object) {
                const lang = json_util.getObjString(rv, "language") orelse "";
                const profiles = try json_util.cloneStringArray(gpa, rv, "profiles");
                const def_prof = json_util.getObjString(rv, "default_profile") orelse if (profiles.len > 0) profiles[0] else "default";
                var decl: ?DeclarativeRunner = null;
                if (rv.object.get("declarative")) |dv| {
                    if (dv == .object) {
                        decl = .{
                            .compile_cmd = try json_util.cloneStringArray(gpa, dv, "compile_cmd"),
                            .run_cmd = try json_util.cloneStringArray(gpa, dv, "run_cmd"),
                            .test_cmd = try json_util.cloneStringArray(gpa, dv, "test_cmd"),
                            .timeout_ms = @intCast(@max(1000, json_util.getObjInt(dv, "timeout_ms") orelse 15_000)),
                        };
                    }
                }
                runner = .{
                    .language = try gpa.dupe(u8, lang),
                    .profiles = profiles,
                    .default_profile = try gpa.dupe(u8, def_prof),
                    .declarative = decl,
                    .verification = try gpa.dupe(u8, json_util.getObjString(rv, "verification") orelse "solution-passes-starter-fails"),
                };
            }
        }

        var blocks_list: std.ArrayList(BlockSpec) = .empty;
        if (json_util.getObjArray(root, "blocks")) |arr| {
            for (arr) |item| {
                if (item != .object) continue;
                const btype = json_util.getObjString(item, "type") orelse continue;
                const btitle = json_util.getObjString(item, "title") orelse btype;
                const bdesc = json_util.getObjString(item, "description") orelse "";
                try blocks_list.append(gpa, .{
                    .type = try gpa.dupe(u8, btype),
                    .title = try gpa.dupe(u8, btitle),
                    .description = try gpa.dupe(u8, bdesc),
                    .required_fields = try json_util.cloneStringArray(gpa, item, "required_fields"),
                });
            }
        }

        const authoring_prompt: ?[]const u8 = if (json_util.getObjString(root, "authoring_prompt")) |ap|
            try gpa.dupe(u8, ap)
        else
            null;

        var kit_json: ?[]const u8 = null;
        if (root.object.get("kit")) |kv| if (kv == .object) {
            kit_json = try json_util.stringifyAlloc(gpa, kv);
        };

        return .{
            .kit_json = kit_json,
            .id = try gpa.dupe(u8, id),
            .name = try gpa.dupe(u8, name),
            .version = try gpa.dupe(u8, version),
            .description = try gpa.dupe(u8, description),
            .dir_path = try gpa.dupe(u8, plugin_dir),
            .capabilities = capabilities,
            .frontend = frontend,
            .backend = backend,
            .runner = runner,
            .blocks = try blocks_list.toOwnedSlice(gpa),
            .authoring_prompt = authoring_prompt,
        };
    }

    pub fn deinit(self: *PluginManifest, gpa: Allocator) void {
        gpa.free(self.id);
        gpa.free(self.name);
        gpa.free(self.version);
        gpa.free(self.description);
        gpa.free(self.dir_path);
        for (self.capabilities) |c| gpa.free(c);
        gpa.free(self.capabilities);
        if (self.frontend) |f| {
            gpa.free(f.entry);
            for (f.styles) |s| gpa.free(s);
            gpa.free(f.styles);
        }
        if (self.backend) |b| {
            for (b.command) |c| gpa.free(c);
            gpa.free(b.command);
            gpa.free(b.protocol);
        }
        if (self.runner) |r| {
            gpa.free(r.language);
            for (r.profiles) |p| gpa.free(p);
            gpa.free(r.profiles);
            gpa.free(r.default_profile);
            gpa.free(r.verification);
            if (r.declarative) |d| {
                for (d.compile_cmd) |c| gpa.free(c);
                gpa.free(d.compile_cmd);
                for (d.run_cmd) |c| gpa.free(c);
                gpa.free(d.run_cmd);
                for (d.test_cmd) |c| gpa.free(c);
                gpa.free(d.test_cmd);
            }
        }
        for (self.blocks) |b| {
            gpa.free(b.type);
            gpa.free(b.title);
            gpa.free(b.description);
            for (b.required_fields) |rf| gpa.free(rf);
            gpa.free(b.required_fields);
        }
        gpa.free(self.blocks);
        if (self.authoring_prompt) |ap| gpa.free(ap);
        if (self.kit_json) |k| gpa.free(k);
    }

    pub fn writeSummaryJson(self: PluginManifest, w: *std.Io.Writer) !void {
        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, self.id);
        try w.writeAll(",\"name\":");
        try json_util.writeJsonString(w, self.name);
        try w.writeAll(",\"version\":");
        try json_util.writeJsonString(w, self.version);
        try w.writeAll(",\"description\":");
        try json_util.writeJsonString(w, self.description);
        try w.writeAll(",\"capabilities\":[");
        for (self.capabilities, 0..) |cap, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, cap);
        }
        try w.writeByte(']');
        if (self.frontend) |f| {
            try w.writeAll(",\"frontend\":{\"entry\":");
            try json_util.writeJsonString(w, f.entry);
            try w.writeAll(",\"asset_url\":");
            var buf: [256]u8 = undefined;
            const url = std.fmt.bufPrint(&buf, "/api/v1/plugins/{s}/assets/{s}", .{ self.id, f.entry }) catch "/api/v1/plugins";
            try json_util.writeJsonString(w, url);
            try w.writeAll(",\"styles\":[");
            for (f.styles, 0..) |s, i| {
                if (i > 0) try w.writeByte(',');
                try json_util.writeJsonString(w, s);
            }
            try w.writeAll("]}");
        }
        if (self.runner) |r| {
            try w.writeAll(",\"runner\":{\"language\":");
            try json_util.writeJsonString(w, r.language);
            try w.writeAll(",\"profiles\":[");
            for (r.profiles, 0..) |p, i| {
                if (i > 0) try w.writeByte(',');
                try json_util.writeJsonString(w, p);
            }
            try w.writeAll("],\"default_profile\":");
            try json_util.writeJsonString(w, r.default_profile);
            try w.writeByte('}');
        }
        if (self.blocks.len > 0) {
            try w.writeAll(",\"blocks\":[");
            for (self.blocks, 0..) |b, i| {
                if (i > 0) try w.writeByte(',');
                try w.writeAll("{\"type\":");
                try json_util.writeJsonString(w, b.type);
                try w.writeAll(",\"title\":");
                try json_util.writeJsonString(w, b.title);
                try w.writeByte('}');
            }
            try w.writeByte(']');
        }
        try w.writeAll(",\"has_backend_rpc\":");
        try w.writeAll(if (self.backend != null) "true" else "false");
        if (self.authoring_prompt) |ap| {
            try w.writeAll(",\"authoring_prompt\":");
            try json_util.writeJsonString(w, ap);
        }
        try w.writeByte('}');
    }
};
