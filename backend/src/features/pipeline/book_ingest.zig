const std = @import("std");
const Allocator = std.mem.Allocator;
const json_util = @import("../../core/json_util.zig");
const process_runner = @import("../../core/process_runner.zig");

pub const SliceEntry = struct {
    slice_id: []const u8,
    chapter_id: []const u8,
    chapter_title: []const u8,
    section_title: []const u8,
    part_title: []const u8,
    start_page: usize,
    end_page: usize,
    word_count: usize,
    file_path: []const u8,

    pub fn deinit(self: *SliceEntry, gpa: Allocator) void {
        gpa.free(self.slice_id);
        gpa.free(self.chapter_id);
        gpa.free(self.chapter_title);
        gpa.free(self.section_title);
        gpa.free(self.part_title);
        gpa.free(self.file_path);
    }

    pub fn writeJson(self: SliceEntry, w: *std.Io.Writer) !void {
        try w.writeAll("{\"slice_id\":");
        try json_util.writeJsonString(w, self.slice_id);
        try w.writeAll(",\"chapter_id\":");
        try json_util.writeJsonString(w, self.chapter_id);
        try w.writeAll(",\"chapter_title\":");
        try json_util.writeJsonString(w, self.chapter_title);
        try w.writeAll(",\"section_title\":");
        try json_util.writeJsonString(w, self.section_title);
        try w.writeAll(",\"part_title\":");
        try json_util.writeJsonString(w, self.part_title);
        try w.print(",\"start_page\":{d},\"end_page\":{d},\"word_count\":{d},\"file_path\":", .{
            self.start_page,
            self.end_page,
            self.word_count,
        });
        try json_util.writeJsonString(w, self.file_path);
        try w.writeByte('}');
    }
};

pub const BookIndex = struct {
    book_id: []const u8,
    title: []const u8,
    source_path: []const u8,
    total_pages: usize,
    slices: []SliceEntry,

    pub fn deinit(self: *BookIndex, gpa: Allocator) void {
        gpa.free(self.book_id);
        gpa.free(self.title);
        gpa.free(self.source_path);
        for (self.slices) |*s| s.deinit(gpa);
        gpa.free(self.slices);
    }

    pub fn writeJson(self: BookIndex, w: *std.Io.Writer) !void {
        try w.writeAll("{\"book_id\":");
        try json_util.writeJsonString(w, self.book_id);
        try w.writeAll(",\"title\":");
        try json_util.writeJsonString(w, self.title);
        try w.writeAll(",\"source_path\":");
        try json_util.writeJsonString(w, self.source_path);
        try w.print(",\"total_pages\":{d},\"slices\":[", .{self.total_pages});
        for (self.slices, 0..) |s, i| {
            if (i > 0) try w.writeByte(',');
            try s.writeJson(w);
        }
        try w.writeAll("]}");
    }
};

const RawChapterNode = struct {
    part_title: []const u8,
    title: []const u8,
    start_page: usize,
    end_page: usize,
    kids: []const std.json.Value,
};

pub fn ingestBook(
    gpa: Allocator,
    io: std.Io,
    sources_dir: []const u8,
    source_path: []const u8,
    book_id: []const u8,
    max_pages_per_slice: usize,
) !BookIndex {
    const cap_pages = @max(@as(usize, 2), max_pages_per_slice);
    const out_dir = try std.fs.path.join(gpa, &.{ sources_dir, book_id });
    defer gpa.free(out_dir);
    try std.Io.Dir.cwd().createDirPath(io, out_dir);

    var index = if (std.mem.endsWith(u8, source_path, ".md") or std.mem.endsWith(u8, source_path, ".markdown"))
        try ingestMarkdown(gpa, io, out_dir, source_path, book_id)
    else
        try ingestPdf(gpa, io, out_dir, source_path, book_id, cap_pages);
    errdefer index.deinit(gpa);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try index.writeJson(&aw.writer);

    const index_path = try std.fs.path.join(gpa, &.{ out_dir, "book_index.json" });
    defer gpa.free(index_path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = index_path, .data = aw.writer.buffered() });

    return index;
}

pub fn loadBookIndex(gpa: Allocator, io: std.Io, sources_dir: []const u8, book_id: []const u8) !BookIndex {
    const index_path = try std.fs.path.join(gpa, &.{ sources_dir, book_id, "book_index.json" });
    defer gpa.free(index_path);

    const raw = std.Io.Dir.cwd().readFileAlloc(io, index_path, gpa, .limited(16 * 1024 * 1024)) catch return error.BookIndexNotFound;
    defer gpa.free(raw);

    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, raw, .{});
    defer parsed.deinit();
    const root = parsed.value;
    if (root != .object) return error.InvalidBookIndex;

    const title = json_util.getObjString(root, "title") orelse book_id;
    const src = json_util.getObjString(root, "source_path") orelse "";
    const total_pages: usize = @intCast(@max(0, json_util.getObjInt(root, "total_pages") orelse 0));

    var slices: std.ArrayList(SliceEntry) = .empty;
    errdefer {
        for (slices.items) |*s| s.deinit(gpa);
        slices.deinit(gpa);
    }

    if (json_util.getObjArray(root, "slices")) |arr| {
        for (arr) |item| {
            if (item != .object) continue;
            try slices.append(gpa, .{
                .slice_id = try gpa.dupe(u8, json_util.getObjString(item, "slice_id") orelse ""),
                .chapter_id = try gpa.dupe(u8, json_util.getObjString(item, "chapter_id") orelse ""),
                .chapter_title = try gpa.dupe(u8, json_util.getObjString(item, "chapter_title") orelse ""),
                .section_title = try gpa.dupe(u8, json_util.getObjString(item, "section_title") orelse ""),
                .part_title = try gpa.dupe(u8, json_util.getObjString(item, "part_title") orelse ""),
                .start_page = @intCast(@max(0, json_util.getObjInt(item, "start_page") orelse 0)),
                .end_page = @intCast(@max(0, json_util.getObjInt(item, "end_page") orelse 0)),
                .word_count = @intCast(@max(0, json_util.getObjInt(item, "word_count") orelse 0)),
                .file_path = try gpa.dupe(u8, json_util.getObjString(item, "file_path") orelse ""),
            });
        }
    }

    return .{
        .book_id = try gpa.dupe(u8, book_id),
        .title = try gpa.dupe(u8, title),
        .source_path = try gpa.dupe(u8, src),
        .total_pages = total_pages,
        .slices = try slices.toOwnedSlice(gpa),
    };
}

pub fn listIngestedBooksJsonAlloc(gpa: Allocator, io: std.Io, sources_dir: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"books\":[");

    var dir = std.Io.Dir.cwd().openDir(io, sources_dir, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => {
            try w.writeAll("]}");
            return aw.toOwnedSlice();
        },
        else => return err,
    };
    defer dir.close(io);

    var ids: std.ArrayList([]const u8) = .empty;
    defer {
        for (ids.items) |id| gpa.free(id);
        ids.deinit(gpa);
    }

    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory) continue;
        try ids.append(gpa, try gpa.dupe(u8, entry.name));
    }

    std.mem.sort([]const u8, ids.items, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lessThan);

    var count: usize = 0;
    for (ids.items) |book_id| {
        var idx = loadBookIndex(gpa, io, sources_dir, book_id) catch continue;
        defer idx.deinit(gpa);

        if (count > 0) try w.writeByte(',');
        count += 1;

        try w.writeAll("{\"book_id\":");
        try json_util.writeJsonString(w, idx.book_id);
        try w.writeAll(",\"title\":");
        try json_util.writeJsonString(w, idx.title);
        try w.writeAll(",\"source_path\":");
        try json_util.writeJsonString(w, idx.source_path);
        try w.print(",\"total_pages\":{d},\"slice_count\":{d},\"chapters\":[", .{ idx.total_pages, idx.slices.len });

        var seen_chapters: std.ArrayList([]const u8) = .empty;
        defer seen_chapters.deinit(gpa);
        var ch_count: usize = 0;
        for (idx.slices) |sl| {
            var exists = false;
            for (seen_chapters.items) |sc| {
                if (std.mem.eql(u8, sc, sl.chapter_id)) {
                    exists = true;
                    break;
                }
            }
            if (!exists) {
                try seen_chapters.append(gpa, sl.chapter_id);
                if (ch_count > 0) try w.writeByte(',');
                ch_count += 1;
                try w.writeAll("{\"chapter_id\":");
                try json_util.writeJsonString(w, sl.chapter_id);
                try w.writeAll(",\"chapter_title\":");
                try json_util.writeJsonString(w, sl.chapter_title);
                try w.writeByte('}');
            }
        }
        try w.writeAll("]}");
    }

    try w.writeAll("]}");
    return aw.toOwnedSlice();
}

fn ingestPdf(
    gpa: Allocator,
    io: std.Io,
    out_dir: []const u8,
    pdf_path: []const u8,
    book_id: []const u8,
    max_pages_per_slice: usize,
) !BookIndex {
    var pages_out = try process_runner.runCapture(gpa, io, &.{ "qpdf", "--show-npages", pdf_path }, null, 30_000, 64 * 1024);
    defer pages_out.deinit(gpa);
    if (pages_out.exit_code != 0) return error.QpdfFailed;

    const total_pages = std.fmt.parseInt(usize, std.mem.trim(u8, pages_out.stdout, " \r\n\t"), 10) catch return error.QpdfInvalidPageCount;

    var outline_out = try process_runner.runCapture(gpa, io, &.{ "qpdf", "--json=2", "--json-key=outlines", pdf_path }, null, 60_000, 16 * 1024 * 1024);
    defer outline_out.deinit(gpa);
    if (outline_out.exit_code != 0) return error.QpdfOutlineFailed;

    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, outline_out.stdout, .{});
    defer parsed.deinit();

    var chapters: std.ArrayList(RawChapterNode) = .empty;
    defer chapters.deinit(gpa);

    if (json_util.getObjArray(parsed.value, "outlines")) |outlines| {
        for (outlines) |node| {
            if (node != .object) continue;
            const title = json_util.getObjString(node, "title") orelse continue;
            const page_i = json_util.getObjInt(node, "destpageposfrom1") orelse 1;
            const page: usize = @intCast(@max(1, page_i));
            const kids = json_util.getObjArray(node, "kids") orelse &.{};

            if (startsWithCaseInsensitive(title, "PART ") and kids.len > 0) {
                for (kids) |kid| {
                    if (kid != .object) continue;
                    const ktitle = json_util.getObjString(kid, "title") orelse continue;
                    const kpage_i = json_util.getObjInt(kid, "destpageposfrom1") orelse @as(i64, @intCast(page));
                    const kpage: usize = @intCast(@max(1, kpage_i));
                    const kkids = json_util.getObjArray(kid, "kids") orelse &.{};
                    try chapters.append(gpa, .{
                        .part_title = title,
                        .title = ktitle,
                        .start_page = kpage,
                        .end_page = total_pages,
                        .kids = kkids,
                    });
                }
            } else if (startsWithCaseInsensitive(title, "CHAPTER ") or startsWithCaseInsensitive(title, "APPENDIX ") or kids.len > 0) {
                try chapters.append(gpa, .{
                    .part_title = "",
                    .title = title,
                    .start_page = page,
                    .end_page = total_pages,
                    .kids = kids,
                });
            }
        }
    }

    // Compute end_page for each chapter based on next chapter start
    if (chapters.items.len > 0) {
        var i: usize = 0;
        while (i + 1 < chapters.items.len) : (i += 1) {
            const next_start = chapters.items[i + 1].start_page;
            if (next_start > chapters.items[i].start_page) {
                chapters.items[i].end_page = next_start - 1;
            } else {
                chapters.items[i].end_page = chapters.items[i].start_page;
            }
        }
    } else {
        // Fallback: no usable outlines -> fixed page windows
        try chapters.append(gpa, .{
            .part_title = "",
            .title = "Chapter 1: Full Document",
            .start_page = 1,
            .end_page = total_pages,
            .kids = &.{},
        });
    }

    var slices: std.ArrayList(SliceEntry) = .empty;
    errdefer {
        for (slices.items) |*s| s.deinit(gpa);
        slices.deinit(gpa);
    }

    const slices_root = try std.fs.path.join(gpa, &.{ out_dir, "slices" });
    defer gpa.free(slices_root);
    try std.Io.Dir.cwd().createDirPath(io, slices_root);

    var used_chap_ids = std.StringHashMap(usize).init(gpa);
    defer {
        var kit = used_chap_ids.keyIterator();
        while (kit.next()) |k| gpa.free(k.*);
        used_chap_ids.deinit();
    }

    for (chapters.items, 0..) |ch, ch_idx| {
        const base_slug = try makeChapterSlug(gpa, ch.title, ch_idx + 1);
        defer gpa.free(base_slug);

        const count = used_chap_ids.get(base_slug) orelse 0;
        const ch_id = if (count == 0)
            try gpa.dupe(u8, base_slug)
        else
            try std.fmt.allocPrint(gpa, "{s}-{d}", .{ base_slug, count + 1 });
        if (count == 0) {
            try used_chap_ids.put(try gpa.dupe(u8, base_slug), 1);
        } else {
            try used_chap_ids.put(try gpa.dupe(u8, base_slug), count + 1);
        }
        defer gpa.free(ch_id);

        const ch_dir = try std.fs.path.join(gpa, &.{ slices_root, ch_id });
        defer gpa.free(ch_dir);
        try std.Io.Dir.cwd().createDirPath(io, ch_dir);

        // Build section windows from kids or fixed page blocks
        var sec_ranges: std.ArrayList(struct { title: []const u8, start: usize, end: usize }) = .empty;
        defer sec_ranges.deinit(gpa);

        if (ch.kids.len > 0) {
            for (ch.kids) |kid| {
                if (kid != .object) continue;
                const ktitle = json_util.getObjString(kid, "title") orelse "Section";
                const kpage_i = json_util.getObjInt(kid, "destpageposfrom1") orelse @as(i64, @intCast(ch.start_page));
                const kpage: usize = std.math.clamp(@as(usize, @intCast(@max(1, kpage_i))), ch.start_page, ch.end_page);
                if (sec_ranges.items.len > 0) {
                    const prev = &sec_ranges.items[sec_ranges.items.len - 1];
                    if (kpage > prev.start) {
                        prev.end = kpage - 1;
                    } else {
                        prev.end = prev.start;
                    }
                }
                try sec_ranges.append(gpa, .{ .title = ktitle, .start = kpage, .end = ch.end_page });
            }
            if (sec_ranges.items.len > 0) {
                sec_ranges.items[sec_ranges.items.len - 1].end = ch.end_page;
            }
        }
        if (sec_ranges.items.len == 0) {
            try sec_ranges.append(gpa, .{ .title = ch.title, .start = ch.start_page, .end = ch.end_page });
        }

        // Merge tiny consecutive sections (<2 pages) or split huge sections (>max_pages_per_slice)
        var slice_idx: usize = 0;
        var r_i: usize = 0;
        while (r_i < sec_ranges.items.len) {
            const cur_start = sec_ranges.items[r_i].start;
            const cur_title = sec_ranges.items[r_i].title;
            var cur_end = sec_ranges.items[r_i].end;

            // Merge small adjacent sections under max_pages_per_slice
            while (r_i + 1 < sec_ranges.items.len and (sec_ranges.items[r_i + 1].end - cur_start + 1) <= max_pages_per_slice and (cur_end - cur_start + 1) < 3) {
                r_i += 1;
                cur_end = sec_ranges.items[r_i].end;
            }

            // Split oversized section into chunks of max_pages_per_slice
            var p = cur_start;
            var part_num: usize = 1;
            const total_parts = ((cur_end - cur_start) / max_pages_per_slice) + 1;
            while (p <= cur_end) {
                slice_idx += 1;
                const chunk_end = @min(cur_end, p + max_pages_per_slice - 1);
                const slice_id = try std.fmt.allocPrint(gpa, "{s}-s{d:0>2}", .{ ch_id, slice_idx });
                const sec_label = if (total_parts > 1)
                    try std.fmt.allocPrint(gpa, "{s} (Part {d}/{d})", .{ cur_title, part_num, total_parts })
                else
                    try gpa.dupe(u8, cur_title);

                const rel_file = try std.fmt.allocPrint(gpa, "slices/{s}/{s}.txt", .{ ch_id, slice_id });
                const abs_file = try std.fs.path.join(gpa, &.{ out_dir, rel_file });
                defer gpa.free(abs_file);

                const text = try extractPdfPages(gpa, io, pdf_path, p, chunk_end);
                defer gpa.free(text);
                try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = abs_file, .data = text });

                try slices.append(gpa, .{
                    .slice_id = slice_id,
                    .chapter_id = try gpa.dupe(u8, ch_id),
                    .chapter_title = try gpa.dupe(u8, ch.title),
                    .section_title = sec_label,
                    .part_title = try gpa.dupe(u8, ch.part_title),
                    .start_page = p,
                    .end_page = chunk_end,
                    .word_count = countWords(text),
                    .file_path = rel_file,
                });

                p = chunk_end + 1;
                part_num += 1;
            }
            r_i += 1;
        }
    }

    const base_name = std.fs.path.basename(pdf_path);
    return .{
        .book_id = try gpa.dupe(u8, book_id),
        .title = try gpa.dupe(u8, base_name),
        .source_path = try gpa.dupe(u8, pdf_path),
        .total_pages = total_pages,
        .slices = try slices.toOwnedSlice(gpa),
    };
}

fn extractPdfPages(gpa: Allocator, io: std.Io, pdf_path: []const u8, start_page: usize, end_page: usize) ![]u8 {
    var f_buf: [24]u8 = undefined;
    var l_buf: [24]u8 = undefined;
    const f_str = try std.fmt.bufPrint(&f_buf, "{d}", .{start_page});
    const l_str = try std.fmt.bufPrint(&l_buf, "{d}", .{end_page});

    const out = try process_runner.runCapture(gpa, io, &.{ "pdftotext", "-layout", "-f", f_str, "-l", l_str, pdf_path, "-" }, null, 30_000, 8 * 1024 * 1024);
    defer gpa.free(out.stderr);
    if (out.exit_code != 0) {
        gpa.free(out.stdout);
        return error.PdftotextFailed;
    }
    return out.stdout;
}

/// Markdown books: `# Heading` starts a chapter, `## Heading` starts a section within it.
/// A file with no `#` headings becomes one chapter named after the file.
fn ingestMarkdown(
    gpa: Allocator,
    io: std.Io,
    out_dir: []const u8,
    md_path: []const u8,
    book_id: []const u8,
) !BookIndex {
    const raw = try std.Io.Dir.cwd().readFileAlloc(io, md_path, gpa, .limited(32 * 1024 * 1024));
    defer gpa.free(raw);

    var slices: std.ArrayList(SliceEntry) = .empty;
    errdefer {
        for (slices.items) |*s| s.deinit(gpa);
        slices.deinit(gpa);
    }

    const base = std.fs.path.basename(md_path);
    const stem = if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| base[0..dot] else base;

    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    var chapter_title: []const u8 = stem;
    var section_title: []const u8 = stem;
    var chapter_id: []u8 = try makeChapterSlug(gpa, stem, 1);
    defer gpa.free(chapter_id);
    var chapter_num: usize = 0;
    var section_idx: usize = 0;
    var total: usize = 0;

    const Flush = struct {
        fn run(
            g: Allocator,
            i: std.Io,
            od: []const u8,
            list: *std.ArrayList(SliceEntry),
            text: []const u8,
            ch_id: []const u8,
            ch_title: []const u8,
            sec_title: []const u8,
            sec_idx: *usize,
            tot: *usize,
        ) !void {
            if (std.mem.trim(u8, text, " \r\n\t").len == 0) return;
            sec_idx.* += 1;
            tot.* += 1;
            const sid = try std.fmt.allocPrint(g, "{s}-s{d:0>2}", .{ ch_id, sec_idx.* });
            errdefer g.free(sid);
            const rel = try std.fmt.allocPrint(g, "slices/{s}/{s}.txt", .{ ch_id, sid });
            errdefer g.free(rel);
            const dir = try std.fs.path.join(g, &.{ od, "slices", ch_id });
            defer g.free(dir);
            try std.Io.Dir.cwd().createDirPath(i, dir);
            const abs = try std.fs.path.join(g, &.{ od, rel });
            defer g.free(abs);
            try std.Io.Dir.cwd().writeFile(i, .{ .sub_path = abs, .data = text });
            try list.append(g, .{
                .slice_id = sid,
                .chapter_id = try g.dupe(u8, ch_id),
                .chapter_title = try g.dupe(u8, ch_title),
                .section_title = try g.dupe(u8, sec_title),
                .part_title = try g.dupe(u8, ""),
                .start_page = tot.*,
                .end_page = tot.*,
                .word_count = countWords(text),
                .file_path = rel,
            });
        }
    };

    var in_fence = false;
    var line_it = std.mem.splitScalar(u8, raw, '\n');
    while (line_it.next()) |line| {
        const t = std.mem.trimEnd(u8, line, "\r");
        if (std.mem.startsWith(u8, std.mem.trimStart(u8, t, " "), "```")) in_fence = !in_fence;
        const is_h1 = !in_fence and std.mem.startsWith(u8, t, "# ");
        const is_h2 = !in_fence and std.mem.startsWith(u8, t, "## ");
        if (is_h1 or is_h2) {
            try Flush.run(gpa, io, out_dir, &slices, buf.items, chapter_id, chapter_title, section_title, &section_idx, &total);
            buf.clearRetainingCapacity();
            const heading = std.mem.trim(u8, std.mem.trimStart(u8, t, "# "), " ");
            if (is_h1) {
                chapter_num += 1;
                gpa.free(chapter_id);
                chapter_id = try makeChapterSlug(gpa, heading, chapter_num);
                chapter_title = heading;
                section_idx = 0;
            }
            section_title = heading;
        }
        try buf.appendSlice(gpa, t);
        try buf.append(gpa, '\n');
    }
    try Flush.run(gpa, io, out_dir, &slices, buf.items, chapter_id, chapter_title, section_title, &section_idx, &total);

    return .{
        .book_id = try gpa.dupe(u8, book_id),
        .title = try gpa.dupe(u8, base),
        .source_path = try gpa.dupe(u8, md_path),
        .total_pages = total,
        .slices = try slices.toOwnedSlice(gpa),
    };
}

/// Builds a stable, URL-safe chapter id such as `03-composite-types` from titles like
/// "Chapter 3. Composite Types", "CHAPTER 12: Foo", "Appendix A - Bar" or "Preface".
/// Words are never cut in half; ids stay within ~48 characters.
fn makeChapterSlug(gpa: Allocator, title_raw: []const u8, fallback_num: usize) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;
    const title = std.mem.trim(u8, title_raw, " \t\r\n");

    var rest = title;
    var prefixed = false;
    inline for (.{ "CHAPTER ", "APPENDIX " }, 0..) |kw, kw_i| {
        if (!prefixed and startsWithCaseInsensitive(title, kw)) {
            const after = std.mem.trimStart(u8, title[kw.len..], " ");
            var end: usize = 0;
            while (end < after.len and std.ascii.isAlphanumeric(after[end])) end += 1;
            if (end > 0 and end <= 4) {
                const tok = after[0..end];
                const is_num = std.ascii.isDigit(tok[0]);
                if (kw_i == 0 and is_num) {
                    const n = std.fmt.parseInt(usize, tok, 10) catch fallback_num;
                    try w.print("{d:0>2}-", .{n});
                } else {
                    try w.writeAll("app-");
                    for (tok) |c| try w.writeByte(std.ascii.toLower(c));
                    try w.writeByte('-');
                }
                rest = std.mem.trimStart(u8, after[end..], " .:-\u{2013}\u{2014}\t");
                prefixed = true;
            }
        }
    }
    if (!prefixed) try w.print("{d:0>2}-", .{fallback_num});

    // Slugify the remaining words, stopping at a word boundary.
    const max_words_len: usize = 44;
    var words_len: usize = 0;
    var words = std.mem.tokenizeAny(u8, rest, " \t\r\n");
    var first = true;
    outer: while (words.next()) |word| {
        var buf: [64]u8 = undefined;
        var n: usize = 0;
        for (word) |c| {
            if (n >= buf.len) break;
            if (std.ascii.isAlphanumeric(c)) {
                buf[n] = std.ascii.toLower(c);
                n += 1;
            } else if (n > 0 and buf[n - 1] != '-' and (c == '-' or c == '_' or c == '/' or c == '.' or c == '+')) {
                buf[n] = '-';
                n += 1;
            }
        }
        while (n > 0 and buf[n - 1] == '-') n -= 1;
        if (n == 0) continue;
        if (!first and words_len + 1 + n > max_words_len) break :outer;
        if (!first) try w.writeByte('-');
        try w.writeAll(buf[0..n]);
        words_len += n + @intFromBool(!first);
        first = false;
    }

    var slice = try aw.toOwnedSlice();
    const trimmed = std.mem.trimEnd(u8, slice, "-");
    if (trimmed.len < slice.len) {
        const dup = try gpa.dupe(u8, trimmed);
        gpa.free(slice);
        slice = dup;
    }
    return slice;
}

test "makeChapterSlug handles common title shapes" {
    const gpa = std.testing.allocator;
    const cases = [_][2][]const u8{
        .{ "Chapter 3. Composite Types", "03-composite-types" },
        .{ "Chapter 16. Here Be Dragons: Reflect, \nUnsafe, and Cgo", "16-here-be-dragons-reflect-unsafe-and-cgo" },
        .{ "CHAPTER 12: Writing Generic Code", "12-writing-generic-code" },
        .{ "Appendix A - C++ Interviews", "app-a-c-interviews" },
        .{ "Preface", "07-preface" },
        .{ "Chapter 2. Predeclared Types and Declarations", "02-predeclared-types-and-declarations" },
    };
    for (cases) |c| {
        const got = try makeChapterSlug(gpa, c[0], 7);
        defer gpa.free(got);
        try std.testing.expectEqualStrings(c[1], got);
    }
}

fn startsWithCaseInsensitive(haystack: []const u8, prefix: []const u8) bool {
    if (haystack.len < prefix.len) return false;
    return std.ascii.eqlIgnoreCase(haystack[0..prefix.len], prefix);
}

fn countWords(text: []const u8) usize {
    var count: usize = 0;
    var in_word = false;
    for (text) |c| {
        const ws = (c == ' ' or c == '\n' or c == '\r' or c == '\t');
        if (ws) {
            in_word = false;
        } else if (!in_word) {
            in_word = true;
            count += 1;
        }
    }
    return count;
}
