//! `zig build audio-probe`: proof that the miniaudio playback device is live.
//!
//! Decodes the OGG test fixture through the loader seam, plays it, waits ~1 s
//! and reports how many frames the device's audio thread pulled from the
//! mixer. Exits 0 when the device consumed frames, 2 when none were consumed
//! (no device could be opened, e.g. headless CI). It cannot prove the speaker
//! is audible, only that output is being consumed.
const std = @import("std");
const audio = @import("audio");

const tone_ogg = @embedFile("test_fixtures/tone_mono_8k.ogg");

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    const dec = try audio.decodeAudio("ogg", tone_ogg, alloc);
    const sound = try audio.uploadSound(dec);
    alloc.free(dec.samples);

    // Retrigger the 0.05 s tone every 50 ms so the device has something to pull.
    var waited_ms: u32 = 0;
    while (waited_ms < 1000) : (waited_ms += 50) {
        audio.playSound(sound.slot_index);
        sleepMs(50);
    }

    const frames = audio.deviceFramesMixed();
    audio.unloadSound(sound);
    audio.deinit();

    std.debug.print("audio-probe: device pulled {d} frames in ~1 s (expect ~{d})\n", .{ frames, audio.DEVICE_SAMPLE_RATE });
    if (frames == 0) {
        std.debug.print("audio-probe: no frames consumed (no output device?)\n", .{});
        std.process.exit(2);
    }
}

extern "c" fn usleep(usec: c_uint) c_int;
extern "kernel32" fn Sleep(ms: u32) callconv(.winapi) void;

fn sleepMs(ms: u32) void {
    if (@import("builtin").os.tag == .windows) {
        Sleep(ms);
    } else {
        _ = usleep(ms * 1000);
    }
}
