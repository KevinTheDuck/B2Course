//! Writing style for authoring agents.
//!
//! Core default: VERBATIM & UNCOMPRESSED — the book's words are transferred 1:1 (no compaction,
//! summary, or paraphrase). A course opts into another style only by enabling a plugin that declares
//! the `authoring-style-override` capability (e.g. the built-in `condensed-style` plugin); that
//! plugin's `authoring_prompt` then replaces the verbatim rules.
const std = @import("std");
const plugin_registry = @import("../plugins/registry.zig");

pub const VERBATIM_MODE = "verbatim-uncompressed";
pub const OVERRIDE_MODE = "plugin-override";

/// Rules every style shares (format & interactivity). Language-neutral on purpose.
pub const FORMAT_RULES =
    \\FORMAT RULES (checked by validate_and_test_unit):
    \\1) Organize content into :::step{id="..." title="..." minutes="..."} ... :::endstep blocks that follow the book's own section order.
    \\2) Render every multi-column table as a GitHub-Flavored Markdown pipe table; wrap code-like cells in backticks.
    \\3) Keep each code listing in ONE fenced block tagged with the course language (course.json "language"), with its original indentation.
    \\4) Render book callouts as > [!NOTE] / > [!WARNING] / > [!TIP].
    \\5) Add :::diagram blocks only when a picture genuinely clarifies a mental model; prefer vertical `flowchart TD`.
    \\6) Give every step at least one interactive checkpoint (:::check, :::exercise, or a :::plugin block), placed AFTER everything it relies on has been taught.
    \\7) Exercises use only concepts in the ledger or taught earlier in this chapter.
    \\BLOCK SYNTAX (exact; every block ends with a line containing only :::):
    \\:::check{id="c-unique" kind="concept-mcq"}            kind: concept-mcq | predict-output | spot-bug
    \\{"prompt":"...","options":["A","B","C"],"correct_index":0,"explanation":"..."}
    \\:::
    \\  (predict-output / spot-bug: add "code" and "language", and "expected_answer" instead of options when free-text)
    \\:::diagram{type="mermaid" caption="..." reason="why this picture helps"}
    \\flowchart TD
    \\  A --> B
    \\:::
    \\:::exercise{id="ex-id" difficulty="easy|medium|challenging" path="exercises/ex-id"}
    \\:::
    \\:::plugin:<plugin-id>:<block-type>{id="..." difficulty="..."}
    \\{ JSON object with the block's required_fields }
    \\:::
;

pub const VERBATIM_RULES =
    \\WRITING STYLE: VERBATIM & UNCOMPRESSED (default).
    \\The book is the source of truth. Transfer the author's words 1:1 into the steps: every paragraph, sentence, example, code listing, table, callout, and end-of-chapter exercise, in the book's order.
    \\- NEVER compress, condense, abridge, summarize, paraphrase, or reorder the author's prose.
    \\- Only clean extraction artifacts: page headers/footers, page numbers, form feeds, soft hyphens, and hard line breaks inside paragraphs.
    \\- Interactive blocks (checks, labs, diagrams, plugin blocks) are ADDED between the book's paragraphs; they never replace book text.
;

pub const Style = struct {
    mode: []const u8,
    /// Empty for the verbatim default.
    plugin_id: []const u8 = "",
    plugin_name: []const u8 = "",
    /// Full instructions for the agent (style rules; FORMAT_RULES are sent separately).
    instructions: []const u8,
};

/// Borrowed slices: valid while `reg` is alive.
pub fn resolve(reg: plugin_registry.PluginRegistry, enabled_plugins: []const []const u8) Style {
    if (reg.findStyleOverride(enabled_plugins)) |p| {
        return .{
            .mode = OVERRIDE_MODE,
            .plugin_id = p.id,
            .plugin_name = p.name,
            .instructions = p.authoring_prompt orelse VERBATIM_RULES,
        };
    }
    return .{ .mode = VERBATIM_MODE, .instructions = VERBATIM_RULES };
}

pub fn writeJson(s: Style, w: *std.Io.Writer) !void {
    return writeJsonOpts(s, w, true);
}

pub fn writeJsonOpts(s: Style, w: *std.Io.Writer, include_instructions: bool) !void {
    const json_util = @import("../../core/json_util.zig");
    try w.writeAll("{\"mode\":");
    try json_util.writeJsonString(w, s.mode);
    try w.writeAll(",\"plugin_id\":");
    try json_util.writeJsonString(w, s.plugin_id);
    try w.writeAll(",\"plugin_name\":");
    try json_util.writeJsonString(w, if (s.plugin_name.len > 0) s.plugin_name else "Book's words (verbatim)");
    if (include_instructions) {
        try w.writeAll(",\"instructions\":");
        try json_util.writeJsonString(w, s.instructions);
    }
    try w.writeByte('}');
}
