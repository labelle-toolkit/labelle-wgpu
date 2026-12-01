/// WebGPU audio backend — satisfies the engine AudioInterface(Impl) contract
/// and the audio-loader seam (`decodeAudio` / `uploadSound` / `unloadSound`).
///
/// A thin adapter over the shared `labelle-audio` package (pluggable-backends
/// RFC, Phase 2): the PCM mixer, slot management and WAV decode live in
/// `labelle_audio.Mixer`, the OGG (stb_vorbis) / MP3 (dr_mp3) decoders and the
/// resampler in `labelle-audio-decode`.
///
/// ## Output device
///
/// WebGPU has no audio API, so the sink is a miniaudio playback device (see
/// `src/audio_device.zig` / `src/audio_device.c`) — the same library, version
/// and s16 / 2 ch / 48 kHz format labelle-bgfx, the other GLFW backend, uses.
/// The device's audio thread pulls the mix; the device opens lazily on the
/// first load/play. Without audio hardware (headless CI) the open fails once
/// with a warning and the mixer keeps working silently.
///
/// On the web (wasm32-emscripten) the same `audio_device.c` is compiled with
/// only miniaudio's Web Audio backend (a ScriptProcessorNode on the main
/// thread, as labelle-bgfx's web build does), so no AudioWorklet,
/// SharedArrayBuffer or COOP/COEP headers are needed. Browsers keep the
/// AudioContext suspended until a user gesture; miniaudio resumes it on the
/// first click/touch/key press.
///
/// Before this, the adapter used `Mixer(NullSink)`: `NullSink` never invokes
/// the mix callback and nothing called `mixOutput`, so wgpu produced no sound.
///
/// Unit tests (`builtin.is_test`) still use `NullSink`, so `zig build test`
/// never opens a real device; the `audio-probe` build step exercises it.
///
/// ## Sample rate
///
/// The mixer does not resample, so everything is converted to the device rate
/// (48 kHz) before it reaches the mixer: `decodeAudio` resamples on the asset
/// worker, `uploadSound` resamples a hand-built `DecodedAudio` at another rate,
/// and the legacy path loaders decode + resample too.
///
/// Thread-safety, the unload/mix UAF fix, the spinlock and mono→stereo
/// duplication are provided by the shared mixer (`labelle-audio/src/mixer.zig`).
// Contract-version tags (labelle-assembler#453 item 1). The assembler emits
// directional `@compileError` version asserts in the generated game's main.zig
// comparing these against labelle-core's `*_CONTRACT_VERSION` consts. v1 is the
// initial revision of each contract. The loader target is declared now that
// `decodeAudio` / `uploadSound` / `unloadSound(Sound)` exist (the generated
// AudioBackendAdapter calls them).
pub const targets_audio_playback_contract: u32 = 1;
pub const targets_audio_loader_contract: u32 = 1;
const std = @import("std");
const builtin = @import("builtin");
const labelle_audio = @import("labelle-audio");
const shared_decode = @import("labelle-audio-decode");
const audio_device = @import("audio_device.zig");

/// The device sink: the real miniaudio device in shipped builds, the shared
/// headless `NullSink` under `zig test` (no hardware access from unit tests).
const Sink = if (builtin.is_test) labelle_audio.NullSink else audio_device;

/// The shared PCM mixer over `Sink`. Owns the slot arrays, the spinlock and the
/// full AudioInterface surface; the public fns below forward to it.
const Audio = labelle_audio.Mixer(Sink);

/// The rate the mixer runs at (the device rate). Every PCM buffer is converted
/// to it before it is registered.
pub const DEVICE_SAMPLE_RATE: u32 = audio_device.DEVICE_SAMPLE_RATE;

/// File bytes (and, on the web, the mixer's PCM) come from here. On
/// wasm32-emscripten, Emscripten's malloc owns the wasm heap; `page_allocator`
/// would grow memory behind its back and the two would hand out the same
/// pages (labelle-bgfx keeps the same rule), so the web build uses libc.
const is_web = builtin.target.os.tag == .emscripten;
const heap = if (is_web) std.heap.c_allocator else std.heap.page_allocator;

/// Hand the mixer `heap` before its first allocation on the web (desktop keeps
/// the mixer's `page_allocator` default). Called from every path that loads
/// PCM into the mixer.
fn useHeap() void {
    if (comptime is_web) Audio.init(heap);
}

// ── Path-based file-read shim ────────────────────────────────────────
//
// The shared mixer is buffer based, but wgpu's legacy `loadSound`/`loadMusic`
// take a file path. Zig 0.16 removed `std.fs.cwd()` in favour of
// `std.Io.Dir.cwd()`, which requires an `Io` threaded through the call site.
// Rather than thread `Io` through the backend for a one-shot legacy loader, we
// read the file via libc `fopen`/`fread`/`fclose` (`link_libc = true` is set on
// the audio module in build.zig).

const SEEK_SET: c_int = 0;
const SEEK_END: c_int = 2;
extern "c" fn fseek(stream: *std.c.FILE, offset: c_long, whence: c_int) c_int;
extern "c" fn ftell(stream: *std.c.FILE) c_long;

/// Read an entire file into a freshly page-allocated buffer via libc. Returns
/// null on any IO error or short read (a short `fread` can occur on EOF
/// mid-read without setting an error flag, so we compare against the full
/// requested size). Caller owns the returned slice and frees it via `heap`.
fn readFileBytes(path: [:0]const u8) ?[]u8 {
    useHeap();
    const file = std.c.fopen(path.ptr, "rb") orelse return null;
    defer _ = std.c.fclose(file);

    if (fseek(file, 0, SEEK_END) != 0) return null;
    const file_size_signed = ftell(file);
    if (file_size_signed < 12) return null; // smaller than any WAV/OGG/MP3 header
    if (fseek(file, 0, SEEK_SET) != 0) return null;
    const file_size: usize = @intCast(file_size_signed);

    const allocator = heap;
    const data = allocator.alloc(u8, file_size) catch return null;

    const bytes_read = std.c.fread(data.ptr, 1, file_size, file);
    if (bytes_read != file_size) {
        allocator.free(data);
        return null;
    }
    return data;
}

/// The `labelle-audio-decode` file type for `path`, from its extension
/// (case-insensitive): "ogg", "mp3", otherwise "wav" — the legacy loaders were
/// WAV-only, so an unknown extension keeps that behaviour.
fn fileTypeForPath(path: []const u8) [:0]const u8 {
    const ext = std.fs.path.extension(path);
    if (std.ascii.eqlIgnoreCase(ext, ".ogg")) return "ogg";
    if (std.ascii.eqlIgnoreCase(ext, ".mp3")) return "mp3";
    return "wav";
}

/// Read `path`, decode it by extension and resample it to the device rate.
/// The returned samples are `heap`-owned; null on any failure.
fn decodeFile(path: [:0]const u8) ?DecodedAudio {
    const bytes = readFileBytes(path) orelse return null;
    defer heap.free(bytes);
    return shared_decode.decodeAudioAt(fileTypeForPath(path), bytes, heap, DEVICE_SAMPLE_RATE) catch null;
}

// ── Sound effects ──────────────────────────────────────────────────────

/// Per-mixer-slot generation, bumped on every unload, so a stale `Sound`
/// handle (its slot unloaded and possibly reused) is rejected by
/// `unloadSound(Sound)` instead of tearing down the new sound. Game thread
/// only, like the rest of the control surface.
var sound_generations: [labelle_audio.mixer.MAX_SOUNDS]u32 = @splat(0);

fn unloadSoundId(id: u32) void {
    if (id == 0 or id >= sound_generations.len) return;
    Audio.unloadSound(id);
    sound_generations[id] +%= 1;
}

/// Load a WAV, OGG or MP3 file (by extension; anything else is read as WAV)
/// from `path` and register it as a sound effect at the device rate. Returns
/// the sound id, or 0 on failure.
pub fn loadSound(path: [:0]const u8) u32 {
    const dec = decodeFile(path) orelse return 0;
    defer heap.free(dec.samples);
    return Audio.loadSoundFromPcm(dec.samples, dec.channels, dec.sample_rate);
}

/// Unload a sound. Accepts either handle shape:
///   * `u32` — the legacy id from `loadSound` (what `core.AudioInterface`'s
///     `unloadSound(id: u32)` forwards);
///   * `Sound` — the loader-seam handle from `uploadSound` (what the generated
///     AudioBackendAdapter passes). A stale handle is ignored.
/// One name for both keeps the existing `unloadSound(id)` callers working
/// while satisfying the loader contract's `unloadSound(sound)`.
pub fn unloadSound(handle: anytype) void {
    const T = @TypeOf(handle);
    if (T == Sound) {
        if (handle.slot_index == 0 or handle.slot_index >= sound_generations.len) return;
        if (sound_generations[handle.slot_index] != handle.generation) return;
        unloadSoundId(handle.slot_index);
    } else if (T == u32 or T == comptime_int) {
        unloadSoundId(handle);
    } else {
        @compileError("unloadSound expects a u32 sound id or an audio.Sound, got " ++ @typeName(T));
    }
}

pub fn playSound(id: u32) void {
    Audio.playSound(id);
}

pub fn stopSound(id: u32) void {
    Audio.stopSound(id);
}

pub fn isSoundPlaying(id: u32) bool {
    return Audio.isSoundPlaying(id);
}

pub fn setSoundVolume(id: u32, volume: f32) void {
    Audio.setSoundVolume(id, volume);
}

// ── Audio-loader seam (asset catalog, labelle-engine#447) ─────────────
//
// The generated AudioBackendAdapter (labelle-assembler
// `writeAudioBackendWiring`) calls `decodeAudio` on the asset worker and
// `uploadSound` / `unloadSound` on the main thread, copying `DecodedAudio`
// field by field and storing the returned `Sound`.

/// Interleaved i16 PCM `{ samples, sample_rate, channels }` — the shared
/// labelle-audio type, the field layout the generated adapter copies.
pub const DecodedAudio = labelle_audio.DecodedAudio;

/// Handle returned by `uploadSound`. `slot_index` IS the mixer sound id, so
/// `playSound(sound.slot_index)` plays it; `generation` makes
/// `unloadSound(sound)` ignore a handle whose slot was since unloaded.
pub const Sound = extern struct {
    slot_index: u32,
    generation: u32,
};

/// Pure CPU decode, safe on the asset worker thread. Forwards to
/// `labelle-audio-decode` — "wav" (pure Zig), "ogg" (stb_vorbis), "mp3"
/// (dr_mp3); anything else is `error.AudioUnsupportedFormat` — and resamples
/// to the device rate here, off the main thread, so `uploadSound` only copies.
///
/// `samples` comes from `allocator`; the caller frees it on both the success
/// and the discard path.
pub fn decodeAudio(
    file_type: [:0]const u8,
    data: []const u8,
    allocator: std.mem.Allocator,
) !DecodedAudio {
    return shared_decode.decodeAudioAt(file_type, data, allocator, DEVICE_SAMPLE_RATE);
}

/// Main-thread registration: copies `decoded` into the mixer and returns its
/// handle. Does NOT take ownership of `decoded.samples` (the caller frees it).
/// PCM at another rate (a hand-built `DecodedAudio`) is resampled first.
pub fn uploadSound(decoded: DecodedAudio) !Sound {
    if (decoded.channels == 0 or decoded.channels > 2) return error.AudioInvalidChannels;
    if (decoded.sample_rate == 0) return error.AudioInvalidSampleRate;
    if (decoded.samples.len == 0) return error.AudioEmptyPcm;
    if (decoded.samples.len % decoded.channels != 0) return error.AudioMalformedFrameCount;
    useHeap();

    const id = if (decoded.sample_rate == DEVICE_SAMPLE_RATE)
        Audio.loadSoundFromPcm(decoded.samples, decoded.channels, decoded.sample_rate)
    else blk: {
        const alloc = heap;
        const pcm = try shared_decode.resample(alloc, decoded.samples, decoded.channels, decoded.sample_rate, DEVICE_SAMPLE_RATE);
        defer alloc.free(pcm);
        break :blk Audio.loadSoundFromPcm(pcm, decoded.channels, DEVICE_SAMPLE_RATE);
    };
    // The PCM was validated above, so 0 means every mixer slot is in use (or
    // the mixer's copy allocation failed).
    if (id == 0) return error.AudioSlotsExhausted;
    return .{ .slot_index = id, .generation = sound_generations[id] };
}

// ── Music (streaming) ──────────────────────────────────────────────────

/// Load a WAV, OGG or MP3 file (by extension; anything else is read as WAV)
/// from `path` and register it as a looping music stream at the device rate.
/// Returns the music id, or 0 on failure.
pub fn loadMusic(path: [:0]const u8) u32 {
    const dec = decodeFile(path) orelse return 0;
    defer heap.free(dec.samples);
    return Audio.loadMusicFromPcm(dec.samples, dec.channels, dec.sample_rate);
}

pub fn unloadMusic(id: u32) void {
    Audio.unloadMusic(id);
}

pub fn playMusic(id: u32) void {
    Audio.playMusic(id);
}

pub fn stopMusic(id: u32) void {
    Audio.stopMusic(id);
}

pub fn pauseMusic(id: u32) void {
    Audio.pauseMusic(id);
}

pub fn resumeMusic(id: u32) void {
    Audio.resumeMusic(id);
}

pub fn isMusicPlaying(id: u32) bool {
    return Audio.isMusicPlaying(id);
}

pub fn setMusicVolume(id: u32, volume: f32) void {
    Audio.setMusicVolume(id, volume);
}

pub fn updateMusic(id: u32) void {
    Audio.updateMusic(id);
}

// ── Global ────────────────────────────────────────────────────────────

pub fn setVolume(volume: f32) void {
    Audio.setVolume(volume);
}

/// Stop the playback device (joining its audio thread) and free every loaded
/// sound and music buffer. Optional at shutdown; ids from before are invalid.
pub fn deinit() void {
    Audio.deinit();
    for (&sound_generations) |*g| g.* +%= 1;
}

/// Cumulative frames the playback device has pulled from the mixer. >0 proves
/// a real device is running; 0 when no device opened (or under `zig test`).
pub fn deviceFramesMixed() u64 {
    return Audio.deviceFramesMixed();
}

/// Manual pull: mix all active sounds and music into `output` (interleaved
/// stereo f32, `frame_count` stereo frames). Kept from the device-less
/// era for headless / offline rendering. It pulls from the SAME mixer the
/// playback device drives, so calling it while the device runs advances
/// playback twice — normal games never call it.
///
/// The shared mixer is i16, so we mix `frame_count` stereo frames into a small
/// i16 scratch buffer (chunked, so an arbitrarily large `frame_count` never
/// needs an unbounded stack/heap buffer) and convert each sample to normalized
/// [-1, 1] f32 — matching the range the old f32 mixer produced. `output` is
/// always written for `min(frame_count * 2, output.len)` samples; any tail is
/// left untouched (the old mixer only wrote `mix_samples` too).
pub fn mixOutput(output: []f32, frame_count: usize) void {
    const CHANNELS: usize = 2;
    // Clamp to whole stereo frames BEFORE multiplying — `frame_count * CHANNELS`
    // would overflow/trap for a huge caller value. Bounding frames by
    // `output.len / CHANNELS` first keeps the product ≤ output.len, and makes
    // `mix_samples` always an even (frame-aligned) count.
    const frames = @min(frame_count, output.len / CHANNELS);
    const mix_samples = frames * CHANNELS;

    // i16 scratch, processed in frame-aligned chunks so a huge `frame_count`
    // doesn't blow the stack. 1024 stereo frames = 2048 i16 = 4 KiB.
    var scratch: [2048]i16 = undefined;

    var done: usize = 0;
    while (done < mix_samples) {
        const remaining = mix_samples - done;
        // Keep the chunk frame-aligned (even sample count) so the mixer's
        // stereo interleave stays correct across chunk boundaries.
        var chunk: usize = @min(remaining, scratch.len);
        chunk -= chunk % CHANNELS;
        if (chunk == 0) break;

        Audio.mix(scratch[0..chunk], CHANNELS);
        for (0..chunk) |i| {
            output[done + i] = @as(f32, @floatFromInt(scratch[i])) / 32768.0;
        }
        done += chunk;
    }
    // No partial-tail handling needed: `mix_samples` is frame-aligned (even), so
    // the loop writes all of `[0..mix_samples]` with no early break, and the
    // caller owns `[mix_samples..]` per this fn's "only writes the frames asked
    // for" contract (Gemini's odd-sample break can't occur now that frames are
    // clamped before the multiply).
}

// ── Tests ─────────────────────────────────────────────────────────────
//
// The decode/mixer/spinlock/UAF behaviour is tested in `labelle-audio` itself.
// These tests confirm the wgpu adapter wires it correctly, headlessly: under
// `zig test` the sink is `NullSink`, so no device is opened.

const testing = std.testing;

test "mixOutput clears output when nothing is playing" {
    Audio.resetForTest();
    var buf = [_]f32{ 0.5, -0.5, 0.25, -0.25 }; // 2 stereo frames
    mixOutput(&buf, 2);
    for (buf) |s| try testing.expectEqual(@as(f32, 0), s);
}

test "mixOutput only writes the frames it is asked for" {
    Audio.resetForTest();
    // Ask for 1 stereo frame into a 3-frame buffer; the tail is untouched.
    var buf = [_]f32{ 9, 9, 9, 9, 9, 9 };
    mixOutput(&buf, 1);
    try testing.expectEqual(@as(f32, 0), buf[0]);
    try testing.expectEqual(@as(f32, 0), buf[1]);
    try testing.expectEqual(@as(f32, 9), buf[2]);
}

// Fixtures copied from labelle-audio's test/fixtures: 440 Hz sines (OGG: 0.05 s
// mono 8 kHz; MP3: 0.25 s stereo 44.1 kHz).
const tone_mono_8k_ogg = @embedFile("test_fixtures/tone_mono_8k.ogg");
const tone_stereo_44k_mp3 = @embedFile("test_fixtures/tone_stereo_44k.mp3");

fn peakOf(samples: []const f32) f32 {
    var peak: f32 = 0;
    for (samples) |s| peak = @max(peak, @abs(s));
    return peak;
}

test "decodeAudio decodes an OGG and resamples it to the device rate" {
    const dec = try decodeAudio("ogg", tone_mono_8k_ogg, testing.allocator);
    defer testing.allocator.free(dec.samples);
    try testing.expectEqual(@as(u8, 1), dec.channels);
    try testing.expectEqual(DEVICE_SAMPLE_RATE, dec.sample_rate);
    // 8 kHz -> 48 kHz: exactly six output frames per source frame.
    const src = try shared_decode.decodeAudio("ogg", tone_mono_8k_ogg, testing.allocator);
    defer testing.allocator.free(src.samples);
    try testing.expectEqual(@as(u32, 8000), src.sample_rate);
    try testing.expectEqual(@as(usize, 400), src.samples.len); // 0.05 s
    try testing.expectEqual(src.samples.len * 6, dec.samples.len);
}

test "decodeAudio decodes an MP3 and resamples it to the device rate" {
    const dec = try decodeAudio("mp3", tone_stereo_44k_mp3, testing.allocator);
    defer testing.allocator.free(dec.samples);
    try testing.expectEqual(@as(u8, 2), dec.channels);
    try testing.expectEqual(DEVICE_SAMPLE_RATE, dec.sample_rate);
    try testing.expectEqual(@as(usize, 12000 * 2), dec.samples.len);
}

test "decodeAudio rejects empty input and unknown formats" {
    try testing.expectError(error.AudioEmptyInput, decodeAudio("ogg", &.{}, testing.allocator));
    try testing.expectError(error.AudioUnsupportedFormat, decodeAudio("flac", "not audio", testing.allocator));
    try testing.expectError(error.AudioDecodeFailed, decodeAudio("ogg", "definitely not an ogg stream", testing.allocator));
}

test "uploadSound registers decoded OGG PCM that plays through the mixer" {
    deinit();
    defer deinit();
    const dec = try decodeAudio("ogg", tone_mono_8k_ogg, testing.allocator);
    const sound = try uploadSound(dec);
    // uploadSound copies: the caller's buffer can go right away.
    testing.allocator.free(dec.samples);

    try testing.expect(sound.slot_index != 0);
    try testing.expect(!isSoundPlaying(sound.slot_index));
    playSound(sound.slot_index);
    try testing.expect(isSoundPlaying(sound.slot_index));

    var buf: [2 * 1024]f32 = undefined;
    mixOutput(&buf, 1024);
    try testing.expect(peakOf(&buf) > 0.05); // the sine, not silence

    unloadSound(sound);
    try testing.expect(!isSoundPlaying(sound.slot_index));
    mixOutput(&buf, 1024);
    try testing.expectEqual(@as(f32, 0), peakOf(&buf));
}

test "unloadSound ignores a stale Sound whose slot was reused" {
    deinit();
    defer deinit();
    var pcm = [_]i16{ 1000, -1000, 1000, -1000 };
    const decoded: DecodedAudio = .{ .samples = &pcm, .sample_rate = DEVICE_SAMPLE_RATE, .channels = 1 };

    const first = try uploadSound(decoded);
    unloadSound(first);
    const second = try uploadSound(decoded);
    try testing.expectEqual(first.slot_index, second.slot_index); // slot recycled
    try testing.expect(first.generation != second.generation);

    playSound(second.slot_index);
    unloadSound(first); // stale: must not tear down `second`
    try testing.expect(isSoundPlaying(second.slot_index));
    unloadSound(second);
    try testing.expect(!isSoundPlaying(second.slot_index));

    // The legacy u32 form still works and also invalidates handles.
    const third = try uploadSound(decoded);
    unloadSound(third.slot_index);
    try testing.expect(!isSoundPlaying(third.slot_index));
}

test "uploadSound resamples PCM that is not at the device rate" {
    deinit();
    defer deinit();
    // 24 kHz stereo square wave; resampled to 48 kHz it still plays.
    var pcm: [2 * 240]i16 = undefined;
    for (0..240) |f| {
        const v: i16 = if ((f / 10) % 2 == 0) 8000 else -8000;
        pcm[2 * f] = v;
        pcm[2 * f + 1] = v;
    }
    const sound = try uploadSound(.{ .samples = &pcm, .sample_rate = 24000, .channels = 2 });
    playSound(sound.slot_index);
    var buf: [2 * 64]f32 = undefined;
    mixOutput(&buf, 64);
    try testing.expect(peakOf(&buf) > 0.1);
}

test "uploadSound rejects malformed PCM" {
    var pcm = [_]i16{ 1, 2, 3 };
    try testing.expectError(error.AudioInvalidChannels, uploadSound(.{ .samples = &pcm, .sample_rate = 48000, .channels = 0 }));
    try testing.expectError(error.AudioInvalidChannels, uploadSound(.{ .samples = &pcm, .sample_rate = 48000, .channels = 3 }));
    try testing.expectError(error.AudioInvalidSampleRate, uploadSound(.{ .samples = &pcm, .sample_rate = 0, .channels = 1 }));
    try testing.expectError(error.AudioEmptyPcm, uploadSound(.{ .samples = pcm[0..0], .sample_rate = 48000, .channels = 1 }));
    try testing.expectError(error.AudioMalformedFrameCount, uploadSound(.{ .samples = &pcm, .sample_rate = 48000, .channels = 2 }));
}

test "fileTypeForPath picks the decoder from the extension" {
    try testing.expectEqualStrings("ogg", fileTypeForPath("assets/music.ogg"));
    try testing.expectEqualStrings("ogg", fileTypeForPath("MUSIC.OGG"));
    try testing.expectEqualStrings("mp3", fileTypeForPath("sfx/jump.mp3"));
    try testing.expectEqualStrings("wav", fileTypeForPath("sfx/hit.wav"));
    try testing.expectEqualStrings("wav", fileTypeForPath("no_extension"));
}
