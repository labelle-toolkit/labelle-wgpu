/// WebGPU gfx backend — satisfies the labelle-gfx Backend(Impl) contract.
/// Uses wgpu_native_zig (wgpu-native Zig bindings) for GPU rendering with
/// vertex batching.
///
/// This file is the public façade for the wgpu gfx backend. The
/// implementation is split across `gfx/` submodules to keep each concern
/// below the 1000-line ceiling enforced by labelle-assembler#188 (this
/// file was ~1710 lines before the split):
///
///   - `gfx/types.zig`     — value types (Texture, Color, …) + color
///                           constants + the ColorVertex/SpriteVertex
///                           vertex formats.
///   - `gfx/state.zig`     — screen / camera state + coordinate helpers.
///                           This is where the HiDPI/Retina TWO-SIZE
///                           model lives (physical `screen_w/h` vs. logical
///                           `design_w/h` + aspect-fit), ported from the
///                           bgfx backend (v0.42.0). `toNdcX/Y` map against
///                           the design canvas then aspect-fit into the
///                           physical framebuffer; `screenToDesign` maps
///                           physical input back to design space.
///   - `gfx/batch.zig`     — shape/sprite vertex+index batch state, the
///                           ordered draw-segment stream, and `consumeFrame`.
///   - `gfx/draw.zig`      — shape primitives (rect/circle/line/triangle/
///                           poly) + the textured-quad sprite draw.
///   - `gfx/texture.zig`   — texture-slot pool + image decode (PNG/BMP/TGA)
///                           + load/upload/unload + getTexturePixels.
///   - `gfx/font.zig`      — embedded 8x8 bitmap font + glyph atlas + drawText.
///   - `gfx/font_ttf.zig`  — TTF/OTF font-atlas seam (`.fonts` capability):
///                           stb_truetype bake (`decodeFont`), atlas upload as
///                           a bilinear-sampled texture (`uploadFontAtlas`),
///                           catalog-handle registry + `drawTextWithFont`.
///
/// Submodules are private file-system neighbours. The public surface is
/// consumed via `b.dependency("labelle_wgpu", ...).module("gfx")`, which
/// still points at this file.
// Contract-version tags (labelle-assembler#453 item 1). The assembler emits
// directional `@compileError` version asserts in the generated game's main.zig
// comparing these against labelle-core's `*_CONTRACT_VERSION` consts. v1 is the
// initial revision of each contract. wgpu satisfies BOTH the draw contract
// (shape + textured-sprite vertex batching) and the loader contract (PNG/BMP/TGA
// CPU decode + ASTC compressed upload + getTexturePixels).
pub const targets_draw_contract: u32 = 1;
pub const targets_loader_contract: u32 = 1;
const std = @import("std");

const types = @import("gfx/types.zig");
const state = @import("gfx/state.zig");
const batch = @import("gfx/batch.zig");
const draw = @import("gfx/draw.zig");
const texture = @import("gfx/texture.zig");
const font = @import("gfx/font.zig");
const font_ttf = @import("gfx/font_ttf.zig");

// ── Backend types ──────────────────────────────────────────────────────

pub const Texture = types.Texture;
pub const Color = types.Color;
pub const Rectangle = types.Rectangle;
pub const Vector2 = types.Vector2;
pub const Camera2D = types.Camera2D;

// ── Color constants ────────────────────────────────────────────────────

pub const white = types.white;
pub const black = types.black;
pub const red = types.red;
pub const green = types.green;
pub const blue = types.blue;
pub const transparent = types.transparent;

pub const color = types.color;

// ── Vertex types (consumed by the window submitter) ────────────────────

pub const ColorVertex = types.ColorVertex;
pub const SpriteVertex = types.SpriteVertex;

// ── State / coordinate model (HiDPI two-size) ──────────────────────────

pub const setScreenSize = state.setScreenSize;
// Physical↔design coordinate conversion for HiDPI input mapping. The
// camera's `framebufferToWorld` calls `screenToDesign` (guarded by
// `@hasDecl`) so mouse in framebuffer pixels maps to design space.
pub const screenToDesign = state.screenToDesign;
pub const designToPhysical = state.designToPhysical;
// Physical framebuffer size for `Game.framebufferSize()` (#8).
pub const physicalWidth = state.physicalWidth;
pub const physicalHeight = state.physicalHeight;
pub const getDesignWidth = state.getDesignWidth;
pub const getDesignHeight = state.getDesignHeight;
pub const setDesignSize = state.setDesignSize;
pub const beginMode2D = state.beginMode2D;
pub const endMode2D = state.endMode2D;
pub const getScreenWidth = state.getScreenWidth;
pub const getScreenHeight = state.getScreenHeight;
pub const screenToWorld = state.screenToWorld;
pub const worldToScreen = state.worldToScreen;

// ── Batch / frame consumption (Backend contract) ───────────────────────

pub const SegmentKind = batch.SegmentKind;
pub const DrawSegment = batch.DrawSegment;
pub const Frame = batch.Frame;
pub const resetShapeBatch = batch.resetShapeBatch;
pub const resetSpriteBatch = batch.resetSpriteBatch;
pub const consumeShapeBatch = batch.consumeShapeBatch;
pub const consumeSpriteBatch = batch.consumeSpriteBatch;
/// Backward-compatible alias for `consumeShapeBatch`.
pub const getShapeBatch = batch.consumeShapeBatch;
/// Backward-compatible alias for `consumeSpriteBatch`.
pub const getSpriteBatch = batch.consumeSpriteBatch;
pub const consumeFrame = batch.consumeFrame;

// ── Draw primitives (Backend contract) ─────────────────────────────────

pub const drawRectangleRec = draw.drawRectangleRec;
pub const drawCircle = draw.drawCircle;
pub const drawLine = draw.drawLine;
pub const drawTriangle = draw.drawTriangle;
pub const drawPolygon = draw.drawPolygon;
pub const drawPoly = draw.drawPoly;
pub const drawTexturePro = draw.drawTexturePro;

// ── Texture / Sprite rendering ─────────────────────────────────────────

pub const DecodedImage = texture.DecodedImage;
pub const TexturePixels = texture.TexturePixels;
pub const loadTexture = texture.loadTexture;
pub const decodeImage = texture.decodeImage;
pub const uploadTexture = texture.uploadTexture;
pub const unloadTexture = texture.unloadTexture;
pub const getTexturePixels = texture.getTexturePixels;
// GPU-compressed (ASTC) upload — the labelle-gfx `loadTextureFromMemory` seam
// dispatches to `isCompressed`/`uploadCompressed` via `@hasDecl` when the blob
// is compressed (#341). `getCompressedTexture` is read by the window submitter
// to build the ASTC wgpu texture lazily on the main thread.
pub const isCompressed = texture.isCompressed;
pub const uploadCompressed = texture.uploadCompressed;
// Header-only dims for the async asset-catalog adapter (engine#450), which
// splits worker-thread decode from main-thread upload and so can't use the
// synchronous seam — it reads dims here to set DecodedImage before upload.
pub const compressedDims = texture.compressedDims;
pub const CompressedTexture = texture.CompressedTexture;
pub const getCompressedTexture = texture.getCompressedTexture;

// ── Text rendering ─────────────────────────────────────────────────────

pub const drawText = font.drawText;

// Optional font-aware text draw (labelle-core#75). This exact decl name is
// what `core.hasFontAwareText` and labelle-gfx's `drawTextEntry` probe with
// `@hasDecl`. `null` / an unresolvable handle renders what `drawText` would.
pub const drawTextWithFont = font_ttf.drawTextWithFont;
pub const FontHandle = font_ttf.FontHandle;

// ── Font atlas surface (`.fonts` capability; labelle-gfx#258) ──────────
// `FontAtlas` + `decodeFont` + `uploadFontAtlas` + `unloadFontAtlas` at the
// backend ROOT opt this backend in to the font traits: the assembler's
// generated `FontBackendAdapter` `@hasDecl`-probes them (and reads the range
// element type off `FontBakeParams.ranges`) to bake a declared `.font`
// resource instead of returning `error.FontBackendNotImplemented`.
pub const CodepointRange = font_ttf.CodepointRange;
pub const Glyph = font_ttf.Glyph;
pub const CodepointEntry = font_ttf.CodepointEntry;
pub const KernPair = font_ttf.KernPair;
pub const FontBakeParams = font_ttf.FontBakeParams;
pub const DecodedFont = font_ttf.DecodedFont;
pub const FontAtlas = font_ttf.FontAtlas;
pub const decodeFont = font_ttf.decodeFont;
pub const uploadFontAtlas = font_ttf.uploadFontAtlas;
pub const unloadFontAtlas = font_ttf.unloadFontAtlas;

// Catalog font registry (labelle-bgfx#85, labelle-assembler#703): the adapter
// gates on BOTH being present and registers the packed engine `FontId` right
// after `uploadFontAtlas`, so `drawTextWithFont` can resolve it.
pub const registerCatalogFont = font_ttf.registerCatalogFont;
pub const unregisterCatalogFont = font_ttf.unregisterCatalogFont;

// ══════════════════════════════════════════════════════════════════════
// Tests — pure-CPU; no GPU needed. They drive the public façade surface so
// they exercise the same call paths real consumers use after the split.
// ══════════════════════════════════════════════════════════════════════

// Re-import the decode helpers + font internals the tests poke directly.
const decodePng = texture.decodePng;
const ensureFontAtlas = font.ensureFontAtlas;
const buildFontAtlasPixels = font.buildFontAtlasPixels;

// ── Ordered draw-segment tests ─────────────────────────────────────────
// Drive the draw API and assert consumeFrame() yields segments in
// submission order with correct index/quad ranges. No GPU needed.

test "draw segments: shape -> sprite -> shape preserves submission order" {
    // Clear any state leaked from a prior test in this process.
    _ = consumeFrame();
    setScreenSize(800, 600);
    setDesignSize(800, 600);

    const tex = Texture{ .id = 1, .width = 16, .height = 16 };

    // Shape (rect = 6 indices), then sprite (1 quad = 6 indices), then shape.
    drawRectangleRec(.{ .x = 0, .y = 0, .width = 10, .height = 10 }, white);
    drawTexturePro(tex, .{ .x = 0, .y = 0, .width = 16, .height = 16 }, .{ .x = 0, .y = 0, .width = 16, .height = 16 }, .{ .x = 0, .y = 0 }, 0, white);
    drawRectangleRec(.{ .x = 20, .y = 20, .width = 10, .height = 10 }, red);

    const frame = consumeFrame();

    try std.testing.expectEqual(@as(usize, 3), frame.segments.len);

    // Segment 0: shape, first 6 shape indices.
    try std.testing.expectEqual(SegmentKind.shape, frame.segments[0].kind);
    try std.testing.expectEqual(@as(u32, 0), frame.segments[0].index_start);
    try std.testing.expectEqual(@as(u32, 6), frame.segments[0].index_count);

    // Segment 1: sprite, first 6 sprite indices, quad 0.
    try std.testing.expectEqual(SegmentKind.sprite, frame.segments[1].kind);
    try std.testing.expectEqual(@as(u32, 0), frame.segments[1].index_start);
    try std.testing.expectEqual(@as(u32, 6), frame.segments[1].index_count);
    try std.testing.expectEqual(@as(u32, 0), frame.segments[1].quad_start);
    try std.testing.expectEqual(@as(u32, 1), frame.segments[1].quad_count);

    // Segment 2: shape, next 6 shape indices (offset 6, since the sprite
    // lives in a SEPARATE index buffer).
    try std.testing.expectEqual(SegmentKind.shape, frame.segments[2].kind);
    try std.testing.expectEqual(@as(u32, 6), frame.segments[2].index_start);
    try std.testing.expectEqual(@as(u32, 6), frame.segments[2].index_count);

    // Buffers: 2 shape rects = 8 verts / 12 indices; 1 sprite = 4 verts / 6
    // indices / 1 texture id.
    try std.testing.expectEqual(@as(usize, 8), frame.shape_vertices.len);
    try std.testing.expectEqual(@as(usize, 12), frame.shape_indices.len);
    try std.testing.expectEqual(@as(usize, 4), frame.sprite_vertices.len);
    try std.testing.expectEqual(@as(usize, 6), frame.sprite_indices.len);
    try std.testing.expectEqual(@as(usize, 1), frame.sprite_texture_ids.len);
    try std.testing.expectEqual(@as(u32, 1), frame.sprite_texture_ids[0]);
}

test "draw segments: consecutive same-kind draws coalesce into one segment" {
    _ = consumeFrame();
    setScreenSize(800, 600);
    setDesignSize(800, 600);

    const tex = Texture{ .id = 2, .width = 16, .height = 16 };

    // sprite, sprite, shape: the two sprites must merge into one segment.
    drawTexturePro(tex, .{ .x = 0, .y = 0, .width = 16, .height = 16 }, .{ .x = 0, .y = 0, .width = 16, .height = 16 }, .{ .x = 0, .y = 0 }, 0, white);
    drawTexturePro(tex, .{ .x = 0, .y = 0, .width = 16, .height = 16 }, .{ .x = 16, .y = 0, .width = 16, .height = 16 }, .{ .x = 0, .y = 0 }, 0, white);
    drawRectangleRec(.{ .x = 0, .y = 0, .width = 10, .height = 10 }, white);

    const frame = consumeFrame();

    try std.testing.expectEqual(@as(usize, 2), frame.segments.len);

    // Segment 0: one sprite segment spanning both quads.
    try std.testing.expectEqual(SegmentKind.sprite, frame.segments[0].kind);
    try std.testing.expectEqual(@as(u32, 0), frame.segments[0].index_start);
    try std.testing.expectEqual(@as(u32, 12), frame.segments[0].index_count);
    try std.testing.expectEqual(@as(u32, 0), frame.segments[0].quad_start);
    try std.testing.expectEqual(@as(u32, 2), frame.segments[0].quad_count);

    // Segment 1: the trailing shape.
    try std.testing.expectEqual(SegmentKind.shape, frame.segments[1].kind);
    try std.testing.expectEqual(@as(u32, 0), frame.segments[1].index_start);
    try std.testing.expectEqual(@as(u32, 6), frame.segments[1].index_count);
}

test "drawPolygon: fans rim points into shape indices" {
    _ = consumeFrame();
    setScreenSize(800, 600);
    setDesignSize(800, 600);

    // 5 rim points -> 5 shape verts, (5-2)=3 fan triangles -> 9 indices.
    const pts = [_]Vector2{
        .{ .x = 10, .y = 10 },
        .{ .x = 30, .y = 10 },
        .{ .x = 40, .y = 30 },
        .{ .x = 25, .y = 45 },
        .{ .x = 10, .y = 30 },
    };
    drawPolygon(&pts, white);

    const frame = consumeFrame();
    try std.testing.expectEqual(@as(usize, 1), frame.segments.len);
    try std.testing.expectEqual(SegmentKind.shape, frame.segments[0].kind);
    try std.testing.expectEqual(@as(u32, 9), frame.segments[0].index_count);
    try std.testing.expectEqual(@as(usize, 5), frame.shape_vertices.len);
    try std.testing.expectEqual(@as(usize, 9), frame.shape_indices.len);
}

test "draw segments: consumeFrame resets the segment list exactly once" {
    _ = consumeFrame();
    drawRectangleRec(.{ .x = 0, .y = 0, .width = 10, .height = 10 }, white);
    const first = consumeFrame();
    try std.testing.expectEqual(@as(usize, 1), first.segments.len);

    // Next frame starts empty — no leakage.
    const second = consumeFrame();
    try std.testing.expectEqual(@as(usize, 0), second.segments.len);
    try std.testing.expectEqual(@as(usize, 0), second.shape_indices.len);
    try std.testing.expectEqual(@as(usize, 0), second.sprite_indices.len);
}

// ── HiDPI two-size coordinate-model tests ──────────────────────────────
// Verify the new design/physical aspect-fit: with design == physical and
// 1:1 aspect the fit scale is identity (so NDC math is unchanged from the
// old single-size model); a Retina-style 2x physical surface keeps the
// design mapping (fit scale stays identity when aspect ratios match) so
// content fills the framebuffer rather than the top-left quarter.

test "state: equal design/physical keeps identity NDC mapping" {
    setDesignSize(800, 600);
    setScreenSize(800, 600);
    // Design space getters report the LOGICAL canvas (resolution-independent).
    try std.testing.expectEqual(@as(i32, 800), getScreenWidth());
    try std.testing.expectEqual(@as(i32, 600), getScreenHeight());
    try std.testing.expectEqual(@as(i32, 800), getDesignWidth());
    try std.testing.expectEqual(@as(i32, 600), getDesignHeight());
    // A point at the design-canvas center maps to NDC origin.
    _ = consumeFrame();
    drawRectangleRec(.{ .x = 400, .y = 300, .width = 0, .height = 0 }, white);
    const frame = consumeFrame();
    // First vertex of the (degenerate) rect is at (400,300) -> NDC (0,0).
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), frame.shape_vertices[0].position[0], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), frame.shape_vertices[0].position[1], 1e-5);
}

test "state: Retina 2x physical surface keeps design mapping (no top-left quarter)" {
    // Logical 800x600 game on a 1600x1200 physical Retina framebuffer.
    // Aspect ratios match, so fit scale is identity and the design canvas
    // fills the whole framebuffer — the design-center still maps to NDC 0,
    // and the design corners map to the NDC corners (-1..1), NOT to the
    // top-left quarter as the old single-size model would have produced.
    setDesignSize(800, 600);
    setScreenSize(1600, 1200);
    _ = consumeFrame();
    // Design-space corners: top-left (0,0) and bottom-right (800,600).
    drawRectangleRec(.{ .x = 0, .y = 0, .width = 800, .height = 600 }, white);
    const frame = consumeFrame();
    // Vertex 0 = top-left (0,0) -> NDC (-1, +1); vertex 2 = bottom-right
    // (800,600) -> NDC (+1, -1). Full-screen coverage, not a quarter.
    try std.testing.expectApproxEqAbs(@as(f32, -1.0), frame.shape_vertices[0].position[0], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), frame.shape_vertices[0].position[1], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), frame.shape_vertices[2].position[0], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, -1.0), frame.shape_vertices[2].position[1], 1e-5);
}

test "state: screenToDesign maps physical edges to design edges on HiDPI (#331)" {
    // 800x600 design on a 1600x1200 (2x) surface (fit==1, design fills it).
    // EDGES — not just the center — must map correctly: the old design-space
    // bar formula returned (-400,-300) for the top-left, drifting clicks.
    setDesignSize(800, 600);
    setScreenSize(1600, 1200);
    const tl = screenToDesign(0, 0);
    try std.testing.expectApproxEqAbs(@as(f32, 0), tl.x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 0), tl.y, 1e-3);
    const br = screenToDesign(1600, 1200);
    try std.testing.expectApproxEqAbs(@as(f32, 800), br.x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 600), br.y, 1e-3);
    const c = screenToDesign(800, 600);
    try std.testing.expectApproxEqAbs(@as(f32, 400), c.x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 300), c.y, 1e-3);
}

test "state: screenToDesign and designToPhysical round-trip incl. letterbox (#331)" {
    setDesignSize(800, 600);
    setScreenSize(2000, 1000); // wider -> pillarbox; fit_x != fit_y; screen != design
    const samples = [_][2]f32{ .{ 0, 0 }, .{ 2000, 1000 }, .{ 1000, 500 }, .{ 500, 250 }, .{ 1750, 800 } };
    for (samples) |s| {
        const d = screenToDesign(s[0], s[1]);
        const p = designToPhysical(.{ .x = d.x, .y = d.y });
        try std.testing.expectApproxEqAbs(s[0], p.x, 1e-2);
        try std.testing.expectApproxEqAbs(s[1], p.y, 1e-2);
    }
}

test "state: physicalWidth/physicalHeight report the framebuffer, not the design (#8)" {
    setDesignSize(800, 600);
    setScreenSize(1600, 1200);
    try std.testing.expectEqual(@as(i32, 1600), physicalWidth());
    try std.testing.expectEqual(@as(i32, 1200), physicalHeight());
    try std.testing.expectEqual(@as(i32, 800), getDesignWidth());
}

// ── PNG decoder tests ──────────────────────────────────────────────────
// Each fixture is a real PNG (produced by zlib + the PNG spec, see the
// generator in PR #293's history) embedded as a byte array so the test
// is self-contained and exercises the full sniff → inflate → unfilter →
// RGBA8 pipeline.

test "decodePng: 2x2 truecolor+alpha (filter None)" {
    // Pixels (row-major): (255,0,0,255) (0,255,0,128) / (0,0,255,255) (255,255,0,64)
    const png_rgba_2x2 = [_]u8{ 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x02, 0x08, 0x06, 0x00, 0x00, 0x00, 0x72, 0xb6, 0x0d, 0x24, 0x00, 0x00, 0x00, 0x16, 0x49, 0x44, 0x41, 0x54, 0x78, 0xda, 0x63, 0xf8, 0xcf, 0xc0, 0xf0, 0x1f, 0x08, 0x1b, 0x18, 0x80, 0x34, 0x10, 0x30, 0x38, 0x00, 0x00, 0x42, 0x15, 0x07, 0xba, 0x58, 0x65, 0x3e, 0xfa, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82 };
    const img = decodePng(&png_rgba_2x2, std.testing.allocator) orelse return error.DecodeFailed;
    defer std.testing.allocator.free(img.pixels);
    try std.testing.expectEqual(@as(u32, 2), img.width);
    try std.testing.expectEqual(@as(u32, 2), img.height);
    const want = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 255, 255, 255, 0, 64 };
    try std.testing.expectEqualSlices(u8, &want, img.pixels);
}

test "decodePng: 3x1 truecolor RGB with Sub filter" {
    // Pixels: (10,20,30) (40,60,80) (200,100,50), all alpha padded to 255.
    const png_rgb_sub_3x1 = [_]u8{ 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00, 0x00, 0x94, 0x82, 0x83, 0xe3, 0x00, 0x00, 0x00, 0x12, 0x49, 0x44, 0x41, 0x54, 0x78, 0xda, 0x63, 0xe4, 0x12, 0x91, 0x93, 0xd3, 0x30, 0x5a, 0xa0, 0xf1, 0x08, 0x00, 0x07, 0x36, 0x02, 0x60, 0x4d, 0x9d, 0x20, 0xcd, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82 };
    const img = decodePng(&png_rgb_sub_3x1, std.testing.allocator) orelse return error.DecodeFailed;
    defer std.testing.allocator.free(img.pixels);
    try std.testing.expectEqual(@as(u32, 3), img.width);
    try std.testing.expectEqual(@as(u32, 1), img.height);
    const want = [_]u8{ 10, 20, 30, 255, 40, 60, 80, 255, 200, 100, 50, 255 };
    try std.testing.expectEqualSlices(u8, &want, img.pixels);
}

test "decodePng: 2x2 indexed palette with tRNS alpha" {
    // Palette: idx0=red(255,0,0) a=255, idx1=green(0,255,0) a=128.
    // Indices row-major: 0,1 / 1,0
    const png_indexed_2x2 = [_]u8{ 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x02, 0x08, 0x03, 0x00, 0x00, 0x00, 0x45, 0x68, 0xfd, 0x16, 0x00, 0x00, 0x00, 0x06, 0x50, 0x4c, 0x54, 0x45, 0xff, 0x00, 0x00, 0x00, 0xff, 0x00, 0xd2, 0x87, 0xef, 0x71, 0x00, 0x00, 0x00, 0x02, 0x74, 0x52, 0x4e, 0x53, 0xff, 0x80, 0x08, 0x0f, 0xb3, 0x6a, 0x00, 0x00, 0x00, 0x0c, 0x49, 0x44, 0x41, 0x54, 0x78, 0xda, 0x63, 0x60, 0x60, 0x04, 0x42, 0x00, 0x00, 0x0c, 0x00, 0x03, 0x15, 0x9e, 0x18, 0xfc, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82 };
    const img = decodePng(&png_indexed_2x2, std.testing.allocator) orelse return error.DecodeFailed;
    defer std.testing.allocator.free(img.pixels);
    try std.testing.expectEqual(@as(u32, 2), img.width);
    try std.testing.expectEqual(@as(u32, 2), img.height);
    const want = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 128, 0, 255, 0, 128, 255, 0, 0, 255 };
    try std.testing.expectEqualSlices(u8, &want, img.pixels);
}

test "decodePng: 1x2 grayscale+alpha with Up filter" {
    // Row0 (gray=100, a=255), Row1 (gray=50, a=128); row1 uses Up filter.
    const png_gray_alpha_up_1x2 = [_]u8{ 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x02, 0x08, 0x04, 0x00, 0x00, 0x00, 0x33, 0x88, 0x7e, 0xac, 0x00, 0x00, 0x00, 0x0e, 0x49, 0x44, 0x41, 0x54, 0x78, 0xda, 0x63, 0x48, 0xf9, 0xcf, 0x74, 0xae, 0x11, 0x00, 0x08, 0x19, 0x02, 0xb5, 0xd5, 0xbb, 0x84, 0x9c, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82 };
    const img = decodePng(&png_gray_alpha_up_1x2, std.testing.allocator) orelse return error.DecodeFailed;
    defer std.testing.allocator.free(img.pixels);
    try std.testing.expectEqual(@as(u32, 1), img.width);
    try std.testing.expectEqual(@as(u32, 2), img.height);
    const want = [_]u8{ 100, 100, 100, 255, 50, 50, 50, 128 };
    try std.testing.expectEqualSlices(u8, &want, img.pixels);
}

test "decodePng: rejects non-PNG and routes through decodeImage" {
    const not_png = [_]u8{ 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08 };
    try std.testing.expect(decodePng(&not_png, std.testing.allocator) == null);

    // decodeImage should dispatch a real PNG to the PNG decoder.
    const png_rgba_2x2 = [_]u8{ 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x02, 0x08, 0x06, 0x00, 0x00, 0x00, 0x72, 0xb6, 0x0d, 0x24, 0x00, 0x00, 0x00, 0x16, 0x49, 0x44, 0x41, 0x54, 0x78, 0xda, 0x63, 0xf8, 0xcf, 0xc0, 0xf0, 0x1f, 0x08, 0x1b, 0x18, 0x80, 0x34, 0x10, 0x30, 0x38, 0x00, 0x00, 0x42, 0x15, 0x07, 0xba, 0x58, 0x65, 0x3e, 0xfa, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82 };
    const img = try decodeImage("", &png_rgba_2x2, std.testing.allocator);
    defer std.testing.allocator.free(img.pixels);
    try std.testing.expectEqual(@as(u32, 2), img.width);
}

// ── Glyph-atlas text tests ─────────────────────────────────────────────
// Pure-CPU: drive drawText and inspect the sprite batch / segments / atlas
// pixels. No GPU needed.

test "drawText: emits one sprite quad per non-space printable glyph" {
    _ = consumeFrame();
    setScreenSize(800, 600);
    setDesignSize(800, 600);

    const atlas_id = ensureFontAtlas();
    try std.testing.expect(atlas_id != 0);

    drawText("Hi", 10, 10, 16, white);

    const frame = consumeFrame();

    // "Hi" = 2 non-space printable glyphs -> 2 sprite quads (4 verts / 6
    // indices each), all tagged with the atlas texture id.
    try std.testing.expectEqual(@as(usize, 2), frame.sprite_texture_ids.len);
    try std.testing.expectEqual(atlas_id, frame.sprite_texture_ids[0]);
    try std.testing.expectEqual(atlas_id, frame.sprite_texture_ids[1]);
    try std.testing.expectEqual(@as(usize, 8), frame.sprite_vertices.len);
    try std.testing.expectEqual(@as(usize, 12), frame.sprite_indices.len);
    // Text emits zero shape geometry now.
    try std.testing.expectEqual(@as(usize, 0), frame.shape_vertices.len);

    // The two coalesce into a single ordered sprite segment.
    try std.testing.expectEqual(@as(usize, 1), frame.segments.len);
    try std.testing.expectEqual(SegmentKind.sprite, frame.segments[0].kind);
    try std.testing.expectEqual(@as(u32, 12), frame.segments[0].index_count);
    try std.testing.expectEqual(@as(u32, 2), frame.segments[0].quad_count);
}

test "drawText: space emits no quad but advances the cursor" {
    _ = consumeFrame();
    setScreenSize(800, 600);
    setDesignSize(800, 600);
    _ = ensureFontAtlas();

    // NOTE: consumeFrame returns slices into the SAME global vertex buffer,
    // so a later drawText overwrites an earlier frame's slice. Capture the
    // few values we need immediately after each consume, before drawing again.

    // "AB" = 2 glyphs; "A B" = 3 chars but the space emits no quad -> still 2.
    drawText("AB", 0, 0, 16, white);
    const f1 = consumeFrame();
    try std.testing.expectEqual(@as(usize, 2), f1.sprite_texture_ids.len);
    // Both strings put glyph 'A' at x=0 (quad 0 TL = sprite_vertices[0]) and
    // 'B' at quad 1 TL = sprite_vertices[4]. Gap between them, in NDC.
    const a_left_f1 = f1.sprite_vertices[0].position[0];
    const gap_f1 = f1.sprite_vertices[4].position[0] - a_left_f1;

    drawText("A B", 0, 0, 16, white);
    const f2 = consumeFrame();
    try std.testing.expectEqual(@as(usize, 2), f2.sprite_texture_ids.len);
    const a_left_f2 = f2.sprite_vertices[0].position[0];
    const gap_f2 = f2.sprite_vertices[4].position[0] - a_left_f2;

    // 'A' starts at the same place in both strings.
    try std.testing.expectApproxEqAbs(a_left_f1, a_left_f2, 1e-5);
    // The space advanced the cursor: 'B' sits one extra glyph_w further
    // right in "A B" than in "AB", so the gap is exactly doubled. Ratio is
    // screen-size independent.
    try std.testing.expect(gap_f1 > 0);
    try std.testing.expectApproxEqAbs(2 * gap_f1, gap_f2, 1e-5);
}

test "buildFontAtlasPixels: coverage alpha set where glyph bit is set, padding transparent" {
    var pixels: [font.atlas_w * font.atlas_h * 4]u8 = undefined;
    buildFontAtlasPixels(&pixels);

    // 'A' (0x41) glyph row 0 = 0x18 = 0b00011000 -> set bits at columns 3,4.
    const gi: usize = 0x41 - 0x20;
    const cell_col = gi % font.atlas_cols;
    const cell_row = gi / font.atlas_cols;
    const ox = cell_col * font.atlas_cell_w + font.atlas_pad;
    const oy = cell_row * font.atlas_cell_h + font.atlas_pad;

    // Set texel (row 0, col 3): white RGB + alpha 255.
    {
        const idx = ((oy + 0) * font.atlas_w + (ox + 3)) * 4;
        try std.testing.expectEqual(@as(u8, 255), pixels[idx + 0]);
        try std.testing.expectEqual(@as(u8, 255), pixels[idx + 1]);
        try std.testing.expectEqual(@as(u8, 255), pixels[idx + 2]);
        try std.testing.expectEqual(@as(u8, 255), pixels[idx + 3]);
    }
    // Clear texel (row 0, col 0): fully transparent.
    {
        const idx = ((oy + 0) * font.atlas_w + (ox + 0)) * 4;
        try std.testing.expectEqual(@as(u8, 0), pixels[idx + 3]);
    }
    // Padding texel just left of the glyph's inner origin: fully transparent.
    {
        const idx = (oy * font.atlas_w + (ox - 1)) * 4;
        try std.testing.expectEqual(@as(u8, 0), pixels[idx + 0]);
        try std.testing.expectEqual(@as(u8, 0), pixels[idx + 3]);
    }
}

// ── TTF font-atlas tests (`.fonts` capability) ─────────────────────────
// Pure-CPU: stb_truetype bakes on the host, the atlas lands in a texture
// slot (no GPU — the window submitter uploads lazily), and drawTextWithFont
// is asserted through the sprite batch it appends to.
//
// Roboto Medium (Apache-2.0, `tests/fixtures/Roboto-Medium.LICENSE.txt`) is
// wired by build.zig as the anonymous import `roboto_ttf` ONLY on the test
// module, so the fixture stays out of the shipped `src/` tree.

const roboto_ttf = @embedFile("roboto_ttf");

fn freeDecodedFont(allocator: std.mem.Allocator, d: DecodedFont) void {
    allocator.free(d.bitmap);
    allocator.free(d.glyphs);
    allocator.free(d.codepoint_index);
    allocator.free(d.kerning);
}

const QuadSink = struct {
    quads: [64]font_ttf.GlyphQuad = undefined,
    count: usize = 0,

    fn emit(ctx: *anyopaque, q: font_ttf.GlyphQuad) void {
        const self: *QuadSink = @ptrCast(@alignCast(ctx));
        if (self.count < self.quads.len) self.quads[self.count] = q;
        self.count += 1;
    }
};

fn faceFromDecoded(d: DecodedFont, texture_id: u32) font_ttf.FontFace {
    return .{
        .atlas = .{
            .texture_id = texture_id,
            .width = d.width,
            .height = d.height,
            .ascent = d.ascent,
            .descent = d.descent,
            .line_gap = d.line_gap,
            .line_height = d.line_height,
        },
        .glyphs = d.glyphs,
        .codepoint_index = d.codepoint_index,
        .kerning = d.kerning,
    };
}

test "font: Zig mirrors of stbtt_packedchar / stbtt_kerningentry match the C layout" {
    try std.testing.expect(font_ttf.stbLayoutMatches());
}

test "font: the backend root exposes every decl the font seam probes" {
    inline for (.{
        "FontAtlas",           "DecodedFont",           "FontBakeParams",   "CodepointRange",
        "Glyph",               "CodepointEntry",        "KernPair",         "decodeFont",
        "uploadFontAtlas",     "unloadFontAtlas",       "drawTextWithFont", "FontHandle",
        "registerCatalogFont", "unregisterCatalogFont",
    }) |name| {
        try std.testing.expect(@hasDecl(@This(), name));
    }
    // The assembler's adapter reads the range element type off the field.
    const Range = @typeInfo(@FieldType(FontBakeParams, "ranges")).pointer.child;
    try std.testing.expect(Range == CodepointRange);
}

test "font: decodeFont rejects empty data, a zero-sized atlas and garbage" {
    const params = FontBakeParams{};
    try std.testing.expectError(error.FontDecodeFailed, decodeFont("ttf", &.{}, &params, std.testing.allocator));
    const zero = FontBakeParams{ .atlas_width = 0, .atlas_height = 128 };
    try std.testing.expectError(error.FontDecodeFailed, decodeFont("ttf", "not-a-real-ttf", &zero, std.testing.allocator));
    var garbage: [1024]u8 = undefined;
    for (&garbage, 0..) |*b, i| b.* = @truncate(i);
    try std.testing.expectError(error.FontDecodeFailed, decodeFont("ttf", &garbage, &params, std.testing.allocator));
}

test "font: decodeFont bakes a real TTF (atlas dims, sorted index, metrics, coverage)" {
    const params = FontBakeParams{ .pixel_height = 32, .atlas_width = 256, .atlas_height = 256 };
    const d = try decodeFont("ttf", roboto_ttf, &params, std.testing.allocator);
    defer freeDecodedFont(std.testing.allocator, d);

    try std.testing.expectEqual(@as(u32, 256), d.width);
    try std.testing.expectEqual(@as(usize, 256 * 256), d.bitmap.len);
    try std.testing.expectEqual(@as(usize, 95), d.glyphs.len);
    for (d.codepoint_index, 0..) |entry, i| {
        try std.testing.expectEqual(@as(u32, 0x20) + @as(u32, @intCast(i)), entry.codepoint);
        try std.testing.expectEqual(@as(u32, @intCast(i)), entry.glyph_index);
    }
    try std.testing.expect(d.ascent > 0 and d.descent < 0);
    try std.testing.expectApproxEqAbs(@as(f32, 32), d.ascent - d.descent, 0.01);
    try std.testing.expectApproxEqAbs(d.ascent - d.descent + d.line_gap, d.line_height, 0.001);

    const space = d.glyphs[font_ttf.glyphIndexFor(d.codepoint_index, ' ').?];
    try std.testing.expectEqual(space.u0, space.u1);
    try std.testing.expect(space.advance > 0);

    const a = d.glyphs[font_ttf.glyphIndexFor(d.codepoint_index, 'A').?];
    try std.testing.expect(a.u1 > a.u0 and a.v1 - a.v0 >= 16 and a.yoff < 0);
    const i_adv = d.glyphs[font_ttf.glyphIndexFor(d.codepoint_index, 'i').?].advance;
    const w_adv = d.glyphs[font_ttf.glyphIndexFor(d.codepoint_index, 'W').?].advance;
    try std.testing.expect(i_adv < w_adv);
    for (d.glyphs) |g| try std.testing.expect(g.u1 <= 256 and g.v1 <= 256);

    var lit: usize = 0;
    var row: usize = a.v0;
    while (row < a.v1) : (row += 1) {
        var col: usize = a.u0;
        while (col < a.u1) : (col += 1) {
            if (d.bitmap[row * 256 + col] > 0) lit += 1;
        }
    }
    try std.testing.expect(lit > 0);
}

test "font: decodeFont honors non-contiguous ranges, the empty default and FontAtlasTooSmall" {
    const two = FontBakeParams{
        .ranges = &.{ .{ .first = '0', .last = '9' + 1 }, .{ .first = 'A', .last = 'Z' + 1 } },
        .atlas_width = 128,
        .atlas_height = 128,
    };
    const d = try decodeFont("ttf", roboto_ttf, &two, std.testing.allocator);
    defer freeDecodedFont(std.testing.allocator, d);
    try std.testing.expectEqual(@as(usize, 36), d.glyphs.len);
    try std.testing.expectEqual(@as(?u32, 10), font_ttf.glyphIndexFor(d.codepoint_index, 'A'));
    try std.testing.expectEqual(@as(?u32, null), font_ttf.glyphIndexFor(d.codepoint_index, ':'));

    const empty = FontBakeParams{ .ranges = &.{}, .atlas_width = 128, .atlas_height = 128 };
    const e = try decodeFont("ttf", roboto_ttf, &empty, std.testing.allocator);
    defer freeDecodedFont(std.testing.allocator, e);
    try std.testing.expectEqual(@as(usize, 95), e.glyphs.len);

    const tiny = FontBakeParams{ .pixel_height = 32, .atlas_width = 32, .atlas_height = 32 };
    try std.testing.expectError(error.FontAtlasTooSmall, decodeFont("ttf", roboto_ttf, &tiny, std.testing.allocator));
}

test "font: layoutText walks UTF-8, skips blanks and keeps quads inside the atlas" {
    const params = FontBakeParams{ .pixel_height = 16, .ranges = &.{.{ .first = 0x20, .last = 0x100 }} };
    const d = try decodeFont("ttf", roboto_ttf, &params, std.testing.allocator);
    defer freeDecodedFont(std.testing.allocator, d);
    const face = faceFromDecoded(d, 1);

    // 13 codepoints (two of them 2-byte UTF-8), one space: 12 quads.
    var sink = QuadSink{};
    font_ttf.layoutText(face, "¡Tengo sueño!", 0, 0, 16, &QuadSink.emit, &sink);
    try std.testing.expectEqual(@as(usize, 12), sink.count);

    var prev_x: f32 = -std.math.inf(f32);
    for (sink.quads[0..sink.count]) |q| {
        try std.testing.expect(q.x0 >= prev_x);
        prev_x = q.x0;
        try std.testing.expect(q.u0 >= 0 and q.u1 <= 1 and q.v0 >= 0 and q.v1 <= 1);
    }

    // Doubling the size doubles the advance.
    const w16 = font_ttf.measureText(face, "Hello", 16);
    const w32 = font_ttf.measureText(face, "Hello", 32);
    try std.testing.expect(w16 > 0);
    try std.testing.expectApproxEqAbs(2 * w16, w32, 0.01);
}

test "font: decodeFont rejects truncated font data before stb reads it" {
    const params = FontBakeParams{};
    // One zero byte (Codex repro: overflowed in stbtt_GetFontOffsetForIndex).
    try std.testing.expectError(error.FontDecodeFailed, decodeFont("ttf", &[_]u8{0}, &params, std.testing.allocator));
    // A valid header whose table directory / tables run past the end.
    try std.testing.expect(font_ttf.sfntLooksSane(roboto_ttf));
    for ([_]usize{ 4, 12, 64, roboto_ttf.len / 2, roboto_ttf.len - 1 }) |n| {
        try std.testing.expect(!font_ttf.sfntLooksSane(roboto_ttf[0..n]));
        try std.testing.expectError(error.FontDecodeFailed, decodeFont("ttf", roboto_ttf[0..n], &params, std.testing.allocator));
    }
}

test "font: GPOS-only kerning (Roboto) is baked into kern pairs" {
    const params = FontBakeParams{ .pixel_height = 32, .atlas_width = 256, .atlas_height = 256 };
    const d = try decodeFont("ttf", roboto_ttf, &params, std.testing.allocator);
    defer freeDecodedFont(std.testing.allocator, d);
    try std.testing.expect(d.kerning.len > 0);
    try std.testing.expect(font_ttf.kernAdvance(d.kerning, 'A', 'V') < 0);
    try std.testing.expect(font_ttf.kernAdvance(d.kerning, 'T', 'o') < 0);
    // Kerning tightens "AV" relative to the sum of the two advances.
    const face = faceFromDecoded(d, 1);
    const a = d.glyphs[font_ttf.glyphIndexFor(d.codepoint_index, 'A').?].advance;
    const v = d.glyphs[font_ttf.glyphIndexFor(d.codepoint_index, 'V').?].advance;
    try std.testing.expect(font_ttf.measureText(face, "AV", 32) < a + v);
}

test "font: nextCodepoint decodes UTF-8 and maps bad bytes to U+FFFD" {
    const s = "Añ\xff€";
    var i: usize = 0;
    try std.testing.expectEqual(@as(u32, 'A'), font_ttf.nextCodepoint(s, &i));
    try std.testing.expectEqual(@as(u32, 0xF1), font_ttf.nextCodepoint(s, &i));
    try std.testing.expectEqual(@as(u32, 0xFFFD), font_ttf.nextCodepoint(s, &i));
    try std.testing.expectEqual(@as(u32, 0x20AC), font_ttf.nextCodepoint(s, &i));
    try std.testing.expectEqual(s.len, i);
    // Truncated multi-byte sequence advances one byte at a time.
    var j: usize = 0;
    try std.testing.expectEqual(@as(u32, 0xFFFD), font_ttf.nextCodepoint("\xe2\x82", &j));
    try std.testing.expectEqual(@as(usize, 1), j);
}

test "font: upload -> register -> drawTextWithFont -> unregister -> unload" {
    font_ttf.metrics_allocator = std.testing.allocator;
    defer font_ttf.metrics_allocator = std.heap.page_allocator;
    defer font_ttf.releaseAllCatalogFonts();

    _ = consumeFrame();
    setScreenSize(800, 600);
    setDesignSize(800, 600);
    const builtin_atlas = ensureFontAtlas();

    const params = FontBakeParams{ .pixel_height = 24, .atlas_width = 256, .atlas_height = 256 };
    const d = try decodeFont("ttf", roboto_ttf, &params, std.testing.allocator);
    const atlas = uploadFontAtlas(d) catch |err| {
        freeDecodedFont(std.testing.allocator, d);
        return err;
    };
    // The caller frees the decoded slices right after upload; the backend
    // must have kept its own copy of the metrics.
    freeDecodedFont(std.testing.allocator, d);

    try std.testing.expect(atlas.texture_id != 0);
    try std.testing.expect(atlas.texture_id != builtin_atlas);
    const px = getTexturePixels(atlas.texture_id) orelse return error.AtlasNotRegistered;
    try std.testing.expectEqual(@as(u32, 256), px.width);
    try std.testing.expect(px.linear); // bilinear sampler for antialiased coverage
    try std.testing.expectEqual(@as(usize, 256 * 256 * 4), px.pixels.len);
    try std.testing.expectEqual(@as(u8, 255), px.pixels[0]); // white RGB
    try std.testing.expectEqual(@as(u8, 0), px.pixels[3]); // corner texel: no coverage

    const handle: FontHandle = 3 | (1 << 16);
    registerCatalogFont(handle, atlas);

    // "Hi!" through the baked face: 3 quads on the atlas texture.
    drawTextWithFont("Hi!", 10, 10, 24, white, handle);
    {
        const frame = consumeFrame();
        try std.testing.expectEqual(@as(usize, 3), frame.sprite_texture_ids.len);
        for (frame.sprite_texture_ids) |id| try std.testing.expectEqual(atlas.texture_id, id);
        try std.testing.expectEqual(@as(usize, 1), frame.segments.len);
    }

    // A different generation of the same slot index must NOT resolve.
    drawTextWithFont("Hi", 10, 10, 24, white, 3 | (2 << 16));
    {
        const frame = consumeFrame();
        try std.testing.expectEqual(@as(usize, 2), frame.sprite_texture_ids.len);
        try std.testing.expectEqual(builtin_atlas, frame.sprite_texture_ids[0]);
    }

    // null = built-in face.
    drawTextWithFont("Hi", 10, 10, 24, white, null);
    try std.testing.expectEqual(builtin_atlas, consumeFrame().sprite_texture_ids[0]);

    unregisterCatalogFont(handle);
    drawTextWithFont("Hi", 10, 10, 24, white, handle);
    try std.testing.expectEqual(builtin_atlas, consumeFrame().sprite_texture_ids[0]);

    unloadFontAtlas(atlas);
    try std.testing.expect(getTexturePixels(atlas.texture_id) == null);
    // Idempotent / invalid atlas is a no-op.
    unloadFontAtlas(atlas);
    unloadFontAtlas(.{ .texture_id = 0, .width = 0, .height = 0, .ascent = 0, .descent = 0, .line_gap = 0, .line_height = 0 });
}

test "font: uploadFontAtlas rejects a bitmap that does not match its dimensions" {
    var bitmap: [3]u8 = @splat(0);
    const bad = DecodedFont{
        .bitmap = &bitmap,
        .width = 2,
        .height = 2,
        .glyphs = &.{},
        .codepoint_index = &.{},
        .ascent = 1,
        .descent = 0,
        .line_gap = 0,
        .line_height = 1,
        .kerning = &.{},
    };
    try std.testing.expectError(error.FontUploadFailed, uploadFontAtlas(bad));
}
