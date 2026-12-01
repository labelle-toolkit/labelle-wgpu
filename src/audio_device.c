// miniaudio playback device for the wgpu audio backend.
//
// This is the ONE C translation unit of the audio module: it compiles the
// vendored miniaudio implementation (libs/miniaudio/miniaudio.h, the same
// v0.11.25 header labelle-bgfx vendors) and wraps the playback device behind
// a four-function C ABI that `src/audio_device.zig` declares by hand as
// `extern fn`s. Owning the `ma_device` here, rather than in Zig, means the Zig
// side never needs miniaudio's (large, macro-dependent) struct layouts, so no
// translate-c step is needed for a 4 MB header.
//
// Same trimming as labelle-bgfx's miniaudio.c: only the playback device and
// the platform's native backend (CoreAudio on macOS, WASAPI on Windows,
// ALSA/PulseAudio on Linux, dlopen()ed at runtime) are kept. Decoding is done
// by labelle-audio, so miniaudio's own decoders/engine are compiled out.
#define MA_NO_DECODING
#define MA_NO_ENCODING
#define MA_NO_GENERATION
#define MA_NO_RESOURCE_MANAGER
#define MA_NO_NODE_GRAPH
#define MA_NO_ENGINE
// No null backend: without a real output device miniaudio would otherwise
// fall back to its null device, which still pulls frames on a timer. Then the
// open "succeeds", the no-device warning never fires and `framesMixed` (the
// `audio-probe` evidence) counts frames that went nowhere. Unlike bgfx's TU,
// a failed open here must mean "no real device".
#define MA_NO_NULL

// Browser (wasm32-emscripten): only the Web Audio backend, which drives a
// ScriptProcessorNode on the main thread (no AudioWorklet, so no
// SharedArrayBuffer and no COOP/COEP headers), as labelle-bgfx's web build
// does. miniaudio resumes the suspended AudioContext on the first user
// gesture. build.zig compiles this TU with -std=gnu99 there (EM_ASM).
#ifdef __EMSCRIPTEN__
#define MA_ENABLE_ONLY_SPECIFIC_BACKENDS
#define MA_ENABLE_WEBAUDIO
#endif

#define MINIAUDIO_IMPLEMENTATION
#include "miniaudio.h"

// Fill callback supplied by Zig: writes `frame_count` interleaved s16 frames
// (at the channel count the device was opened with) into `out`.
typedef void (*labelle_wgpu_audio_fill_fn)(ma_int16* out, ma_uint32 frame_count);

static ma_device g_device;
static int g_device_open = 0;

static void data_callback(ma_device* device, void* output, const void* input, ma_uint32 frame_count) {
    (void)input; // playback-only device
    labelle_wgpu_audio_fill_fn fill = (labelle_wgpu_audio_fill_fn)device->pUserData;
    if (output == NULL) return;
    if (fill == NULL) {
        ma_silence_pcm_frames(output, frame_count, device->playback.format, device->playback.channels);
        return;
    }
    fill((ma_int16*)output, frame_count);
}

// Open and start an s16 playback device at `sample_rate` / `channels`.
// Returns 0 on success, a miniaudio result code (< 0) otherwise. Idempotent:
// a second call while the device is open returns 0 without reopening it.
int labelle_wgpu_audio_start(labelle_wgpu_audio_fill_fn fill, ma_uint32 sample_rate, ma_uint32 channels) {
    if (g_device_open) return 0;

    ma_device_config config = ma_device_config_init(ma_device_type_playback);
    config.playback.format = ma_format_s16;
    config.playback.channels = channels;
    config.sampleRate = sample_rate;
    config.dataCallback = data_callback;
    config.pUserData = (void*)fill;

    ma_result result = ma_device_init(NULL, &config, &g_device);
    if (result != MA_SUCCESS) return (int)result;

    result = ma_device_start(&g_device);
    if (result != MA_SUCCESS) {
        ma_device_uninit(&g_device);
        return (int)result;
    }
    g_device_open = 1;
    return 0;
}

// Stop and close the device. `ma_device_uninit` joins the audio thread, so the
// fill callback is never invoked after this returns. No-op when not open.
void labelle_wgpu_audio_stop(void) {
    if (!g_device_open) return;
    ma_device_uninit(&g_device);
    g_device_open = 0;
}

// The sample rate the device actually runs at (0 when not open). miniaudio
// converts from the requested rate internally when the hardware differs, so
// this normally equals the requested rate.
ma_uint32 labelle_wgpu_audio_sample_rate(void) {
    return g_device_open ? g_device.sampleRate : 0;
}

// Name of the miniaudio backend in use (e.g. "Core Audio"), for logging.
const char* labelle_wgpu_audio_backend_name(void) {
    return g_device_open ? ma_get_backend_name(g_device.pContext->backend) : "none";
}
