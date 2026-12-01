//! Screenshot encoding for `window.takeScreenshot` (labelle-cli#227).
//!
//! The window module reads the frame back from the GPU as BGRA8 rows padded
//! to wgpu's 256-byte `bytes_per_row` alignment. This file turns those rows
//! into an image file. It has no GPU or GLFW dependency, so its tests run on
//! the host.
//!
//! The format follows the requested extension: `.tga` writes TGA, `.bmp`
//! writes BMP, anything else writes PNG. The file lands at exactly the path
//! asked for (no appended extension, unlike bgfx's `<path>.tga`), so the
//! CLI's reconcile step (cli#356) sees the request honoured and keeps it.

const std = @import("std");

pub const Format = enum { png, tga, bmp };

/// Format for a requested path: `.tga` / `.bmp` (any case) pick those, every
/// other path (including `.png` and no extension) gets PNG.
pub fn formatForPath(path: []const u8) Format {
    const base_start = if (std.mem.lastIndexOfAny(u8, path, "/\\")) |i| i + 1 else 0;
    const base = path[base_start..];
    const dot = std.mem.lastIndexOfScalar(u8, base, '.') orelse return .png;
    const ext = base[dot + 1 ..];
    if (std.ascii.eqlIgnoreCase(ext, "tga")) return .tga;
    if (std.ascii.eqlIgnoreCase(ext, "bmp")) return .bmp;
    return .png;
}

/// Padded GPU readback rows: `height` rows of `stride` bytes, each starting
/// with `width` BGRA8 pixels, top row first.
pub const Bgra = struct {
    width: u32,
    height: u32,
    stride: u32,
    data: []const u8,

    fn row(self: Bgra, y: u32) []const u8 {
        const start = @as(usize, y) * self.stride;
        return self.data[start .. start + @as(usize, self.width) * 4];
    }
};

/// Encode `img` in `fmt`. Alpha is forced to 255: the swapchain is presented
/// opaque, and the clear colour's alpha would otherwise leak into the file.
pub fn encode(gpa: std.mem.Allocator, img: Bgra, fmt: Format) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    switch (fmt) {
        .png => try writePng(gpa, &out.writer, img),
        .tga => try writeTga(&out.writer, img),
        .bmp => try writeBmp(&out.writer, img),
    }
    return out.toOwnedSlice();
}

fn writeTga(w: *std.Io.Writer, img: Bgra) !void {
    var header: [18]u8 = @splat(0);
    header[2] = 2; // uncompressed true-colour
    std.mem.writeInt(u16, header[12..14], @intCast(img.width), .little);
    std.mem.writeInt(u16, header[14..16], @intCast(img.height), .little);
    header[16] = 32;
    header[17] = 0x28; // 8 alpha bits, top-left origin
    try w.writeAll(&header);
    var y: u32 = 0;
    while (y < img.height) : (y += 1) {
        const r = img.row(y);
        var x: usize = 0;
        while (x < img.width) : (x += 1) {
            try w.writeAll(&.{ r[x * 4], r[x * 4 + 1], r[x * 4 + 2], 255 });
        }
    }
}

fn writeBmp(w: *std.Io.Writer, img: Bgra) !void {
    const pixel_bytes: u32 = img.width * img.height * 4;
    var header: [54]u8 = @splat(0);
    header[0] = 'B';
    header[1] = 'M';
    std.mem.writeInt(u32, header[2..6], 54 + pixel_bytes, .little);
    std.mem.writeInt(u32, header[10..14], 54, .little);
    std.mem.writeInt(u32, header[14..18], 40, .little);
    std.mem.writeInt(i32, header[18..22], @intCast(img.width), .little);
    // Negative height = top-down rows, so the readback order is kept.
    std.mem.writeInt(i32, header[22..26], -@as(i32, @intCast(img.height)), .little);
    std.mem.writeInt(u16, header[26..28], 1, .little);
    std.mem.writeInt(u16, header[28..30], 32, .little);
    std.mem.writeInt(u32, header[34..38], pixel_bytes, .little);
    try w.writeAll(&header);
    var y: u32 = 0;
    while (y < img.height) : (y += 1) {
        const r = img.row(y);
        var x: usize = 0;
        while (x < img.width) : (x += 1) {
            try w.writeAll(&.{ r[x * 4], r[x * 4 + 1], r[x * 4 + 2], 255 });
        }
    }
}

fn writePngChunk(w: *std.Io.Writer, kind: *const [4]u8, data: []const u8) !void {
    try w.writeInt(u32, @intCast(data.len), .big);
    try w.writeAll(kind);
    try w.writeAll(data);
    var crc = std.hash.Crc32.init();
    crc.update(kind);
    crc.update(data);
    try w.writeInt(u32, crc.final(), .big);
}

fn writePng(gpa: std.mem.Allocator, w: *std.Io.Writer, img: Bgra) !void {
    // Raw scanlines: a filter byte (0 = none) then RGB8 per pixel.
    const line_len = 1 + @as(usize, img.width) * 3;
    const raw = try gpa.alloc(u8, line_len * img.height);
    defer gpa.free(raw);
    var y: u32 = 0;
    while (y < img.height) : (y += 1) {
        const src = img.row(y);
        const dst = raw[y * line_len ..][0..line_len];
        dst[0] = 0;
        var x: usize = 0;
        while (x < img.width) : (x += 1) {
            dst[1 + x * 3] = src[x * 4 + 2];
            dst[1 + x * 3 + 1] = src[x * 4 + 1];
            dst[1 + x * 3 + 2] = src[x * 4];
        }
    }

    // zlib stream for IDAT. The compressor's state is ~224 KiB, so it lives
    // on the heap rather than the caller's stack.
    // `Compress.init` asserts its output has more than 8 bytes of buffer.
    var idat: std.Io.Writer.Allocating = try .initCapacity(gpa, raw.len / 2 + 64);
    defer idat.deinit();
    const window_buf = try gpa.alloc(u8, std.compress.flate.max_window_len);
    defer gpa.free(window_buf);
    const compress = try gpa.create(std.compress.flate.Compress);
    defer gpa.destroy(compress);
    compress.* = try .init(&idat.writer, window_buf, .zlib, .level_1);
    try compress.writer.writeAll(raw);
    try compress.finish();

    try w.writeAll("\x89PNG\r\n\x1a\n");
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], img.width, .big);
    std.mem.writeInt(u32, ihdr[4..8], img.height, .big);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 2; // colour type: RGB
    ihdr[10] = 0; // deflate
    ihdr[11] = 0; // adaptive filtering
    ihdr[12] = 0; // no interlace
    try writePngChunk(w, "IHDR", &ihdr);
    try writePngChunk(w, "IDAT", idat.written());
    try writePngChunk(w, "IEND", "");
}

test "formatForPath picks by extension, PNG by default" {
    try std.testing.expectEqual(Format.png, formatForPath("/tmp/shot.png"));
    try std.testing.expectEqual(Format.png, formatForPath("/tmp/shot"));
    try std.testing.expectEqual(Format.png, formatForPath("/tmp/v1.tga/shot"));
    try std.testing.expectEqual(Format.tga, formatForPath("shot.TGA"));
    try std.testing.expectEqual(Format.bmp, formatForPath("C:\\out\\shot.bmp"));
}

/// 2x2 BGRA image with a 12-byte stride (4 bytes of padding per row).
const test_px = [_]u8{
    // row 0: blue, green
    255, 0, 0,   255, 0,   255, 0,   255, 0xAA, 0xAA, 0xAA, 0xAA,
    // row 1: red, white
    0,   0, 255, 255, 255, 255, 255, 0,   0xAA, 0xAA, 0xAA, 0xAA,
};
const test_img: Bgra = .{ .width = 2, .height = 2, .stride = 12, .data = &test_px };

test "PNG round-trips through the zlib decoder as RGB" {
    const gpa = std.testing.allocator;
    const png = try encode(gpa, test_img, .png);
    defer gpa.free(png);
    try std.testing.expectEqualSlices(u8, "\x89PNG\r\n\x1a\n", png[0..8]);
    try std.testing.expectEqualSlices(u8, "IHDR", png[12..16]);
    try std.testing.expectEqual(@as(u32, 2), std.mem.readInt(u32, png[16..20], .big));

    // IHDR chunk = 8 + 4 + 13 + 4 bytes after the signature.
    const idat_at = 8 + 25;
    const idat_len = std.mem.readInt(u32, png[idat_at..][0..4], .big);
    try std.testing.expectEqualSlices(u8, "IDAT", png[idat_at + 4 .. idat_at + 8]);
    const zdata = png[idat_at + 8 .. idat_at + 8 + idat_len];

    var in: std.Io.Reader = .fixed(zdata);
    var dbuf: [std.compress.flate.max_window_len]u8 = undefined;
    var d: std.compress.flate.Decompress = .init(&in, .zlib, &dbuf);
    var raw: [14]u8 = undefined;
    try d.reader.readSliceAll(&raw);
    try std.testing.expectEqualSlices(u8, &.{
        0, 0,   0, 255, 0,   255, 0,
        0, 255, 0, 0,   255, 255, 255,
    }, &raw);
    try std.testing.expectEqualSlices(u8, "IEND", png[png.len - 8 .. png.len - 4]);
}

test "TGA is top-down BGRA with opaque alpha" {
    const gpa = std.testing.allocator;
    const tga = try encode(gpa, test_img, .tga);
    defer gpa.free(tga);
    try std.testing.expectEqual(@as(usize, 18 + 16), tga.len);
    try std.testing.expectEqual(@as(u8, 0x28), tga[17]);
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, tga[18 + 12 ..][0..4]);
}

test "BMP is top-down with a negative height" {
    const gpa = std.testing.allocator;
    const bmp = try encode(gpa, test_img, .bmp);
    defer gpa.free(bmp);
    try std.testing.expectEqual(@as(usize, 54 + 16), bmp.len);
    try std.testing.expectEqual(@as(i32, -2), std.mem.readInt(i32, bmp[22..26], .little));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, bmp[54 + 8 ..][0..4]);
}
