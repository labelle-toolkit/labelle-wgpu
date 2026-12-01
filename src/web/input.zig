/// WebGPU input backend, browser build (wasm32-emscripten).
///
/// `build.zig` roots the `input` module here instead of `src/input.zig` on
/// emscripten: GLFW does not exist in the browser. Same public surface as the
/// desktop module (the engine InputInterface contract), fed by Emscripten HTML5
/// callbacks the way labelle-bgfx's web input is, so a game behaves alike on
/// both web backends:
///   * mouse + wheel on the canvas, positions scaled from CSS pixels to the
///     canvas drawing buffer (the physical pixels the surface renders at);
///   * keyboard on the window, keyed by the PHYSICAL `KeyboardEvent.code`
///     mapped to GLFW key codes (layout independent, like desktop GLFW);
///   * the first touch point drives mouse button 0 and the touch getters;
///   * window blur releases everything held.
/// Callbacks fire between frames from the browser event loop; edges are
/// accumulated there and latched by `newFrame`, so a press and release inside
/// one frame still register. No gamepads on the web yet (bgfx has none either).
pub const targets_input_contract: u32 = 1;
const std = @import("std");

const MAX_KEYS = 512;
const MAX_MOUSE_BUTTONS = 8;

// Frame-latched state the getters read.
var keys_down: [MAX_KEYS]bool = @splat(false);
var keys_pressed: [MAX_KEYS]bool = @splat(false);
var keys_released: [MAX_KEYS]bool = @splat(false);
var mouse_down: [MAX_MOUSE_BUTTONS]bool = @splat(false);
var mouse_pressed: [MAX_MOUSE_BUTTONS]bool = @splat(false);
var mouse_released: [MAX_MOUSE_BUTTONS]bool = @splat(false);
var mouse_x: f32 = 0;
var mouse_y: f32 = 0;
var mouse_wheel: f32 = 0;

// Live state + edge accumulators written by the callbacks.
var live_keys: [MAX_KEYS]bool = @splat(false);
var key_pressed_accum: [MAX_KEYS]bool = @splat(false);
var key_released_accum: [MAX_KEYS]bool = @splat(false);
var live_mouse: [MAX_MOUSE_BUTTONS]bool = @splat(false);
var mouse_pressed_accum: [MAX_MOUSE_BUTTONS]bool = @splat(false);
var mouse_released_accum: [MAX_MOUSE_BUTTONS]bool = @splat(false);
var wheel_accum: f32 = 0;

// Primary touch point (identifier + canvas-pixel position), if any.
var touch_active: bool = false;
var touch_id: i32 = 0;
var touch_x: f32 = 0;
var touch_y: f32 = 0;

var canvas: [:0]const u8 = "#canvas";
var registered = false;

// ── Emscripten html5.h (byte-faithful to emscripten 4.x) ───────────────
const MouseEvent = extern struct {
    timestamp: f64,
    screen_x: i32,
    screen_y: i32,
    client_x: i32,
    client_y: i32,
    ctrl_key: bool,
    shift_key: bool,
    alt_key: bool,
    meta_key: bool,
    button: u16,
    buttons: u16,
    movement_x: i32,
    movement_y: i32,
    target_x: i32,
    target_y: i32,
    canvas_x: i32,
    canvas_y: i32,
    padding: i32,
};

const WheelEvent = extern struct {
    mouse: MouseEvent,
    delta_x: f64,
    delta_y: f64,
    delta_z: f64,
    delta_mode: u32,
};

const KeyboardEvent = extern struct {
    timestamp: f64,
    location: u32,
    ctrl_key: bool,
    shift_key: bool,
    alt_key: bool,
    meta_key: bool,
    repeat: bool,
    char_code: u32,
    key_code: u32,
    which: u32,
    key: [32]u8,
    code: [32]u8,
    char_value: [32]u8,
    locale: [32]u8,
};

const TouchPoint = extern struct {
    identifier: i32,
    screen_x: i32,
    screen_y: i32,
    client_x: i32,
    client_y: i32,
    page_x: i32,
    page_y: i32,
    is_changed: bool,
    on_target: bool,
    target_x: i32,
    target_y: i32,
    canvas_x: i32,
    canvas_y: i32,
};

const TouchEvent = extern struct {
    timestamp: f64,
    num_touches: i32,
    ctrl_key: bool,
    shift_key: bool,
    alt_key: bool,
    meta_key: bool,
    touches: [32]TouchPoint,
};

const MouseCb = *const fn (event_type: c_int, e: *const MouseEvent, user: ?*anyopaque) callconv(.c) bool;
const WheelCb = *const fn (event_type: c_int, e: *const WheelEvent, user: ?*anyopaque) callconv(.c) bool;
const KeyCb = *const fn (event_type: c_int, e: *const KeyboardEvent, user: ?*anyopaque) callconv(.c) bool;
const TouchCb = *const fn (event_type: c_int, e: *const TouchEvent, user: ?*anyopaque) callconv(.c) bool;
const FocusCb = *const fn (event_type: c_int, e: *const anyopaque, user: ?*anyopaque) callconv(.c) bool;

/// `EM_CALLBACK_THREAD_CONTEXT_CALLING_THREAD` == (pthread_t)0x2.
const calling_thread: ?*anyopaque = @ptrFromInt(2);
/// `EMSCRIPTEN_EVENT_TARGET_WINDOW` == (const char*)2. Keyboard events go to
/// the window: the canvas is not keyboard-focusable.
const window_target: [*:0]const u8 = @ptrFromInt(2);

extern "c" fn emscripten_set_mousemove_callback_on_thread(target: [*:0]const u8, user: ?*anyopaque, use_capture: bool, cb: MouseCb, thread: ?*anyopaque) c_int;
extern "c" fn emscripten_set_mousedown_callback_on_thread(target: [*:0]const u8, user: ?*anyopaque, use_capture: bool, cb: MouseCb, thread: ?*anyopaque) c_int;
extern "c" fn emscripten_set_mouseup_callback_on_thread(target: [*:0]const u8, user: ?*anyopaque, use_capture: bool, cb: MouseCb, thread: ?*anyopaque) c_int;
extern "c" fn emscripten_set_wheel_callback_on_thread(target: [*:0]const u8, user: ?*anyopaque, use_capture: bool, cb: WheelCb, thread: ?*anyopaque) c_int;
extern "c" fn emscripten_set_keydown_callback_on_thread(target: [*:0]const u8, user: ?*anyopaque, use_capture: bool, cb: KeyCb, thread: ?*anyopaque) c_int;
extern "c" fn emscripten_set_keyup_callback_on_thread(target: [*:0]const u8, user: ?*anyopaque, use_capture: bool, cb: KeyCb, thread: ?*anyopaque) c_int;
extern "c" fn emscripten_set_touchstart_callback_on_thread(target: [*:0]const u8, user: ?*anyopaque, use_capture: bool, cb: TouchCb, thread: ?*anyopaque) c_int;
extern "c" fn emscripten_set_touchmove_callback_on_thread(target: [*:0]const u8, user: ?*anyopaque, use_capture: bool, cb: TouchCb, thread: ?*anyopaque) c_int;
extern "c" fn emscripten_set_touchend_callback_on_thread(target: [*:0]const u8, user: ?*anyopaque, use_capture: bool, cb: TouchCb, thread: ?*anyopaque) c_int;
extern "c" fn emscripten_set_touchcancel_callback_on_thread(target: [*:0]const u8, user: ?*anyopaque, use_capture: bool, cb: TouchCb, thread: ?*anyopaque) c_int;
extern "c" fn emscripten_set_blur_callback_on_thread(target: [*:0]const u8, user: ?*anyopaque, use_capture: bool, cb: FocusCb, thread: ?*anyopaque) c_int;
extern "c" fn emscripten_get_canvas_element_size(target: [*:0]const u8, w: *c_int, h: *c_int) c_int;
extern "c" fn emscripten_get_element_css_size(target: [*:0]const u8, w: *f64, h: *f64) c_int;

/// Register the HTML5 callbacks on `canvas_selector` (pointer/touch) and the
/// window (keyboard, blur). Called once by window.zig's web `initWindow`, the
/// counterpart of the desktop `setWindow`.
pub fn initWebInput(canvas_selector: [:0]const u8) void {
    // Emscripten adds a listener per registration: register once, so a
    // close→reopen doesn't double every event.
    if (registered) return;
    registered = true;
    canvas = canvas_selector;
    const c = canvas.ptr;
    _ = emscripten_set_mousemove_callback_on_thread(c, null, true, onMouseMove, calling_thread);
    _ = emscripten_set_mousedown_callback_on_thread(c, null, true, onMouseDown, calling_thread);
    // Releases on the WINDOW: a press on the canvas released after dragging
    // off it must still end, or the button would stay held.
    _ = emscripten_set_mouseup_callback_on_thread(window_target, null, true, onMouseUp, calling_thread);
    _ = emscripten_set_wheel_callback_on_thread(c, null, true, onWheel, calling_thread);
    _ = emscripten_set_touchstart_callback_on_thread(c, null, true, onTouch, calling_thread);
    _ = emscripten_set_touchmove_callback_on_thread(c, null, true, onTouch, calling_thread);
    _ = emscripten_set_touchend_callback_on_thread(c, null, true, onTouch, calling_thread);
    _ = emscripten_set_touchcancel_callback_on_thread(c, null, true, onTouch, calling_thread);
    _ = emscripten_set_keydown_callback_on_thread(window_target, null, true, onKeyDown, calling_thread);
    _ = emscripten_set_keyup_callback_on_thread(window_target, null, true, onKeyUp, calling_thread);
    _ = emscripten_set_blur_callback_on_thread(window_target, null, true, onBlur, calling_thread);
}

/// Latch the callback state accumulated since the last frame.
pub fn newFrame() void {
    for (0..MAX_KEYS) |k| {
        keys_pressed[k] = key_pressed_accum[k];
        keys_released[k] = key_released_accum[k];
        keys_down[k] = live_keys[k];
    }
    key_pressed_accum = @splat(false);
    key_released_accum = @splat(false);
    for (0..MAX_MOUSE_BUTTONS) |b| {
        const cur = live_mouse[b];
        mouse_pressed[b] = mouse_pressed_accum[b] or (cur and !mouse_down[b]);
        mouse_released[b] = mouse_released_accum[b] or (!cur and mouse_down[b]);
        mouse_down[b] = cur;
    }
    mouse_pressed_accum = @splat(false);
    mouse_released_accum = @splat(false);
    mouse_wheel = wheel_accum;
    wheel_accum = 0;
}

// ── Callbacks ───────────────────────────────────────────────────────────

/// CSS pixels (event coordinates) → canvas drawing-buffer pixels.
fn cssToCanvas(x: i32, y: i32) [2]f32 {
    var cw: c_int = 0;
    var ch: c_int = 0;
    var css_w: f64 = 0;
    var css_h: f64 = 0;
    _ = emscripten_get_canvas_element_size(canvas.ptr, &cw, &ch);
    _ = emscripten_get_element_css_size(canvas.ptr, &css_w, &css_h);
    const sx: f32 = if (css_w > 0) @as(f32, @floatFromInt(cw)) / @as(f32, @floatCast(css_w)) else 1;
    const sy: f32 = if (css_h > 0) @as(f32, @floatFromInt(ch)) / @as(f32, @floatCast(css_h)) else 1;
    return .{ @as(f32, @floatFromInt(x)) * sx, @as(f32, @floatFromInt(y)) * sy };
}

/// DOM `MouseEvent.button` (0 left, 1 middle, 2 right) → GLFW numbering
/// (0 left, 1 right, 2 middle).
fn domToGlfwButton(dom: u16) ?usize {
    return switch (dom) {
        0 => 0,
        1 => 2,
        2 => 1,
        else => null,
    };
}

fn setMousePos(e: *const MouseEvent) void {
    const p = cssToCanvas(e.target_x, e.target_y);
    mouse_x = p[0];
    mouse_y = p[1];
}

fn pressButton(b: usize) void {
    live_mouse[b] = true;
    mouse_pressed_accum[b] = true;
}

fn releaseButton(b: usize) void {
    if (!live_mouse[b]) return;
    live_mouse[b] = false;
    mouse_released_accum[b] = true;
}

fn onMouseMove(_: c_int, e: *const MouseEvent, _: ?*anyopaque) callconv(.c) bool {
    setMousePos(e);
    return true;
}

fn onMouseDown(_: c_int, e: *const MouseEvent, _: ?*anyopaque) callconv(.c) bool {
    setMousePos(e);
    if (domToGlfwButton(e.button)) |b| pressButton(b);
    return true;
}

/// Window-level, so the event position is not canvas-relative: keep the last
/// canvas position (from mousemove/mousedown) and only release the button.
/// Returns false so page controls outside the canvas keep their clicks.
fn onMouseUp(_: c_int, e: *const MouseEvent, _: ?*anyopaque) callconv(.c) bool {
    if (domToGlfwButton(e.button)) |b| releaseButton(b);
    return false;
}

fn onWheel(_: c_int, e: *const WheelEvent, _: ?*anyopaque) callconv(.c) bool {
    setMousePos(&e.mouse);
    wheel_accum += wheelNotches(e.delta_y, e.delta_mode);
    return true;
}

/// DOM wheel delta → GLFW-style notches (+up). deltaMode 0 = pixels (~100 a
/// notch), 1 = lines, 2 = pages. Same normalisation as labelle-bgfx.
fn wheelNotches(delta_y: f64, delta_mode: u32) f32 {
    const raw: f32 = @floatCast(-delta_y);
    return switch (delta_mode) {
        0 => raw / 100.0,
        1 => raw,
        else => raw * 3.0,
    };
}

// html5.h event type ids.
const EVENT_TOUCHSTART = 22;
const EVENT_TOUCHEND = 23;
const EVENT_TOUCHCANCEL = 25;

fn onTouch(event_type: c_int, e: *const TouchEvent, _: ?*anyopaque) callconv(.c) bool {
    const n: usize = @intCast(std.math.clamp(e.num_touches, 0, 32));
    const touches = e.touches[0..n];
    if (!touch_active) {
        // A new primary pointer: the first point that just went down.
        if (event_type != EVENT_TOUCHSTART) return true;
        for (touches) |t| {
            if (!t.is_changed) continue;
            touch_active = true;
            touch_id = t.identifier;
            setTouchPos(t);
            pressButton(0);
            break;
        }
        return true;
    }
    // Follow the primary pointer until its own touchend/touchcancel (Emscripten
    // lists the ended point among the touches, flagged `is_changed`).
    for (touches) |t| {
        if (t.identifier != touch_id) continue;
        setTouchPos(t);
        const ended = (event_type == EVENT_TOUCHEND or event_type == EVENT_TOUCHCANCEL) and t.is_changed;
        if (ended) {
            touch_active = false;
            releaseButton(0);
        }
        break;
    }
    return true;
}

fn setTouchPos(t: TouchPoint) void {
    const p = cssToCanvas(t.target_x, t.target_y);
    touch_x = p[0];
    touch_y = p[1];
    mouse_x = p[0];
    mouse_y = p[1];
}

/// Physical `KeyboardEvent.code` → GLFW key code (the engine's KeyboardKey),
/// or null when unmapped. Letters and top-row digits coincide with ASCII.
pub fn codeToGlfwKey(code: []const u8) ?u32 {
    const eql = std.mem.eql;
    if (code.len == 4 and eql(u8, code[0..3], "Key") and code[3] >= 'A' and code[3] <= 'Z') return code[3];
    if (code.len == 6 and eql(u8, code[0..5], "Digit") and code[5] >= '0' and code[5] <= '9') return code[5];
    if (code.len >= 2 and code.len <= 3 and code[0] == 'F') {
        const n = std.fmt.parseInt(u32, code[1..], 10) catch return null;
        if (n >= 1 and n <= 12) return 289 + n; // GLFW_KEY_F1 = 290
        return null;
    }
    const table = [_]struct { []const u8, u32 }{
        .{ "Space", 32 },        .{ "Quote", 39 },         .{ "Comma", 44 },
        .{ "Minus", 45 },        .{ "Period", 46 },        .{ "Slash", 47 },
        .{ "Semicolon", 59 },    .{ "Equal", 61 },         .{ "BracketLeft", 91 },
        .{ "Backslash", 92 },    .{ "BracketRight", 93 },  .{ "Backquote", 96 },
        .{ "Escape", 256 },      .{ "Enter", 257 },        .{ "Tab", 258 },
        .{ "Backspace", 259 },   .{ "Insert", 260 },       .{ "Delete", 261 },
        .{ "ArrowRight", 262 },  .{ "ArrowLeft", 263 },    .{ "ArrowDown", 264 },
        .{ "ArrowUp", 265 },     .{ "PageUp", 266 },       .{ "PageDown", 267 },
        .{ "Home", 268 },        .{ "End", 269 },          .{ "ShiftLeft", 340 },
        .{ "ControlLeft", 341 }, .{ "AltLeft", 342 },      .{ "MetaLeft", 343 },
        .{ "ShiftRight", 344 },  .{ "ControlRight", 345 }, .{ "AltRight", 346 },
        .{ "MetaRight", 347 },
    };
    for (table) |entry| {
        if (eql(u8, code, entry[0])) return entry[1];
    }
    return null;
}

/// Whether to swallow the key's default browser action. Mapped game keys are
/// swallowed (arrows and space would scroll the page, F5 would reload it),
/// except with Ctrl/Meta held so browser shortcuts keep working.
fn swallow(e: *const KeyboardEvent, mapped: bool) bool {
    return mapped and !e.ctrl_key and !e.meta_key;
}

fn onKeyDown(_: c_int, e: *const KeyboardEvent, _: ?*anyopaque) callconv(.c) bool {
    const key = codeToGlfwKey(std.mem.sliceTo(&e.code, 0)) orelse return false;
    if (key < MAX_KEYS) {
        if (!live_keys[key]) key_pressed_accum[key] = true;
        live_keys[key] = true;
    }
    return swallow(e, true);
}

fn onKeyUp(_: c_int, e: *const KeyboardEvent, _: ?*anyopaque) callconv(.c) bool {
    const key = codeToGlfwKey(std.mem.sliceTo(&e.code, 0)) orelse return false;
    if (key < MAX_KEYS and live_keys[key]) {
        live_keys[key] = false;
        key_released_accum[key] = true;
    }
    return swallow(e, true);
}

/// A key or button held while the tab loses focus never gets its up event:
/// release everything so nothing sticks.
fn onBlur(_: c_int, _: *const anyopaque, _: ?*anyopaque) callconv(.c) bool {
    for (0..MAX_KEYS) |k| {
        if (live_keys[k]) {
            live_keys[k] = false;
            key_released_accum[k] = true;
        }
    }
    for (0..MAX_MOUSE_BUTTONS) |b| releaseButton(b);
    touch_active = false;
    return false;
}

// ── Keyboard ──────────────────────────────────────────────

pub fn isKeyDown(key: u32) bool {
    return key < MAX_KEYS and keys_down[key];
}

pub fn isKeyPressed(key: u32) bool {
    return key < MAX_KEYS and keys_pressed[key];
}

pub fn isKeyReleased(key: u32) bool {
    return key < MAX_KEYS and keys_released[key];
}

// ── Mouse ─────────────────────────────────────────────────

pub fn getMouseX() f32 {
    return mouse_x;
}

pub fn getMouseY() f32 {
    return mouse_y;
}

pub fn isMouseButtonDown(button: u32) bool {
    return button < MAX_MOUSE_BUTTONS and mouse_down[button];
}

pub fn isMouseButtonPressed(button: u32) bool {
    return button < MAX_MOUSE_BUTTONS and mouse_pressed[button];
}

pub fn isMouseButtonReleased(button: u32) bool {
    return button < MAX_MOUSE_BUTTONS and mouse_released[button];
}

pub fn getMouseWheelMove() f32 {
    return mouse_wheel;
}

// ── Touch (primary pointer only) ──────────────────────────

pub fn getTouchCount() u32 {
    return if (touch_active) 1 else 0;
}

pub fn getTouchX(index: u32) f32 {
    return if (index == 0 and touch_active) touch_x else 0;
}

pub fn getTouchY(index: u32) f32 {
    return if (index == 0 and touch_active) touch_y else 0;
}

pub fn getTouchId(index: u32) u64 {
    return if (index == 0 and touch_active) @intCast(@as(u32, @bitCast(touch_id))) else 0;
}

// ── Gamepad (not on the web yet) ──────────────────────────

pub fn isGamepadAvailable(gamepad: u32) bool {
    _ = gamepad;
    return false;
}

pub fn isGamepadButtonDown(gamepad: u32, button: u32) bool {
    _ = gamepad;
    _ = button;
    return false;
}

pub fn isGamepadButtonPressed(gamepad: u32, button: u32) bool {
    _ = gamepad;
    _ = button;
    return false;
}

pub fn getGamepadAxisValue(gamepad: u32, axis: u32) f32 {
    _ = gamepad;
    _ = axis;
    return 0;
}

test "codeToGlfwKey maps physical codes to GLFW key codes" {
    try std.testing.expectEqual(@as(?u32, 87), codeToGlfwKey("KeyW"));
    try std.testing.expectEqual(@as(?u32, 48), codeToGlfwKey("Digit0"));
    try std.testing.expectEqual(@as(?u32, 256), codeToGlfwKey("Escape"));
    try std.testing.expectEqual(@as(?u32, 265), codeToGlfwKey("ArrowUp"));
    try std.testing.expectEqual(@as(?u32, 32), codeToGlfwKey("Space"));
    try std.testing.expectEqual(@as(?u32, 290), codeToGlfwKey("F1"));
    try std.testing.expectEqual(@as(?u32, 301), codeToGlfwKey("F12"));
    try std.testing.expectEqual(@as(?u32, null), codeToGlfwKey("F13"));
    try std.testing.expectEqual(@as(?u32, null), codeToGlfwKey("Numpad1"));
}

test "wheel deltas normalise to notches, +up" {
    try std.testing.expectEqual(@as(f32, 1), wheelNotches(-100, 0));
    try std.testing.expectEqual(@as(f32, -2), wheelNotches(2, 1));
    try std.testing.expectEqual(@as(f32, 3), wheelNotches(-1, 2));
}
