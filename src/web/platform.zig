//! Emscripten HTML5 helpers for the wasm32-emscripten build of window.zig.
//!
//! Hand-written externs instead of a translated `<emscripten/html5.h>`, as in
//! labelle-bgfx (recent emsdk headers trip Zig's translate-c). emcc resolves
//! the symbols at link time. Only referenced from window.zig's web branches.
const std = @import("std");

/// The canvas the default emcc shell (and labelle-web's) renders into. The
/// WebGPU surface, the canvas size and the input callbacks all target it.
pub const canvas_selector: [:0]const u8 = "#canvas";

extern "c" fn emscripten_get_canvas_element_size(target: [*:0]const u8, width: *c_int, height: *c_int) c_int;
extern "c" fn emscripten_set_canvas_element_size(target: [*:0]const u8, width: c_int, height: c_int) c_int;
extern "c" fn emscripten_get_now() f64;
extern "c" fn emscripten_request_fullscreen(target: [*:0]const u8, defer_until_in_event_handler: bool) c_int;
extern "c" fn emscripten_exit_fullscreen() c_int;
extern "c" fn emscripten_get_fullscreen_status(status: *FullscreenStatus) c_int;

/// `EmscriptenFullscreenChangeEvent` (html5.h); only the two leading flags are
/// read, the rest is there so the C side writes into a buffer of the right size.
const FullscreenStatus = extern struct {
    is_fullscreen: bool,
    fullscreen_enabled: bool,
    node_name: [128]u8,
    id: [128]u8,
    element_width: c_int,
    element_height: c_int,
    screen_width: c_int,
    screen_height: c_int,
};

/// The canvas drawing-buffer size in physical pixels, or null if the canvas
/// is missing or still zero-sized.
pub fn canvasSize() ?[2]i32 {
    var w: c_int = 0;
    var h: c_int = 0;
    if (emscripten_get_canvas_element_size(canvas_selector.ptr, &w, &h) != 0) return null;
    if (w <= 0 or h <= 0) return null;
    return .{ @intCast(w), @intCast(h) };
}

/// Size the canvas drawing buffer. Like GLFW's emscripten window creation,
/// `initWindow` sizes it to the requested window size; a shell page that
/// resizes the canvas later is picked up by `canvasSize`.
pub fn setCanvasSize(w: i32, h: i32) void {
    _ = emscripten_set_canvas_element_size(canvas_selector.ptr, w, h);
}

/// Monotonic seconds (`performance.now()`).
pub fn nowSeconds() f64 {
    return emscripten_get_now() / 1000.0;
}

fn fullscreenStatus() ?FullscreenStatus {
    var status: FullscreenStatus = undefined;
    if (emscripten_get_fullscreen_status(&status) != 0) return null;
    return status;
}

pub fn isFullscreen() bool {
    const s = fullscreenStatus() orelse return false;
    return s.is_fullscreen;
}

/// Whether the page may go fullscreen at all (false on iPhone Safari or in an
/// iframe without `allowfullscreen`).
pub fn fullscreenAvailable() bool {
    const s = fullscreenStatus() orelse return false;
    return s.fullscreen_enabled;
}

/// Request or leave fullscreen. Browsers only grant it during a user
/// gesture, so a request made from the frame callback is deferred by
/// Emscripten to the next input event handler.
pub fn setFullscreen(on: bool) void {
    if (on) {
        _ = emscripten_request_fullscreen(canvas_selector.ptr, true);
    } else {
        _ = emscripten_exit_fullscreen();
    }
}
