// stb_truetype implementation TU for the wgpu backend's TTF/OTF baker
// (`src/gfx/font_ttf.zig`'s `decodeFont`). Same vendored v1.26 header the
// bgfx backend ships (`labelle-bgfx/src/stb_truetype.h`).
//
// Zig 0.17 removed `@cImport`, and rather than pull the `translate_c`
// package into this backend for a dozen functions, `font_ttf.zig` declares
// the `stbtt_*` entry points it calls as plain `extern fn`s. The two
// structs whose layout Zig must agree on (`stbtt_packedchar`,
// `stbtt_kerningentry`) are trivial PODs, and the two it must NOT know
// the layout of (`stbtt_fontinfo`, `stbtt_pack_context`) are treated as
// opaque storage sized by the `labelle_stbtt_sizeof_*` getters below, so
// a header bump can never silently desync a hand-written Zig mirror.
//
// STBTT_STATIC is NOT set: Zig calls these symbols, so they need external
// linkage.
#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"

#include <stddef.h>

size_t labelle_stbtt_sizeof_fontinfo(void) { return sizeof(stbtt_fontinfo); }
size_t labelle_stbtt_sizeof_pack_context(void) { return sizeof(stbtt_pack_context); }
size_t labelle_stbtt_sizeof_packedchar(void) { return sizeof(stbtt_packedchar); }
size_t labelle_stbtt_sizeof_kerningentry(void) { return sizeof(stbtt_kerningentry); }
