const std = @import("std");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");

pub const CourseSummary = struct {
    id: []const u8,
    title: []const u8,
    subtitle: []const u8 = "",
    short_title: []const u8 = "",
    description: []const u8,
    author: []const u8 = "",
    language: []const u8 = "",
    version: []const u8 = "0.1.0",
    chapter_count: usize = 0,
    plugins: []const []const u8 = &.{},
    runner_profiles: []const []const u8 = &.{},

    pub fn deinit(self: *CourseSummary, gpa: Allocator) void {
        gpa.free(self.id);
        gpa.free(self.title);
        gpa.free(self.subtitle);
        gpa.free(self.short_title);
        gpa.free(self.description);
        gpa.free(self.author);
        gpa.free(self.language);
        gpa.free(self.version);
        for (self.plugins) |p| gpa.free(p);
        gpa.free(self.plugins);
        for (self.runner_profiles) |r| gpa.free(r);
        gpa.free(self.runner_profiles);
    }

    pub fn writeJson(self: CourseSummary, w: *std.Io.Writer) !void {
        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, self.id);
        try w.writeAll(",\"title\":");
        try json_util.writeJsonString(w, self.title);
        try w.writeAll(",\"subtitle\":");
        try json_util.writeJsonString(w, self.subtitle);
        try w.writeAll(",\"short_title\":");
        try json_util.writeJsonString(w, self.short_title);
        try w.writeAll(",\"description\":");
        try json_util.writeJsonString(w, self.description);
        try w.writeAll(",\"author\":");
        try json_util.writeJsonString(w, self.author);
        try w.writeAll(",\"language\":");
        try json_util.writeJsonString(w, self.language);
        try w.writeAll(",\"version\":");
        try json_util.writeJsonString(w, self.version);
        try w.print(",\"chapter_count\":{d},\"plugins\":[", .{self.chapter_count});
        for (self.plugins, 0..) |p, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, p);
        }
        try w.writeAll("],\"runner_profiles\":[");
        for (self.runner_profiles, 0..) |rp, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, rp);
        }
        try w.writeAll("]}");
    }
};

pub const ChapterSummary = struct {
    id: []const u8,
    number: usize,
    title: []const u8,
    part: []const u8 = "",
    summary: []const u8 = "",
    estimated_minutes: usize = 15,
    step_count: usize = 0,
    exercise_count: usize = 0,

    pub fn deinit(self: *ChapterSummary, gpa: Allocator) void {
        gpa.free(self.id);
        gpa.free(self.title);
        gpa.free(self.part);
        gpa.free(self.summary);
    }

    pub fn writeJson(self: ChapterSummary, w: *std.Io.Writer) !void {
        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, self.id);
        try w.print(",\"number\":{d},\"title\":", .{self.number});
        try json_util.writeJsonString(w, self.title);
        try w.writeAll(",\"part\":");
        try json_util.writeJsonString(w, self.part);
        try w.writeAll(",\"summary\":");
        try json_util.writeJsonString(w, self.summary);
        try w.print(",\"estimated_minutes\":{d},\"step_count\":{d},\"exercise_count\":{d}}}", .{
            self.estimated_minutes,
            self.step_count,
            self.exercise_count,
        });
    }
};

pub const DiagramBlock = struct {
    diagram_type: []const u8, // mermaid | svg
    caption: []const u8,
    reason: []const u8,
    content: []const u8,

    pub fn deinit(self: *DiagramBlock, gpa: Allocator) void {
        gpa.free(self.diagram_type);
        gpa.free(self.caption);
        gpa.free(self.reason);
        gpa.free(self.content);
    }
};

pub const CheckBlock = struct {
    id: []const u8,
    check_kind: []const u8, // predict-output | spot-bug | concept-mcq
    prompt: []const u8,
    code: []const u8 = "",
    language: []const u8 = "",
    options: []const []const u8 = &.{},
    correct_index: ?i64 = null,
    expected_answer: []const u8 = "",
    explanation: []const u8 = "",

    pub fn deinit(self: *CheckBlock, gpa: Allocator) void {
        gpa.free(self.id);
        gpa.free(self.check_kind);
        gpa.free(self.prompt);
        gpa.free(self.code);
        gpa.free(self.language);
        for (self.options) |o| gpa.free(o);
        gpa.free(self.options);
        gpa.free(self.expected_answer);
        gpa.free(self.explanation);
    }
};

pub const ExerciseRefBlock = struct {
    id: []const u8,
    difficulty: []const u8,
    path: []const u8,

    pub fn deinit(self: *ExerciseRefBlock, gpa: Allocator) void {
        gpa.free(self.id);
        gpa.free(self.difficulty);
        gpa.free(self.path);
    }
};

pub const PluginBlock = struct {
    plugin_id: []const u8,
    block_type: []const u8,
    id: []const u8,
    difficulty: []const u8 = "",
    payload_json: []const u8,

    pub fn deinit(self: *PluginBlock, gpa: Allocator) void {
        gpa.free(self.plugin_id);
        gpa.free(self.block_type);
        gpa.free(self.id);
        gpa.free(self.difficulty);
        gpa.free(self.payload_json);
    }
};

pub const LessonBlock = union(enum) {
    markdown: []const u8,
    diagram: DiagramBlock,
    check: CheckBlock,
    exercise: ExerciseRefBlock,
    plugin: PluginBlock,

    pub fn deinit(self: *LessonBlock, gpa: Allocator) void {
        switch (self.*) {
            .markdown => |m| gpa.free(m),
            .diagram => |*d| d.deinit(gpa),
            .check => |*c| c.deinit(gpa),
            .exercise => |*e| e.deinit(gpa),
            .plugin => |*p| p.deinit(gpa),
        }
    }

    pub fn writeJson(self: LessonBlock, w: *std.Io.Writer) !void {
        switch (self) {
            .markdown => |m| {
                try w.writeAll("{\"kind\":\"markdown\",\"markdown\":");
                try json_util.writeJsonString(w, m);
                try w.writeByte('}');
            },
            .diagram => |d| {
                try w.writeAll("{\"kind\":\"diagram\",\"diagram\":{\"diagram_type\":");
                try json_util.writeJsonString(w, d.diagram_type);
                try w.writeAll(",\"caption\":");
                try json_util.writeJsonString(w, d.caption);
                try w.writeAll(",\"reason\":");
                try json_util.writeJsonString(w, d.reason);
                try w.writeAll(",\"content\":");
                try json_util.writeJsonString(w, d.content);
                try w.writeAll("}}");
            },
            .check => |c| {
                try w.writeAll("{\"kind\":\"check\",\"check\":{\"id\":");
                try json_util.writeJsonString(w, c.id);
                try w.writeAll(",\"check_kind\":");
                try json_util.writeJsonString(w, c.check_kind);
                try w.writeAll(",\"prompt\":");
                try json_util.writeJsonString(w, c.prompt);
                if (c.code.len > 0) {
                    try w.writeAll(",\"code\":");
                    try json_util.writeJsonString(w, c.code);
                }
                if (c.language.len > 0) {
                    try w.writeAll(",\"language\":");
                    try json_util.writeJsonString(w, c.language);
                }
                if (c.options.len > 0) {
                    try w.writeAll(",\"options\":[");
                    for (c.options, 0..) |opt, i| {
                        if (i > 0) try w.writeByte(',');
                        try json_util.writeJsonString(w, opt);
                    }
                    try w.writeByte(']');
                }
                if (c.correct_index) |idx| {
                    try w.print(",\"correct_index\":{d}", .{idx});
                }
                if (c.expected_answer.len > 0) {
                    try w.writeAll(",\"expected_answer\":");
                    try json_util.writeJsonString(w, c.expected_answer);
                }
                try w.writeAll(",\"explanation\":");
                try json_util.writeJsonString(w, c.explanation);
                try w.writeAll("}}");
            },
            .exercise => |e| {
                try w.writeAll("{\"kind\":\"exercise\",\"exercise_ref\":{\"id\":");
                try json_util.writeJsonString(w, e.id);
                try w.writeAll(",\"difficulty\":");
                try json_util.writeJsonString(w, e.difficulty);
                try w.writeAll(",\"path\":");
                try json_util.writeJsonString(w, e.path);
                try w.writeAll("}}");
            },
            .plugin => |p| {
                try w.writeAll("{\"kind\":\"plugin\",\"plugin_block\":{\"plugin_id\":");
                try json_util.writeJsonString(w, p.plugin_id);
                try w.writeAll(",\"block_type\":");
                try json_util.writeJsonString(w, p.block_type);
                try w.writeAll(",\"id\":");
                try json_util.writeJsonString(w, p.id);
                if (p.difficulty.len > 0) {
                    try w.writeAll(",\"difficulty\":");
                    try json_util.writeJsonString(w, p.difficulty);
                }
                try w.writeAll(",\"payload\":");
                try w.writeAll(p.payload_json);
                try w.writeAll("}}");
            },
        }
    }
};

pub const LessonStep = struct {
    id: []const u8,
    title: []const u8,
    minutes: usize = 3,
    blocks: []LessonBlock,

    pub fn deinit(self: *LessonStep, gpa: Allocator) void {
        gpa.free(self.id);
        gpa.free(self.title);
        for (self.blocks) |*b| b.deinit(gpa);
        gpa.free(self.blocks);
    }

    pub fn writeJson(self: LessonStep, w: *std.Io.Writer) !void {
        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, self.id);
        try w.writeAll(",\"title\":");
        try json_util.writeJsonString(w, self.title);
        try w.print(",\"minutes\":{d},\"blocks\":[", .{self.minutes});
        for (self.blocks, 0..) |blk, i| {
            if (i > 0) try w.writeByte(',');
            try blk.writeJson(w);
        }
        try w.writeAll("]}");
    }
};

pub const ExerciseManifest = struct {
    id: []const u8,
    title: []const u8,
    difficulty: []const u8,
    runner: []const u8,
    default_profile: []const u8 = "default",
    profiles: []const []const u8 = &.{},
    description: []const u8 = "",
    concepts: []const []const u8 = &.{},
    hints: []const []const u8 = &.{},
    starter_files: []const []const u8 = &.{},
    raw_json: []const u8,

    pub fn deinit(self: *ExerciseManifest, gpa: Allocator) void {
        gpa.free(self.id);
        gpa.free(self.title);
        gpa.free(self.difficulty);
        gpa.free(self.runner);
        gpa.free(self.default_profile);
        for (self.profiles) |p| gpa.free(p);
        gpa.free(self.profiles);
        gpa.free(self.description);
        for (self.concepts) |c| gpa.free(c);
        gpa.free(self.concepts);
        for (self.hints) |h| gpa.free(h);
        gpa.free(self.hints);
        for (self.starter_files) |f| gpa.free(f);
        gpa.free(self.starter_files);
        gpa.free(self.raw_json);
    }

    pub fn writeJson(self: ExerciseManifest, w: *std.Io.Writer) !void {
        try w.writeAll("{\"id\":");
        try json_util.writeJsonString(w, self.id);
        try w.writeAll(",\"title\":");
        try json_util.writeJsonString(w, self.title);
        try w.writeAll(",\"difficulty\":");
        try json_util.writeJsonString(w, self.difficulty);
        try w.writeAll(",\"runner\":");
        try json_util.writeJsonString(w, self.runner);
        try w.writeAll(",\"default_profile\":");
        try json_util.writeJsonString(w, self.default_profile);
        try w.writeAll(",\"profiles\":[");
        for (self.profiles, 0..) |p, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, p);
        }
        try w.writeAll("],\"description\":");
        try json_util.writeJsonString(w, self.description);
        try w.writeAll(",\"concepts\":[");
        for (self.concepts, 0..) |c, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, c);
        }
        try w.writeAll("],\"hints\":[");
        for (self.hints, 0..) |h, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, h);
        }
        try w.writeAll("],\"starter_files\":[");
        for (self.starter_files, 0..) |f, i| {
            if (i > 0) try w.writeByte(',');
            try json_util.writeJsonString(w, f);
        }
        try w.writeAll("]}");
    }
};
