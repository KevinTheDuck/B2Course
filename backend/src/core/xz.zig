//! Streaming .xz reader on XZ Embedded (vendor/xz-embedded). Memory stays at the LZMA2
//! dictionary size (at most `dict_max`) however large the stream or its blocks are. Zig's std xz
//! reader keeps a whole xz block in memory, and some publishers ship one block of several GB.
const std = @import("std");
const Reader = std.Io.Reader;
const Writer = std.Io.Writer;

const XzBuf = extern struct {
    in: [*]const u8,
    in_pos: usize,
    in_size: usize,
    out: [*]u8,
    out_pos: usize,
    out_size: usize,
};
const XzDec = opaque {};
extern fn xz_crc32_init() void;
extern fn xz_crc64_init() void;
extern fn xz_dec_init(mode: c_int, dict_max: u32) ?*XzDec;
extern fn xz_dec_run(s: *XzDec, b: *XzBuf) c_int;
extern fn xz_dec_end(s: ?*XzDec) void;

const XZ_DYNALLOC: c_int = 2;
const XZ_OK: c_int = 0;
const XZ_STREAM_END: c_int = 1;
const XZ_UNSUPPORTED_CHECK: c_int = 2;
const XZ_MEM_ERROR: c_int = 3;
const XZ_MEMLIMIT_ERROR: c_int = 4;
const XZ_FORMAT_ERROR: c_int = 5;
const XZ_OPTIONS_ERROR: c_int = 6;

/// Largest dictionary accepted: xz -9 uses 64 MiB.
pub const default_dict_max: u32 = 256 * 1024 * 1024;

pub const Decompress = struct {
    input: *Reader,
    dec: *XzDec,
    done: bool = false,
    /// Why the last read failed, when the input was fine.
    err: ?anyerror = null,
    reader: Reader,

    pub fn init(input: *Reader, buffer: []u8, dict_max: u32) !Decompress {
        // Fills constant CRC tables; repeating it rewrites the same values, so no lock is needed.
        xz_crc32_init();
        xz_crc64_init();
        const dec = xz_dec_init(XZ_DYNALLOC, dict_max) orelse return error.OutOfMemory;
        return .{
            .input = input,
            .dec = dec,
            .reader = .{ .vtable = &.{ .stream = stream }, .buffer = buffer, .seek = 0, .end = 0 },
        };
    }

    pub fn deinit(self: *Decompress) void {
        xz_dec_end(self.dec);
    }

    fn stream(r: *Reader, w: *Writer, limit: std.Io.Limit) Reader.StreamError!usize {
        const self: *Decompress = @alignCast(@fieldParentPtr("reader", r));
        if (self.done) return error.EndOfStream;
        const dest = limit.slice(try w.writableSliceGreedy(1));
        var b: XzBuf = .{ .in = undefined, .in_pos = 0, .in_size = 0, .out = dest.ptr, .out_pos = 0, .out_size = dest.len };
        while (b.out_pos == 0) {
            if (self.input.bufferedLen() == 0) self.input.fillMore() catch |e| switch (e) {
                error.EndOfStream => {
                    self.err = error.TruncatedXz;
                    return error.ReadFailed;
                },
                error.ReadFailed => return error.ReadFailed,
            };
            const avail = self.input.buffered();
            b.in = avail.ptr;
            b.in_pos = 0;
            b.in_size = avail.len;
            const ret = xz_dec_run(self.dec, &b);
            self.input.toss(b.in_pos);
            switch (ret) {
                XZ_OK, XZ_UNSUPPORTED_CHECK => {},
                XZ_STREAM_END => {
                    self.done = true;
                    break;
                },
                else => {
                    self.err = switch (ret) {
                        XZ_MEM_ERROR => error.OutOfMemory,
                        XZ_MEMLIMIT_ERROR => error.XzDictionaryTooLarge,
                        XZ_FORMAT_ERROR => error.NotXz,
                        XZ_OPTIONS_ERROR => error.UnsupportedXzOptions,
                        else => error.CorruptXz,
                    };
                    return error.ReadFailed;
                },
            }
        }
        w.advance(b.out_pos);
        if (b.out_pos == 0) return error.EndOfStream;
        return b.out_pos;
    }
};

test "xz stream decodes to the original bytes" {
    // printf 'hello xz\n' | xz -9 -C crc64 | xxd -i
    const data = [_]u8{
        0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00, 0x00, 0x04, 0xe6, 0xd6, 0xb4, 0x46, 0x04, 0xc0, 0x0d, 0x09,
        0x21, 0x01, 0x1c, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x96, 0xdf, 0x11, 0xf3,
        0x01, 0x00, 0x08, 0x68, 0x65, 0x6c, 0x6c, 0x6f, 0x20, 0x78, 0x7a, 0x0a, 0x00, 0x00, 0x00, 0x00,
        0xc1, 0x49, 0x3a, 0xfa, 0x63, 0x52, 0x14, 0x5a, 0x00, 0x01, 0x29, 0x09, 0x64, 0x92, 0x1c, 0x1d,
        0x1f, 0xb6, 0xf3, 0x7d, 0x01, 0x00, 0x00, 0x00, 0x00, 0x04, 0x59, 0x5a,
    };
    var in: Reader = .fixed(&data);
    var buf: [64]u8 = undefined;
    var d = try Decompress.init(&in, &buf, default_dict_max);
    defer d.deinit();
    var out: [64]u8 = undefined;
    const n = try d.reader.readSliceShort(&out);
    try std.testing.expectEqualStrings("hello xz\n", out[0..n]);

    var bad: Reader = .fixed("not xz at all");
    var d2 = try Decompress.init(&bad, &buf, default_dict_max);
    defer d2.deinit();
    try std.testing.expectError(error.ReadFailed, d2.reader.readSliceShort(&out));
    try std.testing.expectEqual(@as(?anyerror, error.NotXz), d2.err);
}
