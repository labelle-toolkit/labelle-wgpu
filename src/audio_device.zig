/// miniaudio playback device for the wgpu audio backend: the OS device on the
/// desktop, Web Audio in the browser (see `src/audio_device.c`). In the browser
/// the "audio thread" is the main thread (ScriptProcessorNode callbacks).
///
/// A `labelle-audio` `DeviceSink` (`ensureStarted` / `stop` / `framesMixed`):
/// `src/audio.zig` instantiates `labelle_audio.Mixer(@This())`, and the device's
/// audio thread pulls the mix through `deviceFill`. Same device library,
/// version and format as labelle-bgfx's `audio_device.zig` (miniaudio v0.11.25,
/// s16 / 2 ch / 48 kHz), so the two GLFW backends sound alike.
///
/// The `ma_device` lives in `src/audio_device.c`, which exposes a tiny C ABI
/// declared below by hand (Zig 0.17 has no `@cImport`, and owning the device in
/// C avoids translating miniaudio's 4 MB header just for its struct layouts).
const std = @import("std");

/// The shared device-sink fill callback (`out: []i16, channels: u8`).
pub const MixFn = @import("labelle-audio").MixCallback;

/// The rate the device is opened at. The mixer does not resample, so every PCM
/// buffer handed to it must already be at this rate (`audio.zig` resamples
/// decoded assets to it).
pub const DEVICE_SAMPLE_RATE: u32 = 48000;
pub const DEVICE_CHANNELS: u32 = 2;

const FillFn = *const fn (out: [*]i16, frame_count: u32) callconv(.c) void;
extern "c" fn labelle_wgpu_audio_start(fill: FillFn, sample_rate: u32, channels: u32) c_int;
extern "c" fn labelle_wgpu_audio_stop() void;
extern "c" fn labelle_wgpu_audio_sample_rate() u32;
extern "c" fn labelle_wgpu_audio_backend_name() [*:0]const u8;

// Game-thread state: `ensureStarted` / `stop` are only called from the game
// thread (the AudioInterface control surface is single-threaded). Atomic for
// safe publication anyway.
var started: std.atomic.Value(bool) = .init(false);
/// Set after a failed open so a machine without audio hardware (CI) logs the
/// warning once instead of retrying the open on every `playSound`.
var open_failed: bool = false;

/// The mixer supplied through `ensureStarted`. Written before the device is
/// started (thread creation orders it before every audio-thread read) and
/// never changed while the device runs.
var mix_fn: ?MixFn = null;

/// Cumulative frames pushed through the device callback — the proof that a
/// real device is pulling audio. Written on the audio thread. `usize`, not
/// `u64`: wasm32 has no 64-bit atomics (64-bit on every desktop target).
var frames_mixed: std.atomic.Value(usize) = .init(0);

/// Audio-thread fill callback: miniaudio hands an s16 buffer of
/// `frame_count * DEVICE_CHANNELS` samples; the mixer fills it (it takes its
/// own slot lock, so concurrent load/unload on the game thread is safe).
fn deviceFill(out: [*]i16, frame_count: u32) callconv(.c) void {
    const sample_count: usize = @as(usize, frame_count) * DEVICE_CHANNELS;
    const buf = out[0..sample_count];
    if (mix_fn) |mix| {
        mix(buf, @intCast(DEVICE_CHANNELS));
    } else {
        @memset(buf, 0);
    }
    _ = frames_mixed.fetchAdd(frame_count, .monotonic);
}

/// Open + start the playback device on first use, wiring `mix` as the
/// audio-thread fill callback. Idempotent. If the device cannot be opened (no
/// audio hardware, e.g. headless CI) it logs once and the backend keeps working
/// as a silent state machine.
pub fn ensureStarted(mix: MixFn) void {
    if (started.load(.acquire) or open_failed) return;
    mix_fn = mix;
    const rc = labelle_wgpu_audio_start(&deviceFill, DEVICE_SAMPLE_RATE, DEVICE_CHANNELS);
    if (rc != 0) {
        open_failed = true;
        std.log.warn("audio: failed to open miniaudio playback device (ma_result {d}); audio is silent", .{rc});
        return;
    }
    started.store(true, .release);
    std.log.info("audio: miniaudio playback device started ({s}, {d} Hz, {d} ch, s16)", .{
        std.mem.span(labelle_wgpu_audio_backend_name()),
        labelle_wgpu_audio_sample_rate(),
        DEVICE_CHANNELS,
    });
}

/// Stop and close the device if it was started. Joins the audio thread, so the
/// mixer is not called after this returns. A later `ensureStarted` reopens it.
pub fn stop() void {
    if (!started.load(.acquire)) return;
    labelle_wgpu_audio_stop();
    started.store(false, .release);
    std.log.info("audio: miniaudio playback device stopped ({d} frames mixed)", .{frames_mixed.load(.monotonic)});
}

/// Cumulative frames pushed through the device callback so far.
pub fn framesMixed() u64 {
    return frames_mixed.load(.monotonic);
}

/// True while the playback device is open and running.
pub fn isStarted() bool {
    return started.load(.acquire);
}

comptime {
    // Fail here, not at the `Mixer(...)` instantiation, if the contract moves.
    @import("labelle-audio").device_sink.assertDeviceSink(@This());
}
