/// TTF/OTF font-atlas surface for the WebGPU backend — the `.fonts`
/// capability (labelle-gfx#258, labelle-engine#448, labelle-core#75).
///
/// Sits next to the embedded 8x8 bitmap face in `font.zig`, which stays the
/// fallback for every text draw that has no baked font (or an unresolvable
/// one). Ported from labelle-bgfx's `gfx/font.zig`, with the GPU half
/// rewritten for this backend's texture model:
///
///   - `decodeFont` bakes glyphs with stb_truetype (vendored at
///     `src/c/stb_truetype.h`). Pure CPU, no backend state: it runs on the
///     engine's asset worker thread.
///   - `uploadFontAtlas` expands the 8-bit coverage bitmap to RGBA8 (white
///     RGB, alpha = coverage) and registers it as an ordinary texture slot
///     (`texture.adoptRgba`), flagged for the bilinear sampler. The window
///     submitter uploads it lazily by texture id on first draw, exactly like
///     every other texture — no new pipeline, no new shader.
///   - `drawTextWithFont` lays a string out against the baked metrics and
///     appends one sprite quad per visible glyph to the shared sprite batch,
///     so text keeps its submission order relative to shapes and sprites.
///   - `registerCatalogFont` / `unregisterCatalogFont` map the engine's
///     packed `FontId` (what arrives at `drawTextWithFont`) to the atlas
///     `uploadFontAtlas` returned, holding a backend-owned copy of the glyph
///     metrics (the caller frees the `DecodedFont` slices right after
///     upload).
///
/// The value types mirror labelle-core's `backend_contract.zig` (the
/// assembler's generated `FontBackendAdapter` copies field-by-field and
/// `@ptrCast`s the `extern struct` slices), and every decl here is
/// re-exported `pub` from `gfx.zig`, where the adapter's `@hasDecl` probes
/// look for them.
const std = @import("std");
const builtin = @import("builtin");

const log = std.log.scoped(.wgpu_gfx);

const types = @import("types.zig");
const state = @import("state.zig");
const batch = @import("batch.zig");
const texture = @import("texture.zig");
const font = @import("font.zig");

const Color = types.Color;
const SpriteVertex = types.SpriteVertex;

// ── stb_truetype bindings ──────────────────────────────────────────────
//
// Hand-declared rather than translated (Zig 0.17 has no `@cImport`, and the
// `translate_c` package would be a new dependency for ~a dozen functions).
// `stbtt_fontinfo` / `stbtt_pack_context` are opaque here: we only ever
// hand stb a pointer to storage sized by the C side's own `sizeof` (see
// `src/c/stb_truetype_impl.c`), so their layout never has to be mirrored.

const StbPackedChar = extern struct {
    x0: c_ushort,
    y0: c_ushort,
    x1: c_ushort,
    y1: c_ushort,
    xoff: f32,
    yoff: f32,
    xadvance: f32,
    xoff2: f32,
    yoff2: f32,
};

const StbKerningEntry = extern struct {
    glyph1: c_int,
    glyph2: c_int,
    advance: c_int,
};

extern fn stbtt_GetFontOffsetForIndex(data: [*]const u8, index: c_int) c_int;
extern fn stbtt_InitFont(info: *anyopaque, data: [*]const u8, offset: c_int) c_int;
extern fn stbtt_PackBegin(spc: *anyopaque, pixels: [*]u8, width: c_int, height: c_int, stride_in_bytes: c_int, padding: c_int, alloc_context: ?*anyopaque) c_int;
extern fn stbtt_PackEnd(spc: *anyopaque) void;
extern fn stbtt_PackSetOversampling(spc: *anyopaque, h_oversample: c_uint, v_oversample: c_uint) void;
extern fn stbtt_PackFontRange(spc: *anyopaque, fontdata: [*]const u8, font_index: c_int, font_size: f32, first_unicode_char_in_range: c_int, num_chars_in_range: c_int, chardata_for_range: [*]StbPackedChar) c_int;
extern fn stbtt_GetFontVMetrics(info: *const anyopaque, ascent: *c_int, descent: *c_int, line_gap: *c_int) void;
extern fn stbtt_ScaleForPixelHeight(info: *const anyopaque, pixels: f32) f32;
extern fn stbtt_GetKerningTableLength(info: *const anyopaque) c_int;
extern fn stbtt_GetKerningTable(info: *const anyopaque, table: [*]StbKerningEntry, table_length: c_int) c_int;
extern fn stbtt_FindGlyphIndex(info: *const anyopaque, unicode_codepoint: c_int) c_int;
extern fn stbtt_GetGlyphKernAdvance(info: *const anyopaque, glyph1: c_int, glyph2: c_int) c_int;

extern fn labelle_stbtt_sizeof_fontinfo() usize;
extern fn labelle_stbtt_sizeof_pack_context() usize;
extern fn labelle_stbtt_sizeof_packedchar() usize;
extern fn labelle_stbtt_sizeof_kerningentry() usize;

/// Alignment for the opaque stb struct storage — generous enough for any
/// pointer/int/float member on every target this backend builds for.
const stb_storage_align: std.mem.Alignment = .@"16";

/// Layout cross-check between the Zig mirrors and the compiled C structs.
/// Exercised by a unit test; cheap enough to keep as a plain function.
pub fn stbLayoutMatches() bool {
    return labelle_stbtt_sizeof_packedchar() == @sizeOf(StbPackedChar) and
        labelle_stbtt_sizeof_kerningentry() == @sizeOf(StbKerningEntry);
}

// ── Contract value types (mirror labelle-core backend_contract.zig) ────

/// Codepoint range to bake, half-open `[first, last)`. The default
/// `{ 0x20, 0x7F }` is printable ASCII.
pub const CodepointRange = extern struct {
    first: u32,
    last: u32,
};

/// One baked glyph. UV rect in atlas *pixels*; `xoff`/`yoff` include the
/// bearing (offset from the pen on the baseline to the quad's top-left).
pub const Glyph = extern struct {
    u0: u16,
    v0: u16,
    u1: u16,
    v1: u16,
    xoff: f32,
    yoff: f32,
    advance: f32,
};

/// Sorted (by codepoint) codepoint → dense glyph index lookup.
pub const CodepointEntry = extern struct {
    codepoint: u32,
    glyph_index: u32,
};

/// One kern pair, in pixels at the baked size.
pub const KernPair = extern struct {
    first: u32,
    second: u32,
    advance: f32,
};

/// Bake-time parameters (the same TTF at a different size / range set /
/// atlas size is a different atlas).
pub const FontBakeParams = struct {
    pixel_height: f32 = 16,
    ranges: []const CodepointRange = &.{.{ .first = 0x20, .last = 0x7F }},
    atlas_width: u32 = 512,
    atlas_height: u32 = 512,
};

/// CPU-decoded font. All four slices are allocator-owned; the caller frees
/// them on both the success and the discard path (same contract as
/// `DecodedImage.pixels`).
pub const DecodedFont = struct {
    /// 8-bit alpha coverage atlas. Length == `width * height`.
    bitmap: []u8,
    width: u32,
    height: u32,
    glyphs: []Glyph,
    codepoint_index: []const CodepointEntry,
    ascent: f32,
    descent: f32, // negative (below the baseline)
    line_gap: f32,
    line_height: f32, // ascent - descent + line_gap
    kerning: []const KernPair,
};

/// GPU-side font atlas handle: the backend texture id (0 = invalid) plus the
/// atlas size and vertical metrics the draw path needs. The assembler's
/// adapter stores this value opaquely and hands it back to
/// `unloadFontAtlas` / `registerCatalogFont`.
pub const FontAtlas = extern struct {
    texture_id: u32,
    width: u32,
    height: u32,
    ascent: f32,
    descent: f32,
    line_gap: f32,
    line_height: f32,
};

/// The opaque handle `drawTextWithFont` transports (labelle-core's
/// `FontHandle`). Spelled `u32` so this file needs no labelle-core import;
/// the two are the same type.
pub const FontHandle = u32;

// ── decodeFont (worker thread, pure CPU) ───────────────────────────────

/// Bake `data` (TTF or OTF; stb handles both, so `file_type` is ignored)
/// into an 8-bit coverage atlas plus glyph metrics. Touches no backend
/// state. Errors: `FontDecodeFailed` (empty/garbage data, zero-sized atlas,
/// empty ranges), `FontAtlasTooSmall` (glyphs did not fit), `FontAtlasTooLarge`
/// (size overflow), `OutOfMemory`.
///
/// Ranges are assumed sorted and non-overlapping (the contract default is),
/// because the codepoint index must come out sorted for `glyphIndexFor`.
pub fn decodeFont(
    file_type: [:0]const u8,
    data: []const u8,
    params: *const FontBakeParams,
    allocator: std.mem.Allocator,
) !DecodedFont {
    _ = file_type;

    if (data.len == 0) return error.FontDecodeFailed;
    if (params.atlas_width == 0 or params.atlas_height == 0) return error.FontDecodeFailed;
    const atlas_w_c = std.math.cast(c_int, params.atlas_width) orelse return error.FontAtlasTooLarge;
    const atlas_h_c = std.math.cast(c_int, params.atlas_height) orelse return error.FontAtlasTooLarge;

    // stb_truetype trusts its input completely (it takes a bare pointer, no
    // length), so a truncated asset would be read out of bounds. Bounds-check
    // the sfnt header and table directory first.
    if (!sfntLooksSane(data)) return error.FontDecodeFailed;

    // `font_index = 0`: TTC collections are out of scope.
    const font_info = try allocator.alignedAlloc(u8, stb_storage_align, labelle_stbtt_sizeof_fontinfo());
    defer allocator.free(font_info);
    const offset = stbtt_GetFontOffsetForIndex(data.ptr, 0);
    if (offset < 0) return error.FontDecodeFailed;
    if (stbtt_InitFont(font_info.ptr, data.ptr, offset) == 0) return error.FontDecodeFailed;

    const bitmap_len = std.math.mul(usize, params.atlas_width, params.atlas_height) catch return error.FontAtlasTooLarge;
    const bitmap = try allocator.alloc(u8, bitmap_len);
    errdefer allocator.free(bitmap);
    @memset(bitmap, 0);

    // An empty range slice means the contract default (printable ASCII).
    const default_ranges = [_]CodepointRange{.{ .first = 0x20, .last = 0x7F }};
    const ranges: []const CodepointRange = if (params.ranges.len == 0) &default_ranges else params.ranges;

    var total_glyphs: usize = 0;
    for (ranges) |r| {
        if (r.last <= r.first) continue;
        total_glyphs += r.last - r.first;
    }
    if (total_glyphs == 0) return error.FontDecodeFailed;

    const packed_chars = try allocator.alloc(StbPackedChar, total_glyphs);
    defer allocator.free(packed_chars);
    const glyphs = try allocator.alloc(Glyph, total_glyphs);
    errdefer allocator.free(glyphs);
    const codepoint_index = try allocator.alloc(CodepointEntry, total_glyphs);
    errdefer allocator.free(codepoint_index);

    {
        const pack_ctx = try allocator.alignedAlloc(u8, stb_storage_align, labelle_stbtt_sizeof_pack_context());
        defer allocator.free(pack_ctx);
        // stride 0 = tightly packed; 1px padding so bilinear taps never bleed
        // into a neighbouring glyph.
        if (stbtt_PackBegin(pack_ctx.ptr, bitmap.ptr, atlas_w_c, atlas_h_c, 0, 1, null) == 0) {
            return error.FontDecodeFailed;
        }
        defer stbtt_PackEnd(pack_ctx.ptr);
        stbtt_PackSetOversampling(pack_ctx.ptr, 1, 1);

        var write_idx: usize = 0;
        for (ranges) |r| {
            if (r.last <= r.first) continue;
            const count = r.last - r.first;
            const first_c = std.math.cast(c_int, r.first) orelse return error.FontDecodeFailed;
            const count_c = std.math.cast(c_int, count) orelse return error.FontDecodeFailed;
            if (stbtt_PackFontRange(pack_ctx.ptr, data.ptr, 0, params.pixel_height, first_c, count_c, packed_chars[write_idx..].ptr) == 0) {
                return error.FontAtlasTooSmall;
            }
            write_idx += count;
        }
    }

    var idx: usize = 0;
    for (ranges) |r| {
        if (r.last <= r.first) continue;
        var cp = r.first;
        while (cp < r.last) : (cp += 1) {
            const pc = packed_chars[idx];
            glyphs[idx] = .{
                .u0 = pc.x0,
                .v0 = pc.y0,
                .u1 = pc.x1,
                .v1 = pc.y1,
                .xoff = pc.xoff,
                .yoff = pc.yoff,
                .advance = pc.xadvance,
            };
            codepoint_index[idx] = .{ .codepoint = cp, .glyph_index = @intCast(idx) };
            idx += 1;
        }
    }

    // `stbtt_ScaleForPixelHeight` normalises so `ascent - descent ==
    // pixel_height`; the draw path relies on that to recover the baked size.
    var ascent_i: c_int = 0;
    var descent_i: c_int = 0;
    var line_gap_i: c_int = 0;
    stbtt_GetFontVMetrics(font_info.ptr, &ascent_i, &descent_i, &line_gap_i);
    const scale = stbtt_ScaleForPixelHeight(font_info.ptr, params.pixel_height);
    const ascent = @as(f32, @floatFromInt(ascent_i)) * scale;
    const descent = @as(f32, @floatFromInt(descent_i)) * scale;
    const line_gap = @as(f32, @floatFromInt(line_gap_i)) * scale;

    const kerning = try bakeKerning(font_info.ptr, codepoint_index, scale, allocator);

    return .{
        .bitmap = bitmap,
        .width = params.atlas_width,
        .height = params.atlas_height,
        .glyphs = glyphs,
        .codepoint_index = codepoint_index,
        .ascent = ascent,
        .descent = descent,
        .line_gap = line_gap,
        .line_height = ascent - descent + line_gap,
        .kerning = kerning,
    };
}

fn readU16Be(data: []const u8, at: usize) ?u16 {
    if (at > data.len or data.len - at < 2) return null;
    return std.mem.readInt(u16, data[at..][0..2], .big);
}

fn readU32Be(data: []const u8, at: usize) ?u32 {
    if (at > data.len or data.len - at < 4) return null;
    return std.mem.readInt(u32, data[at..][0..4], .big);
}

/// Structural pre-check before `data` reaches stb_truetype, which does no
/// bounds checking of its own. Accepts the sfnt version tags stb accepts
/// (plus a `ttcf` collection, resolved to font 0 like `decodeFont` does) and
/// requires the table directory and every table record it lists to lie
/// inside `data`. This catches truncated or garbage assets (the realistic
/// failure); it is not a full OpenType validator, so a hand-crafted font
/// with in-bounds tables but corrupt internal offsets can still mislead stb.
pub fn sfntLooksSane(data: []const u8) bool {
    var font_start: usize = 0;
    const tag = readU32Be(data, 0) orelse return false;
    if (tag == 0x74746366) { // 'ttcf'
        const version = readU32Be(data, 4) orelse return false;
        if (version != 0x00010000 and version != 0x00020000) return false;
        const num_fonts = readU32Be(data, 8) orelse return false;
        if (num_fonts == 0) return false;
        font_start = readU32Be(data, 12) orelse return false;
    }
    const version = readU32Be(data, font_start) orelse return false;
    switch (version) {
        0x00010000, // OpenType 1.0 / TrueType
        0x31000000, // '1\0\0\0' TrueType 1
        0x4F54544F, // 'OTTO' CFF
        0x74727565, // 'true' Apple TrueType
        0x74797031, // 'typ1'
        => {},
        else => return false,
    }
    const num_tables = readU16Be(data, font_start + 4) orelse return false;
    if (num_tables == 0) return false;
    const dir_start = font_start + 12;
    const dir_len = @as(usize, num_tables) * 16;
    if (dir_start > data.len or data.len - dir_start < dir_len) return false;
    var i: usize = 0;
    while (i < num_tables) : (i += 1) {
        const rec = dir_start + i * 16;
        const offset = readU32Be(data, rec + 8) orelse return false;
        const length = readU32Be(data, rec + 12) orelse return false;
        if (offset > data.len or data.len - offset < length) return false;
    }
    return true;
}

/// Largest baked glyph set for which the GPOS pair scan (N² kern queries)
/// runs. Plain ASCII (95) and Latin-1 (224) are well inside it; a bake
/// past this keeps legacy `kern` pairs only.
const max_gpos_scan_glyphs = 256;

/// Pull the font's legacy `kern` table in one pass (O(N + K) rather than an
/// N² per-pair query) and keep only pairs between baked codepoints. The table
/// is keyed by glyph index, so map glyph index → codepoint over the baked set.
fn bakeKerning(
    font_info: *const anyopaque,
    codepoint_index: []const CodepointEntry,
    scale: f32,
    allocator: std.mem.Allocator,
) ![]KernPair {
    const pair_count_i = stbtt_GetKerningTableLength(font_info);
    if (pair_count_i <= 0) return bakeGposKerning(font_info, codepoint_index, scale, allocator);
    const pair_count: usize = @intCast(pair_count_i);

    const GlyphMapEntry = struct { glyph: c_int, codepoint: u32 };
    const map = try allocator.alloc(GlyphMapEntry, codepoint_index.len);
    defer allocator.free(map);
    for (codepoint_index, map) |entry, *m| {
        const cp_c = std.math.cast(c_int, entry.codepoint) orelse std.math.maxInt(c_int);
        m.* = .{ .glyph = stbtt_FindGlyphIndex(font_info, cp_c), .codepoint = entry.codepoint };
    }
    std.mem.sort(GlyphMapEntry, map, {}, struct {
        fn lessThan(_: void, a: GlyphMapEntry, b: GlyphMapEntry) bool {
            return a.glyph < b.glyph;
        }
    }.lessThan);
    const lookup = struct {
        fn find(slice: []const GlyphMapEntry, glyph: c_int) ?u32 {
            var lo: usize = 0;
            var hi: usize = slice.len;
            while (lo < hi) {
                const mid = lo + (hi - lo) / 2;
                if (slice[mid].glyph < glyph) {
                    lo = mid + 1;
                } else if (slice[mid].glyph > glyph) {
                    hi = mid;
                } else {
                    return slice[mid].codepoint;
                }
            }
            return null;
        }
    }.find;

    const table = try allocator.alloc(StbKerningEntry, pair_count);
    defer allocator.free(table);
    const written = stbtt_GetKerningTable(font_info, table.ptr, pair_count_i);
    const written_n: usize = if (written < 0) 0 else @min(pair_count, @as(usize, @intCast(written)));

    var list: std.ArrayList(KernPair) = .empty;
    errdefer list.deinit(allocator);
    for (table[0..written_n]) |entry| {
        if (entry.advance == 0) continue;
        const first = lookup(map, entry.glyph1) orelse continue;
        const second = lookup(map, entry.glyph2) orelse continue;
        try list.append(allocator, .{
            .first = first,
            .second = second,
            .advance = @as(f32, @floatFromInt(entry.advance)) * scale,
        });
    }
    return list.toOwnedSlice(allocator);
}

/// Kerning for fonts that store it only in GPOS (Roboto, most modern
/// fonts): stb exposes no GPOS table dump, so query every ordered pair of
/// baked glyphs through `stbtt_GetGlyphKernAdvance` (which reads GPOS). Bounded
/// by `max_gpos_scan_glyphs`; returns an empty slice past it or when the
/// font has no pair adjustments.
fn bakeGposKerning(
    font_info: *const anyopaque,
    codepoint_index: []const CodepointEntry,
    scale: f32,
    allocator: std.mem.Allocator,
) ![]KernPair {
    if (codepoint_index.len > max_gpos_scan_glyphs) return allocator.alloc(KernPair, 0);

    const glyph_ids = try allocator.alloc(c_int, codepoint_index.len);
    defer allocator.free(glyph_ids);
    for (codepoint_index, glyph_ids) |entry, *g| {
        const cp_c = std.math.cast(c_int, entry.codepoint) orelse std.math.maxInt(c_int);
        g.* = stbtt_FindGlyphIndex(font_info, cp_c);
    }

    var list: std.ArrayList(KernPair) = .empty;
    errdefer list.deinit(allocator);
    for (codepoint_index, glyph_ids) |first, g1| {
        if (g1 == 0) continue; // .notdef: unmapped codepoint
        for (codepoint_index, glyph_ids) |second, g2| {
            if (g2 == 0) continue;
            const adv = stbtt_GetGlyphKernAdvance(font_info, g1, g2);
            if (adv == 0) continue;
            try list.append(allocator, .{
                .first = first.codepoint,
                .second = second.codepoint,
                .advance = @as(f32, @floatFromInt(adv)) * scale,
            });
        }
    }
    return list.toOwnedSlice(allocator);
}

// ── uploadFontAtlas / unloadFontAtlas (main thread) ────────────────────

/// Expand an 8-bit coverage atlas into RGBA8 (white RGB, alpha = coverage),
/// the layout the sprite shader samples and multiplies by the vertex tint.
/// `dst.len` must be `src.len * 4`.
pub fn expandCoverageToRgba(src: []const u8, dst: []u8) void {
    std.debug.assert(dst.len == src.len * 4);
    for (src, 0..) |coverage, i| {
        dst[i * 4 + 0] = 255;
        dst[i * 4 + 1] = 255;
        dst[i * 4 + 2] = 255;
        dst[i * 4 + 3] = coverage;
    }
}

/// Register a decoded atlas as a texture and retain its glyph metrics.
/// Does NOT free any `decoded` slice — the caller owns them on both paths.
/// The wgpu texture itself is created lazily by the window submitter the
/// first time a glyph from this atlas is drawn.
pub fn uploadFontAtlas(decoded: DecodedFont) !FontAtlas {
    if (decoded.width == 0 or decoded.height == 0) return error.FontUploadFailed;
    const expected = std.math.mul(usize, decoded.width, decoded.height) catch return error.FontUploadFailed;
    if (decoded.bitmap.len != expected) return error.FontUploadFailed;
    const rgba_len = std.math.mul(usize, expected, 4) catch return error.FontUploadFailed;

    // `adoptRgba` takes ownership and frees with `texture.heap` (libc on the web).
    const rgba = texture.heap.alloc(u8, rgba_len) catch return error.FontUploadFailed;
    expandCoverageToRgba(decoded.bitmap, rgba);
    const tex = texture.adoptRgba(rgba, decoded.width, decoded.height, true) catch {
        texture.heap.free(rgba);
        return error.FontUploadFailed;
    };

    const atlas: FontAtlas = .{
        .texture_id = tex.id,
        .width = decoded.width,
        .height = decoded.height,
        .ascent = decoded.ascent,
        .descent = decoded.descent,
        .line_gap = decoded.line_gap,
        .line_height = decoded.line_height,
    };
    // Last instant the metric slices are readable (the caller frees them
    // when this returns), so copy them now.
    retainFontMetrics(atlas, decoded);
    return atlas;
}

/// Counterpart to `uploadFontAtlas`: frees the retained metrics and the
/// texture slot. Idempotent on an invalid (0) atlas.
pub fn unloadFontAtlas(atlas: FontAtlas) void {
    releaseFontMetrics(atlas);
    if (atlas.texture_id == 0) return;
    texture.unloadTexture(.{ .id = atlas.texture_id, .width = @intCast(atlas.width), .height = @intCast(atlas.height) });
}

// ── Catalog font registry (labelle-bgfx#85, labelle-assembler#703) ─────
//
// Filled in two steps against ONE table: `uploadFontAtlas` deposits the
// metric copies keyed by texture id (never recycled in this backend), then
// `registerCatalogFont` stamps the engine's packed FontId onto that entry.
// Fixed-size and allocation-free for the table itself; only the metric
// copies allocate.

/// Live baked faces resolvable at once; overflow renders in the built-in face.
pub const MAX_CATALOG_FONTS = 64;

/// Allocator for the retained metric copies. `var` so tests can swap in a
/// leak-checking allocator. libc on the web, as for texture storage.
pub var metrics_allocator: std.mem.Allocator = texture.heap;

const CatalogFontSlot = struct {
    texture_id: u32,
    /// Packed engine FontId (index-low / generation-high); null until
    /// registered (and forever for a caller that never registers).
    handle: ?FontHandle,
    atlas: FontAtlas,
    glyphs: []Glyph,
    codepoint_index: []CodepointEntry,
    kerning: []KernPair,
};

var catalog_fonts: [MAX_CATALOG_FONTS]?CatalogFontSlot = @splat(null);

/// Copy `decoded`'s metrics into a free slot keyed by the atlas texture id.
/// Silent degrade (text falls back to the built-in face) when the table is
/// full or a copy cannot be allocated. `pub` for GPU-free tests.
pub fn retainFontMetrics(atlas: FontAtlas, decoded: DecodedFont) void {
    if (atlas.texture_id == 0) return;
    releaseSlotAt(findSlotByTexture(atlas.texture_id));

    const free_idx = findFreeSlot() orelse {
        if (!builtin.is_test) {
            log.warn("catalog font registry full ({d}); font falls back to the built-in face", .{MAX_CATALOG_FONTS});
        }
        return;
    };
    const a = metrics_allocator;
    const glyphs = a.dupe(Glyph, decoded.glyphs) catch return;
    const index = a.dupe(CodepointEntry, decoded.codepoint_index) catch {
        a.free(glyphs);
        return;
    };
    const kerning = a.dupe(KernPair, decoded.kerning) catch {
        a.free(glyphs);
        a.free(index);
        return;
    };
    catalog_fonts[free_idx] = .{
        .texture_id = atlas.texture_id,
        .handle = null,
        .atlas = atlas,
        .glyphs = glyphs,
        .codepoint_index = index,
        .kerning = kerning,
    };
}

/// Free the retained metrics for `atlas` (handle binding included).
/// Idempotent. `pub` for GPU-free tests.
pub fn releaseFontMetrics(atlas: FontAtlas) void {
    if (atlas.texture_id == 0) return;
    releaseSlotAt(findSlotByTexture(atlas.texture_id));
}

/// Drop every retained face.
pub fn releaseAllCatalogFonts() void {
    for (0..MAX_CATALOG_FONTS) |i| releaseSlotAt(i);
}

fn releaseSlotAt(maybe_idx: ?usize) void {
    const idx = maybe_idx orelse return;
    const slot = catalog_fonts[idx] orelse return;
    metrics_allocator.free(slot.glyphs);
    metrics_allocator.free(slot.codepoint_index);
    metrics_allocator.free(slot.kerning);
    catalog_fonts[idx] = null;
}

fn findSlotByTexture(texture_id: u32) ?usize {
    for (catalog_fonts, 0..) |maybe, i| {
        const slot = maybe orelse continue;
        if (slot.texture_id == texture_id) return i;
    }
    return null;
}

fn findSlotByHandle(handle: FontHandle) ?usize {
    for (catalog_fonts, 0..) |maybe, i| {
        const slot = maybe orelse continue;
        const h = slot.handle orelse continue;
        if (h == handle) return i;
    }
    return null;
}

fn findFreeSlot() ?usize {
    for (catalog_fonts, 0..) |maybe, i| {
        if (maybe == null) return i;
    }
    return null;
}

/// Bind the catalog's font id to the atlas `uploadFontAtlas` returned. The
/// full packed 32 bits are the key (the low 16 alone are a recycled slot
/// index), so a stale handle misses and falls back instead of drawing a
/// successor's glyphs. Last registration of a handle wins.
pub fn registerCatalogFont(handle: FontHandle, atlas: FontAtlas) void {
    if (findSlotByHandle(handle)) |stale| {
        if (catalog_fonts[stale]) |*slot| slot.handle = null;
    }
    const idx = findSlotByTexture(atlas.texture_id) orelse return;
    if (catalog_fonts[idx]) |*slot| {
        slot.handle = handle;
        slot.atlas = atlas;
    }
}

/// Drop a handle's binding (called strictly before `unloadFontAtlas`).
/// Unknown handles are a no-op; metrics are freed by `unloadFontAtlas`.
pub fn unregisterCatalogFont(handle: FontHandle) void {
    const idx = findSlotByHandle(handle) orelse return;
    if (catalog_fonts[idx]) |*slot| slot.handle = null;
}

// ── Layout + drawing ───────────────────────────────────────────────────

/// A baked face as the draw path needs it: atlas + borrowed metric slices.
pub const FontFace = struct {
    atlas: FontAtlas,
    glyphs: []const Glyph,
    codepoint_index: []const CodepointEntry,
    kerning: []const KernPair = &.{},
};

/// Resolve a registered handle to its face, or null (→ built-in face).
pub fn fontFaceForHandle(handle: FontHandle) ?FontFace {
    const idx = findSlotByHandle(handle) orelse return null;
    const slot = catalog_fonts[idx] orelse return null;
    return .{
        .atlas = slot.atlas,
        .glyphs = slot.glyphs,
        .codepoint_index = slot.codepoint_index,
        .kerning = slot.kerning,
    };
}

/// Binary-search the sorted codepoint index.
pub fn glyphIndexFor(index: []const CodepointEntry, codepoint: u32) ?u32 {
    var lo: usize = 0;
    var hi: usize = index.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (index[mid].codepoint < codepoint) {
            lo = mid + 1;
        } else if (index[mid].codepoint > codepoint) {
            hi = mid;
        } else {
            return index[mid].glyph_index;
        }
    }
    return null;
}

/// Kern advance between two codepoints, in baked pixels (0 when absent).
pub fn kernAdvance(pairs: []const KernPair, first: u32, second: u32) f32 {
    for (pairs) |p| {
        if (p.first == first and p.second == second) return p.advance;
    }
    return 0;
}

/// Decode the next UTF-8 codepoint at `i.*` and advance past it. A malformed
/// or truncated sequence yields U+FFFD and advances one byte, so a bad byte
/// can never stall the loop.
pub fn nextCodepoint(text: []const u8, i: *usize) u32 {
    const first = text[i.*];
    const len = std.unicode.utf8ByteSequenceLength(first) catch {
        i.* += 1;
        return 0xFFFD;
    };
    if (i.* + len > text.len) {
        i.* += 1;
        return 0xFFFD;
    }
    const cp = std.unicode.utf8Decode(text[i.* .. i.* + len]) catch {
        i.* += 1;
        return 0xFFFD;
    };
    i.* += len;
    return cp;
}

/// One positioned glyph quad: corners in the caller's (world/design) units,
/// UVs normalised against the atlas.
pub const GlyphQuad = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    u0: f32,
    v0: f32,
    u1: f32,
    v1: f32,
};

/// Lay `text` out against `face`, calling `emit` once per visible glyph.
/// Pure (no batch, no allocation) so it is assertable on the host.
///
/// `(x, y)` is the TOP-LEFT of the line, matching the built-in `drawText`;
/// the baseline sits `ascent * scale` below it. `size` is the requested
/// line pixel height; the scale recovers the baked size from
/// `ascent - descent`. Stops at an embedded NUL like `drawText`.
pub fn layoutText(
    face: FontFace,
    text: []const u8,
    x: f32,
    y: f32,
    size: f32,
    emit: *const fn (ctx: *anyopaque, quad: GlyphQuad) void,
    ctx: *anyopaque,
) void {
    const baked_px = face.atlas.ascent - face.atlas.descent;
    if (!(baked_px > 0)) return;
    const scale = size / baked_px;
    const atlas_w: f32 = @floatFromInt(face.atlas.width);
    const atlas_h: f32 = @floatFromInt(face.atlas.height);
    if (!(atlas_w > 0) or !(atlas_h > 0)) return;

    var pen_x = x;
    const baseline = y + face.atlas.ascent * scale;
    var prev: ?u32 = null;
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == 0) break;
        const cp = nextCodepoint(text, &i);
        if (prev) |p| pen_x += kernAdvance(face.kerning, p, cp) * scale;
        prev = cp;

        const gi = glyphIndexFor(face.codepoint_index, cp) orelse continue;
        if (gi >= face.glyphs.len) continue;
        const g = face.glyphs[gi];

        // Zero-area rect = blank glyph (space): no quad, still advances.
        if (g.u1 > g.u0 and g.v1 > g.v0) {
            const qx0 = pen_x + g.xoff * scale;
            const qy0 = baseline + g.yoff * scale;
            emit(ctx, .{
                .x0 = qx0,
                .y0 = qy0,
                .x1 = qx0 + @as(f32, @floatFromInt(g.u1 - g.u0)) * scale,
                .y1 = qy0 + @as(f32, @floatFromInt(g.v1 - g.v0)) * scale,
                .u0 = @as(f32, @floatFromInt(g.u0)) / atlas_w,
                .v0 = @as(f32, @floatFromInt(g.v0)) / atlas_h,
                .u1 = @as(f32, @floatFromInt(g.u1)) / atlas_w,
                .v1 = @as(f32, @floatFromInt(g.v1)) / atlas_h,
            });
        }
        pen_x += g.advance * scale;
    }
}

/// Total advance width of `text` in `face` at `size`, in caller units.
pub fn measureText(face: FontFace, text: []const u8, size: f32) f32 {
    const baked_px = face.atlas.ascent - face.atlas.descent;
    if (!(baked_px > 0)) return 0;
    const scale = size / baked_px;
    var width: f32 = 0;
    var prev: ?u32 = null;
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == 0) break;
        const cp = nextCodepoint(text, &i);
        if (prev) |p| width += kernAdvance(face.kerning, p, cp) * scale;
        prev = cp;
        const gi = glyphIndexFor(face.codepoint_index, cp) orelse continue;
        if (gi >= face.glyphs.len) continue;
        width += face.glyphs[gi].advance * scale;
    }
    return width;
}

/// Append `text` in `face` to the sprite batch, one quad per visible glyph,
/// tagged with the atlas texture id. Coordinates go through `state.toNdcX/Y`
/// (camera + HiDPI aspect-fit), like every other draw in this backend.
pub fn drawTextFace(face: FontFace, text: [:0]const u8, x: f32, y: f32, size: f32, tint: Color) void {
    if (face.atlas.texture_id == 0) return;

    const Submit = struct {
        texture_id: u32,
        abgr: u32,
        dropped: bool = false,

        fn emit(ctx: *anyopaque, q: GlyphQuad) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            if (self.dropped) return;
            if (!batch.hasSpriteCapacity(4, 6)) {
                log.warn("sprite batch full, dropping text glyphs", .{});
                self.dropped = true;
                return;
            }
            const seg_index_start: u32 = @intCast(batch.spriteIndexCount());
            const seg_quad_start: u32 = @intCast(batch.spriteQuadCount());
            batch.appendSpriteTextureId(self.texture_id);
            const base: u32 = @intCast(batch.spriteVertexCount());
            // TL, TR, BR, BL — same winding/index pattern as drawTexturePro.
            const nx0 = state.toNdcX(q.x0);
            const nx1 = state.toNdcX(q.x1);
            const ny0 = state.toNdcY(q.y0);
            const ny1 = state.toNdcY(q.y1);
            batch.appendSpriteVertex(SpriteVertex.init(nx0, ny0, q.u0, q.v0, self.abgr));
            batch.appendSpriteVertex(SpriteVertex.init(nx1, ny0, q.u1, q.v0, self.abgr));
            batch.appendSpriteVertex(SpriteVertex.init(nx1, ny1, q.u1, q.v1, self.abgr));
            batch.appendSpriteVertex(SpriteVertex.init(nx0, ny1, q.u0, q.v1, self.abgr));
            for ([_]u32{ 0, 1, 2, 0, 2, 3 }) |o| batch.appendSpriteIndex(base + o);
            batch.noteSpriteDraw(seg_index_start, 6, seg_quad_start);
        }
    };

    var submit: Submit = .{ .texture_id = face.atlas.texture_id, .abgr = tint.toAbgr() };
    layoutText(face, text, x, y, size, &Submit.emit, &submit);
}

/// True when `face` resolves to the built-in 8x8 fallback (null face, or an
/// atlas that never got a texture).
pub fn usesBuiltinFace(face: ?FontFace) bool {
    const f = face orelse return true;
    return f.atlas.texture_id == 0;
}

/// Font-aware text draw — the optional `drawTextWithFont` seam
/// (labelle-core#75). `null` (what `Game.fontId` returns while a font is
/// still baking) and any handle this backend cannot resolve render exactly
/// what the built-in `drawText` would.
pub fn drawTextWithFont(
    text: [:0]const u8,
    x: f32,
    y: f32,
    size: f32,
    tint: Color,
    font_handle: ?FontHandle,
) void {
    const handle = font_handle orelse {
        font.drawText(text, x, y, size, tint);
        return;
    };
    const face = fontFaceForHandle(handle);
    if (usesBuiltinFace(face)) {
        font.drawText(text, x, y, size, tint);
        return;
    }
    drawTextFace(face.?, text, x, y, size, tint);
}
