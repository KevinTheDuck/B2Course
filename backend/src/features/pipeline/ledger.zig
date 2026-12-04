const std = @import("std");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");

pub const ChapterSummaryEntry = struct {
    chapter_id: []const u8,
    summary: []const u8,
};

pub const CourseLedger = struct {
    course_id: []const u8,
    concepts_introduced: []const []const u8,
    syntax_and_apis_allowed: []const []const u8,
    running_examples: []const []const u8,
    chapter_summaries: []ChapterSummaryEntry,

    pub fn loadOrInit(gpa: Allocator, io: std.Io, courses_dir: []const u8, course_id: []const u8) !CourseLedger {
        const ledger_path = try std.fs.path.join(gpa, &.{ courses_dir, course_id, "ledger.json" });
        defer gpa.free(ledger_path);

        const raw = std.Io.Dir.cwd().readFileAlloc(io, ledger_path, gpa, .limited(2 * 1024 * 1024)) catch {
            return .{
                .course_id = try gpa.dupe(u8, course_id),
                .concepts_introduced = &.{},
                .syntax_and_apis_allowed = &.{},
                .running_examples = &.{},
                .chapter_summaries = &.{},
            };
        };
        defer gpa.free(raw);

        var parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
        defer parsed.deinit();
        const root = parsed.value;
        if (root != .object) return error.InvalidLedger;

        var sums: std.ArrayList(ChapterSummaryEntry) = .empty;
        errdefer {
            for (sums.items) |s| {
                gpa.free(s.chapter_id);
                gpa.free(s.summary);
            }
            sums.deinit(gpa);
        }
        if (json_util.getObjArray(root, "chapter_summaries")) |arr| {
            for (arr) |item| {
                if (item != .object) continue;
                const chid = json_util.getObjString(item, "chapter_id") orelse continue;
                const s = json_util.getObjString(item, "summary") orelse "";
                try sums.append(gpa, .{
                    .chapter_id = try gpa.dupe(u8, chid),
                    .summary = try gpa.dupe(u8, s),
                });
            }
        }

        return .{
            .course_id = try gpa.dupe(u8, json_util.getObjString(root, "course_id") orelse course_id),
            .concepts_introduced = try json_util.cloneStringArray(gpa, root, "concepts_introduced"),
            .syntax_and_apis_allowed = try json_util.cloneStringArray(gpa, root, "syntax_and_apis_allowed"),
            .running_examples = try json_util.cloneStringArray(gpa, root, "running_examples"),
            .chapter_summaries = try sums.toOwnedSlice(gpa),
        };
    }

    pub fn deinit(self: *CourseLedger, gpa: Allocator) void {
        gpa.free(self.course_id);
        for (self.concepts_introduced) |s| gpa.free(s);
        gpa.free(self.concepts_introduced);
        for (self.syntax_and_apis_allowed) |s| gpa.free(s);
        gpa.free(self.syntax_and_apis_allowed);
        for (self.running_examples) |s| gpa.free(s);
        gpa.free(self.running_examples);
        for (self.chapter_summaries) |s| {
            gpa.free(s.chapter_id);
            gpa.free(s.summary);
        }
        gpa.free(self.chapter_summaries);
    }

    pub fn writeJson(self: CourseLedger, w: *std.Io.Writer) !void {
        try w.writeAll("{\"course_id\":");
        try json_util.writeJsonString(w, self.course_id);
        try w.writeAll(",\"concepts_introduced\":[");
        for (self.concepts_introduced, 0..) |c, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, c);
        }
        try w.writeAll("],\"syntax_and_apis_allowed\":[");
        for (self.syntax_and_apis_allowed, 0..) |s, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, s);
        }
        try w.writeAll("],\"running_examples\":[");
        for (self.running_examples, 0..) |r, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, r);
        }
        try w.writeAll("],\"chapter_summaries\":[");
        for (self.chapter_summaries, 0..) |cs, i| {
            if (i > 0) try w.writeByte(',');
            try w.writeAll("{\"chapter_id\":");
            try json_util.writeJsonString(w, cs.chapter_id);
            try w.writeAll(",\"summary\":");
            try json_util.writeJsonString(w, cs.summary);
            try w.writeByte('}');
        }
        try w.writeAll("]}");
    }

    pub fn save(self: CourseLedger, gpa: Allocator, io: std.Io, courses_dir: []const u8) !void {
        const course_dir = try std.fs.path.join(gpa, &.{ courses_dir, self.course_id });
        defer gpa.free(course_dir);
        try std.Io.Dir.cwd().createDirPath(io, course_dir);

        const ledger_path = try std.fs.path.join(gpa, &.{ course_dir, "ledger.json" });
        defer gpa.free(ledger_path);

        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();
        try self.writeJson(&aw.writer);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = ledger_path, .data = aw.writer.buffered() });
    }
};

/// Applies a JSON patch (`add_concepts`, `add_apis`, `add_running_examples`, `chapter_summary`)
/// to `ledger.json` deduplicating entries and updating the chapter summary in place.
pub fn applyPatch(
    gpa: Allocator,
    io: std.Io,
    courses_dir: []const u8,
    course_id: []const u8,
    chapter_id: []const u8,
    patch_val: std.json.Value,
) !void {
    var cur = try CourseLedger.loadOrInit(gpa, io, courses_dir, course_id);
    defer cur.deinit(gpa);

    const new_concepts = try mergeUniqueStrings(gpa, cur.concepts_introduced, json_util.getObjArray(patch_val, "add_concepts") orelse &.{});
    defer {
        for (new_concepts) |s| gpa.free(s);
        gpa.free(new_concepts);
    }
    const new_apis = try mergeUniqueStrings(gpa, cur.syntax_and_apis_allowed, json_util.getObjArray(patch_val, "add_apis") orelse &.{});
    defer {
        for (new_apis) |s| gpa.free(s);
        gpa.free(new_apis);
    }
    const new_examples = try mergeUniqueStrings(gpa, cur.running_examples, json_util.getObjArray(patch_val, "add_running_examples") orelse &.{});
    defer {
        for (new_examples) |s| gpa.free(s);
        gpa.free(new_examples);
    }

    var sums: std.ArrayList(ChapterSummaryEntry) = .empty;
    defer {
        for (sums.items) |s| {
            gpa.free(s.chapter_id);
            gpa.free(s.summary);
        }
        sums.deinit(gpa);
    }
    const summary_text = json_util.getObjString(patch_val, "chapter_summary");
    var replaced = false;
    for (cur.chapter_summaries) |cs| {
        if (summary_text != null and std.mem.eql(u8, cs.chapter_id, chapter_id)) {
            try sums.append(gpa, .{
                .chapter_id = try gpa.dupe(u8, chapter_id),
                .summary = try gpa.dupe(u8, summary_text.?),
            });
            replaced = true;
        } else {
            try sums.append(gpa, .{
                .chapter_id = try gpa.dupe(u8, cs.chapter_id),
                .summary = try gpa.dupe(u8, cs.summary),
            });
        }
    }
    if (summary_text != null and !replaced) {
        try sums.append(gpa, .{
            .chapter_id = try gpa.dupe(u8, chapter_id),
            .summary = try gpa.dupe(u8, summary_text.?),
        });
    }

    const updated: CourseLedger = .{
        .course_id = cur.course_id,
        .concepts_introduced = new_concepts,
        .syntax_and_apis_allowed = new_apis,
        .running_examples = new_examples,
        .chapter_summaries = sums.items,
    };
    try updated.save(gpa, io, courses_dir);
}

fn mergeUniqueStrings(gpa: Allocator, existing: []const []const u8, additions: []const std.json.Value) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (list.items) |s| gpa.free(s);
        list.deinit(gpa);
    }
    var seen = std.StringHashMap(void).init(gpa);
    defer seen.deinit();

    for (existing) |s| {
        if (!seen.contains(s)) {
            try seen.put(s, {});
            try list.append(gpa, try gpa.dupe(u8, s));
        }
    }
    for (additions) |v| {
        if (v != .string) continue;
        if (!seen.contains(v.string)) {
            try seen.put(v.string, {});
            try list.append(gpa, try gpa.dupe(u8, v.string));
        }
    }
    return list.toOwnedSlice(gpa);
}
