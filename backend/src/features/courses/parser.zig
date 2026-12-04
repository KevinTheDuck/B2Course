const std = @import("std");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");
const model = @import("model.zig");

pub const ParsedLesson = struct {
    steps: []model.LessonStep,

    pub fn deinit(self: *ParsedLesson, gpa: Allocator) void {
        for (self.steps) |*s| s.deinit(gpa);
        gpa.free(self.steps);
    }
};

const AttrPair = struct {
    key: []const u8,
    value: []const u8,
};

fn parseAttrs(gpa: Allocator, attr_str: []const u8) ![]AttrPair {
    var list: std.ArrayList(AttrPair) = .empty;
    errdefer list.deinit(gpa);

    var i: usize = 0;
    while (i < attr_str.len) {
        while (i < attr_str.len and (attr_str[i] == ' ' or attr_str[i] == '\t')) : (i += 1) {}
        if (i >= attr_str.len) break;
        const key_start = i;
        while (i < attr_str.len and attr_str[i] != '=' and attr_str[i] != ' ') : (i += 1) {}
        const key = attr_str[key_start..i];
        if (i >= attr_str.len or attr_str[i] != '=') break;
        i += 1; // skip '='
        if (i >= attr_str.len or attr_str[i] != '"') break;
        i += 1; // skip opening '"'
        const val_start = i;
        while (i < attr_str.len and attr_str[i] != '"') : (i += 1) {}
        const val = attr_str[val_start..i];
        if (i < attr_str.len and attr_str[i] == '"') i += 1;
        try list.append(gpa, .{ .key = key, .value = val });
    }
    return list.toOwnedSlice(gpa);
}

fn findAttr(attrs: []const AttrPair, key: []const u8) ?[]const u8 {
    for (attrs) |a| {
        if (std.mem.eql(u8, a.key, key)) return a.value;
    }
    return null;
}

const DirectiveHeader = struct {
    name: []const u8,
    attrs_raw: []const u8,
};

fn parseDirectiveHeader(line: []const u8) ?DirectiveHeader {
    const trimmed = std.mem.trim(u8, line, " \t\r");
    if (!std.mem.startsWith(u8, trimmed, ":::")) return null;
    const rest = trimmed[3..];
    if (rest.len == 0) return null;
    if (std.mem.indexOfScalar(u8, rest, '{')) |brace_idx| {
        const end_brace = std.mem.lastIndexOfScalar(u8, rest, '}') orelse return null;
        if (end_brace < brace_idx) return null;
        return .{
            .name = std.mem.trim(u8, rest[0..brace_idx], " \t"),
            .attrs_raw = rest[brace_idx + 1 .. end_brace],
        };
    }
    return .{
        .name = std.mem.trim(u8, rest, " \t"),
        .attrs_raw = "",
    };
}

fn flushMarkdown(gpa: Allocator, md_buf: *std.ArrayList(u8), blocks: *std.ArrayList(model.LessonBlock)) !void {
    const trimmed = std.mem.trim(u8, md_buf.items, " \n\r\t");
    if (trimmed.len > 0) {
        try blocks.append(gpa, .{ .markdown = try gpa.dupe(u8, trimmed) });
    }
    md_buf.clearRetainingCapacity();
}

pub fn parseLessonMarkdown(gpa: Allocator, markdown: []const u8) !ParsedLesson {
    var steps: std.ArrayList(model.LessonStep) = .empty;
    errdefer {
        for (steps.items) |*s| s.deinit(gpa);
        steps.deinit(gpa);
    }

    var current_step_id: ?[]const u8 = null;
    var current_step_title: ?[]const u8 = null;
    var current_step_minutes: usize = 3;
    var current_blocks: std.ArrayList(model.LessonBlock) = .empty;
    var md_buf: std.ArrayList(u8) = .empty;
    defer md_buf.deinit(gpa);

    errdefer {
        if (current_step_id) |id| gpa.free(id);
        if (current_step_title) |t| gpa.free(t);
        for (current_blocks.items) |*b| b.deinit(gpa);
        current_blocks.deinit(gpa);
    }

    var in_code_fence = false;
    var active_block_name: ?[]const u8 = null;
    var active_block_attrs: []AttrPair = &.{};
    var block_body: std.ArrayList(u8) = .empty;
    defer block_body.deinit(gpa);

    var line_it = std.mem.splitScalar(u8, markdown, '\n');
    while (line_it.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        const trimmed = std.mem.trim(u8, line, " \t");

        if (active_block_name) |bname| {
            if (std.mem.eql(u8, trimmed, "```")) {
                in_code_fence = !in_code_fence;
            }
            if (!in_code_fence and std.mem.eql(u8, trimmed, ":::")) {
                // Close inner directive block
                const block = try buildInnerBlock(gpa, bname, active_block_attrs, block_body.items);
                try current_blocks.append(gpa, block);
                gpa.free(active_block_attrs);
                active_block_attrs = &.{};
                gpa.free(bname);
                active_block_name = null;
                block_body.clearRetainingCapacity();
            } else {
                if (block_body.items.len > 0) try block_body.append(gpa, '\n');
                try block_body.appendSlice(gpa, line);
            }
            continue;
        }

        if (std.mem.startsWith(u8, trimmed, "```")) {
            in_code_fence = !in_code_fence;
            if (md_buf.items.len > 0) try md_buf.append(gpa, '\n');
            try md_buf.appendSlice(gpa, line);
            continue;
        }

        if (!in_code_fence) {
            if (parseDirectiveHeader(trimmed)) |hdr| {
                if (std.mem.eql(u8, hdr.name, "step")) {
                    // Close previous step if open
                    if (current_step_id != null) {
                        try flushMarkdown(gpa, &md_buf, &current_blocks);
                        try steps.append(gpa, .{
                            .id = current_step_id.?,
                            .title = current_step_title.?,
                            .minutes = current_step_minutes,
                            .blocks = try current_blocks.toOwnedSlice(gpa),
                        });
                        current_step_id = null;
                        current_step_title = null;
                        current_blocks = .empty;
                    }
                    const attrs = try parseAttrs(gpa, hdr.attrs_raw);
                    defer gpa.free(attrs);
                    const sid = findAttr(attrs, "id") orelse return error.MissingStepId;
                    const stitle = findAttr(attrs, "title") orelse sid;
                    const min_str = findAttr(attrs, "minutes") orelse "3";
                    current_step_id = try gpa.dupe(u8, sid);
                    current_step_title = try gpa.dupe(u8, stitle);
                    current_step_minutes = std.fmt.parseInt(usize, min_str, 10) catch 3;
                    continue;
                } else if (std.mem.eql(u8, hdr.name, "endstep")) {
                    if (current_step_id != null) {
                        try flushMarkdown(gpa, &md_buf, &current_blocks);
                        try steps.append(gpa, .{
                            .id = current_step_id.?,
                            .title = current_step_title.?,
                            .minutes = current_step_minutes,
                            .blocks = try current_blocks.toOwnedSlice(gpa),
                        });
                        current_step_id = null;
                        current_step_title = null;
                        current_blocks = .empty;
                    }
                    continue;
                } else if (std.mem.eql(u8, hdr.name, "diagram") or
                    std.mem.eql(u8, hdr.name, "check") or
                    std.mem.eql(u8, hdr.name, "exercise") or
                    std.mem.startsWith(u8, hdr.name, "plugin:"))
                {
                    if (current_step_id == null) {
                        current_step_id = try gpa.dupe(u8, "step-1");
                        current_step_title = try gpa.dupe(u8, "Overview");
                        current_step_minutes = 3;
                    }
                    try flushMarkdown(gpa, &md_buf, &current_blocks);
                    active_block_name = try gpa.dupe(u8, hdr.name);
                    active_block_attrs = try parseAttrs(gpa, hdr.attrs_raw);
                    block_body.clearRetainingCapacity();
                    continue;
                }
            }
        }

        if (current_step_id == null and trimmed.len > 0) {
            current_step_id = try gpa.dupe(u8, "step-1");
            current_step_title = try gpa.dupe(u8, "Overview");
            current_step_minutes = 3;
        }
        if (md_buf.items.len > 0) try md_buf.append(gpa, '\n');
        try md_buf.appendSlice(gpa, line);
    }

    if (active_block_name) |bname| {
        gpa.free(bname);
        gpa.free(active_block_attrs);
        return error.UnclosedDirectiveBlock;
    }

    if (current_step_id != null) {
        try flushMarkdown(gpa, &md_buf, &current_blocks);
        try steps.append(gpa, .{
            .id = current_step_id.?,
            .title = current_step_title.?,
            .minutes = current_step_minutes,
            .blocks = try current_blocks.toOwnedSlice(gpa),
        });
        current_step_id = null;
        current_step_title = null;
        current_blocks = .empty;
    }

    return .{ .steps = try steps.toOwnedSlice(gpa) };
}

fn buildInnerBlock(
    gpa: Allocator,
    name: []const u8,
    attrs: []const AttrPair,
    body_raw: []const u8,
) !model.LessonBlock {
    const body = std.mem.trim(u8, body_raw, " \n\r\t");
    if (std.mem.eql(u8, name, "diagram")) {
        const dtype = findAttr(attrs, "type") orelse "mermaid";
        const caption = findAttr(attrs, "caption") orelse return error.MissingDiagramCaption;
        const reason = findAttr(attrs, "reason") orelse return error.MissingDiagramReason;
        if (reason.len == 0 or caption.len == 0 or body.len == 0) return error.InvalidDiagramBlock;
        return .{ .diagram = .{
            .diagram_type = try gpa.dupe(u8, dtype),
            .caption = try gpa.dupe(u8, caption),
            .reason = try gpa.dupe(u8, reason),
            .content = try gpa.dupe(u8, body),
        } };
    } else if (std.mem.eql(u8, name, "check")) {
        const id = findAttr(attrs, "id") orelse return error.MissingCheckId;
        const kind = findAttr(attrs, "kind") orelse "concept-mcq";
        var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch return error.InvalidCheckJson;
        defer parsed.deinit();
        if (parsed.value != .object) return error.InvalidCheckJson;
        const prompt = json_util.getObjString(parsed.value, "prompt") orelse return error.InvalidCheckJson;
        const explanation = json_util.getObjString(parsed.value, "explanation") orelse return error.InvalidCheckJson;
        const code = json_util.getObjString(parsed.value, "code") orelse "";
        const language = json_util.getObjString(parsed.value, "language") orelse "";
        const expected = json_util.getObjString(parsed.value, "expected_answer") orelse "";
        const correct_idx = json_util.getObjInt(parsed.value, "correct_index");
        const options = try json_util.cloneStringArray(gpa, parsed.value, "options");
        return .{ .check = .{
            .id = try gpa.dupe(u8, id),
            .check_kind = try gpa.dupe(u8, kind),
            .prompt = try gpa.dupe(u8, prompt),
            .code = try gpa.dupe(u8, code),
            .language = try gpa.dupe(u8, language),
            .options = options,
            .correct_index = correct_idx,
            .expected_answer = try gpa.dupe(u8, expected),
            .explanation = try gpa.dupe(u8, explanation),
        } };
    } else if (std.mem.eql(u8, name, "exercise")) {
        const id = findAttr(attrs, "id") orelse return error.MissingExerciseId;
        const diff = findAttr(attrs, "difficulty") orelse "easy";
        if (!std.mem.eql(u8, diff, "easy") and !std.mem.eql(u8, diff, "medium") and !std.mem.eql(u8, diff, "challenging")) {
            return error.InvalidExerciseDifficulty;
        }
        const path = findAttr(attrs, "path") orelse return error.MissingExercisePath;
        return .{ .exercise = .{
            .id = try gpa.dupe(u8, id),
            .difficulty = try gpa.dupe(u8, diff),
            .path = try gpa.dupe(u8, path),
        } };
    } else if (std.mem.startsWith(u8, name, "plugin:")) {
        const rest = name["plugin:".len..];
        const colon = std.mem.indexOfScalar(u8, rest, ':') orelse return error.InvalidPluginBlockName;
        const plugin_id = rest[0..colon];
        const block_type = rest[colon + 1 ..];
        const id = findAttr(attrs, "id") orelse return error.MissingPluginBlockId;
        const diff = findAttr(attrs, "difficulty") orelse "";
        // Verify JSON payload is valid JSON object
        var parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch return error.InvalidPluginPayloadJson;
        defer parsed.deinit();
        if (parsed.value != .object) return error.InvalidPluginPayloadJson;
        return .{ .plugin = .{
            .plugin_id = try gpa.dupe(u8, plugin_id),
            .block_type = try gpa.dupe(u8, block_type),
            .id = try gpa.dupe(u8, id),
            .difficulty = try gpa.dupe(u8, diff),
            .payload_json = try gpa.dupe(u8, body),
        } };
    }
    return error.UnknownDirective;
}

test "parseLessonMarkdown parses steps, diagram, check, plugin, exercise" {
    const gpa = std.testing.allocator;
    const sample =
        \\:::step{id="s1" title="Hello C++23" minutes="4"}
        \\Welcome to modern C++23.
        \\
        \\:::diagram{type="mermaid" caption="Build pipeline" reason="Shows source to module BMI to binary"}
        \\flowchart LR
        \\  A[main.cpp] --> B[Binary]
        \\:::
        \\
        \\:::check{id="c1" kind="concept-mcq"}
        \\{"prompt":"What imports the standard library in C++23?","options":["import std;","use std;"],"correct_index":0,"explanation":"C++23 introduces import std;"}
        \\:::
        \\
        \\:::plugin:interview-drill:question{id="iv1" difficulty="medium"}
        \\{"prompt":"Why modules over headers?","concepts":["modules"],"rubric":["Single compilation"],"model_answer":"Modules avoid textual inclusion.","follow_up_traps":["Macro leakage"]}
        \\:::
        \\
        \\:::exercise{id="ex1" difficulty="easy" path="exercises/ex1-hello"}
        \\:::
        \\:::endstep
    ;

    var parsed = try parseLessonMarkdown(gpa, sample);
    defer parsed.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), parsed.steps.len);
    try std.testing.expectEqualStrings("s1", parsed.steps[0].id);
    try std.testing.expectEqual(@as(usize, 5), parsed.steps[0].blocks.len);
}
