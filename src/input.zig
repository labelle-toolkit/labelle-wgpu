/// WebGPU input backend — satisfies the engine InputInterface(Impl) contract.
/// Uses GLFW for keyboard/mouse (wgpu doesn't provide input). Gamepads come
/// from the shared windowless-SDL source by default (`.gamepad = .auto`), or
/// from GLFW when that source is opted out (`.gamepad = .none`).
// Contract-version tags (labelle-assembler#453 item 1). The assembler emits
// directional `@compileError` version asserts in the generated game's main.zig
// comparing these against labelle-core's `*_CONTRACT_VERSION` consts. v1 is the
// initial revision of each contract.
pub const targets_input_contract: u32 = 1;
const std = @import("std");
const builtin = @import("builtin");
const glfw = @import("zglfw");
const build_options = @import("build_options");

// Desktop gamepad source toggle, forwarded from build.zig (same option names
// and defaults as labelle-bgfx). When `gamepad_enabled` is true (default,
// `.gamepad = .auto`) the shared windowless-SDL gamepad source
// (labelle-sdl-gamepad) is wired in and the four gamepad getters below route
// to it: SDL's drivers read controllers GLFW has no mapping for (with
// `gamepad_hidapi`, also Switch-mode Nintendo / 8BitDo pads over raw HID).
// When false (`.gamepad = .none`) the `sdl_gamepad` module is not in the build
// graph, so it must not be `@import`ed, and the getters use GLFW.
const gamepad_enabled = build_options.gamepad_enabled;
// Opt-in for SDL's HIDAPI raw-HID decode; OFF by default because HIDAPI's
// per-connect init can stall the render thread for seconds on some platforms.
// Pushed into the source before its lazy SDL init.
const gamepad_hidapi = build_options.gamepad_hidapi;

// Matches `targetIsDesktop` in build.zig: the build wires `sdl_gamepad` only
// when (gamepad_enabled AND desktop), so the `@import` is gated the same way
// and lives in the taken comptime branch only.
const target_is_desktop = blk: {
    const t = builtin.target;
    if (t.abi == .android or t.abi == .androideabi) break :blk false;
    if (t.cpu.arch.isWasm()) break :blk false;
    break :blk switch (t.os.tag) {
        .macos, .windows, .linux => true,
        else => false,
    };
};

const sdl_gp = if (gamepad_enabled and target_is_desktop) @import("sdl_gamepad") else struct {
    pub const is_desktop = false;
};

/// Gamepad state comes from the shared SDL source instead of GLFW. Resolved
/// at comptime so the unused path is eliminated.
const use_sdl_gamepad = gamepad_enabled and sdl_gp.is_desktop;

const MAX_KEYS = 512;
const MAX_MOUSE_BUTTONS = 8;

var keys_down: [MAX_KEYS]bool = @splat(false);
var keys_pressed: [MAX_KEYS]bool = @splat(false);
var keys_released: [MAX_KEYS]bool = @splat(false);

var mouse_down: [MAX_MOUSE_BUTTONS]bool = @splat(false);
var mouse_pressed: [MAX_MOUSE_BUTTONS]bool = @splat(false);
var mouse_released: [MAX_MOUSE_BUTTONS]bool = @splat(false);

var mouse_x: f32 = 0;
var mouse_y: f32 = 0;
var mouse_wheel: f32 = 0;

var glfw_window: ?*glfw.Window = null;

/// Bind to a GLFW window for input polling.
pub fn setWindow(win: *glfw.Window) void {
    glfw_window = win;
    _ = win.setScrollCallback(scrollCallback);
}

fn scrollCallback(_: *glfw.Window, _: f64, yoffset: f64) callconv(.c) void {
    mouse_wheel = @floatCast(yoffset);
}

/// Call at the start of each frame to reset per-frame state and poll GLFW.
pub fn newFrame() void {
    keys_pressed = @splat(false);
    keys_released = @splat(false);
    mouse_pressed = @splat(false);
    mouse_released = @splat(false);
    mouse_wheel = 0;

    glfw.pollEvents();
    // Gamepad edges for this frame's `isGamepadButtonPressed`. The SDL source
    // is pumped once per frame: `update()` lazily inits SDL (no window),
    // handles hotplug and refreshes its own button snapshot, so the GLFW
    // snapshot is skipped. With `.gamepad = .none` the GLFW snapshot is kept.
    if (comptime use_sdl_gamepad) {
        sdl_gp.hidapi_enabled = gamepad_hidapi;
        sdl_gp.Source.update();
    } else {
        snapshotGamepads();
    }

    if (glfw_window) |win| {
        // GLFW's cursor position is in LOGICAL window coordinates, but the
        // engine maps input against the PHYSICAL framebuffer (gfx now renders
        // at framebuffer pixels and `gfx.setScreenSize` receives them). Scale
        // the cursor to framebuffer pixels using the window's own
        // framebuffer/logical ratio so HiDPI/Retina hit-testing lands
        // correctly: the camera's `framebufferToWorld` → `gfx.screenToDesign`
        // then maps these physical pixels back to design space. Mirrors the
        // bgfx backend's input scaling.
        const pos = win.getCursorPos();
        const fb = win.getFramebufferSize();
        const ws = win.getSize();
        const sx: f64 = if (ws[0] > 0) @as(f64, @floatFromInt(fb[0])) / @as(f64, @floatFromInt(ws[0])) else 1.0;
        const sy: f64 = if (ws[1] > 0) @as(f64, @floatFromInt(fb[1])) / @as(f64, @floatFromInt(ws[1])) else 1.0;
        mouse_x = @floatCast(pos[0] * sx);
        mouse_y = @floatCast(pos[1] * sy);

        // Derive this-frame mouse button press/release EDGES. GLFW exposes only
        // live down-state, so compare each button against `mouse_down[]` (the
        // persisted previous-frame state) to set the one-frame
        // `mouse_pressed`/`mouse_released` arrays the engine's
        // `isMouseButtonPressed`/`Released` read. Without this they were always
        // false; only live-poll `isMouseButtonDown` worked. Mirrors bgfx.
        for (0..MAX_MOUSE_BUTTONS) |b| {
            const cur = win.getMouseButton(@fromBackingInt(@intCast(b))) == .press;
            if (cur and !mouse_down[b]) mouse_pressed[b] = true;
            if (!cur and mouse_down[b]) mouse_released[b] = true;
            mouse_down[b] = cur;
        }
    }
}

// ── Keyboard ──────────────────────────────────────────────

pub fn isKeyDown(key: u32) bool {
    if (glfw_window) |win| {
        return win.getKey(@fromBackingInt(@intCast(key))) == .press;
    }
    return false;
}

pub fn isKeyPressed(key: u32) bool {
    return if (key < MAX_KEYS) keys_pressed[key] else false;
}

pub fn isKeyReleased(key: u32) bool {
    return if (key < MAX_KEYS) keys_released[key] else false;
}

// ── Mouse ─────────────────────────────────────────────────

pub fn getMouseX() f32 {
    return mouse_x;
}

pub fn getMouseY() f32 {
    return mouse_y;
}

pub fn isMouseButtonDown(button: u32) bool {
    if (glfw_window) |win| {
        return win.getMouseButton(@fromBackingInt(@intCast(button))) == .press;
    }
    return false;
}

pub fn isMouseButtonPressed(button: u32) bool {
    return if (button < MAX_MOUSE_BUTTONS) mouse_pressed[button] else false;
}

pub fn isMouseButtonReleased(button: u32) bool {
    return if (button < MAX_MOUSE_BUTTONS) mouse_released[button] else false;
}

pub fn getMouseWheelMove() f32 {
    return mouse_wheel;
}

// ── Touch ─────────────────────────────────────────────────

pub fn getTouchCount() u32 {
    return 0; // GLFW desktop: no touch support
}

pub fn getTouchX(index: u32) f32 {
    _ = index;
    return 0;
}

pub fn getTouchY(index: u32) f32 {
    _ = index;
    return 0;
}

pub fn getTouchId(index: u32) u64 {
    _ = index;
    return 0;
}

// ── Gamepad ───────────────────────────────────────────────
//
// Default (`.gamepad = .auto`): the shared SDL source (labelle-sdl-gamepad),
// which already reports the canonical numbering. SDL triggers read [0,1].
//
// `.gamepad = .none`: GLFW gamepad state, translated to the engine's canonical
// raylib-compatible numbering: buttons [0,17], axes [0,5] (LX, LY, RX, RY, LT, RT). Same mapping
// as labelle-bgfx's GLFW path, so a game reads the same codes on both
// backends. The two "trigger as button" codes (10 = LEFT_TRIGGER_2, 12 =
// RIGHT_TRIGGER_2) come from the analog trigger axes.
//
// A controller is readable only when GLFW has an SDL gamecontroller mapping
// for its GUID. One it cannot map (e.g. a Switch Pro controller in Switch
// mode) reports present (`isGamepadAvailable`) but reads as released / 0;
// use the default SDL source for those. On macOS, reading a controller also
// needs Input Monitoring permission for the host binary.
const MAX_GAMEPADS = 16; // GLFW joystick slots 0..15
const CANON_BUTTON_COUNT = 18; // canonical GamepadButton range [0,17]
// GLFW triggers rest at -1 and reach +1 fully pressed.
const TRIGGER_BUTTON_THRESHOLD: f32 = 0.0;

// Rising-edge bookkeeping for `isGamepadButtonPressed`, taken in `newFrame`
// right after `pollEvents`.
var gp_prev_down: [MAX_GAMEPADS][CANON_BUTTON_COUNT]bool = @splat(@splat(false));
var gp_pressed: [MAX_GAMEPADS][CANON_BUTTON_COUNT]bool = @splat(@splat(false));

/// Canonical button -> GLFW gamepad button, or null for the trigger buttons
/// (10/12, read from the axes) and codes with no GLFW equivalent (0 = UNKNOWN).
fn canonToGlfwButton(button: u32) ?glfw.Gamepad.Button {
    return switch (button) {
        1 => .dpad_up,
        2 => .dpad_right,
        3 => .dpad_down,
        4 => .dpad_left,
        5 => .y, // RIGHT_FACE_UP
        6 => .b, // RIGHT_FACE_RIGHT
        7 => .a, // RIGHT_FACE_DOWN
        8 => .x, // RIGHT_FACE_LEFT
        9 => .left_bumper, // LEFT_TRIGGER_1
        11 => .right_bumper, // RIGHT_TRIGGER_1
        13 => .back, // MIDDLE_LEFT
        14 => .guide, // MIDDLE
        15 => .start, // MIDDLE_RIGHT
        16 => .left_thumb,
        17 => .right_thumb,
        else => null,
    };
}

/// Resolve a canonical button against a fetched GLFW gamepad state.
fn glfwButtonDown(state: glfw.Gamepad.State, button: u32) bool {
    if (button == 10) return state.axes[@backingInt(glfw.Gamepad.Axis.left_trigger)] > TRIGGER_BUTTON_THRESHOLD;
    if (button == 12) return state.axes[@backingInt(glfw.Gamepad.Axis.right_trigger)] > TRIGGER_BUTTON_THRESHOLD;
    const gb = canonToGlfwButton(button) orelse return false;
    return state.buttons[@backingInt(gb)] == .press;
}

/// GLFW's state for gamepad slot `g`, or null when the slot holds no mapped
/// gamepad (absent, disconnected, or a joystick GLFW cannot map).
fn gamepadState(g: u32) ?glfw.Gamepad.State {
    if (g >= MAX_GAMEPADS) return null;
    const pad: glfw.Gamepad = @fromBackingInt(@intCast(@as(c_int, @intCast(g))));
    if (!glfw.joystickIsGamepad(@fromBackingInt(@intCast(@as(c_int, @intCast(g)))))) return null;
    return glfw.getGamepadState(pad) catch null;
}

/// Record every slot's button edges for this frame. One state read per slot.
fn snapshotGamepads() void {
    var g: u32 = 0;
    while (g < MAX_GAMEPADS) : (g += 1) {
        const state = gamepadState(g) orelse {
            gp_pressed[g] = @splat(false);
            gp_prev_down[g] = @splat(false);
            continue;
        };
        updateEdges(g, state);
    }
}

fn updateEdges(g: u32, state: glfw.Gamepad.State) void {
    var b: u32 = 0;
    while (b < CANON_BUTTON_COUNT) : (b += 1) {
        const now = glfwButtonDown(state, b);
        gp_pressed[g][b] = now and !gp_prev_down[g][b];
        gp_prev_down[g][b] = now;
    }
}

pub fn isGamepadAvailable(gamepad: u32) bool {
    if (comptime use_sdl_gamepad) return sdl_gp.Source.isAvailable(gamepad);
    if (gamepad >= MAX_GAMEPADS) return false;
    return glfw.joystickPresent(@fromBackingInt(@intCast(gamepad)));
}

pub fn isGamepadButtonDown(gamepad: u32, button: u32) bool {
    if (comptime use_sdl_gamepad) return sdl_gp.Source.isButtonDown(gamepad, button);
    if (button >= CANON_BUTTON_COUNT) return false;
    const state = gamepadState(gamepad) orelse return false;
    return glfwButtonDown(state, button);
}

pub fn isGamepadButtonPressed(gamepad: u32, button: u32) bool {
    if (comptime use_sdl_gamepad) return sdl_gp.Source.isButtonPressed(gamepad, button);
    return glfwButtonPressed(gamepad, button);
}

/// GLFW-path rising edge, computed in `newFrame` by `snapshotGamepads`.
fn glfwButtonPressed(gamepad: u32, button: u32) bool {
    if (gamepad >= MAX_GAMEPADS or button >= CANON_BUTTON_COUNT) return false;
    return gp_pressed[gamepad][button];
}

/// Canonical axes 0..5 are GLFW's axes 0..5 (LX, LY, RX, RY, LT, RT).
pub fn getGamepadAxisValue(gamepad: u32, axis: u32) f32 {
    if (comptime use_sdl_gamepad) return sdl_gp.Source.axisValue(gamepad, axis);
    if (axis >= glfw.Gamepad.Axis.count) return 0;
    const state = gamepadState(gamepad) orelse return 0;
    return state.axes[axis];
}

test "gamepad: canonical buttons map to GLFW's standard layout" {
    var st: glfw.Gamepad.State = .{};
    st.buttons[@backingInt(glfw.Gamepad.Button.a)] = .press;
    st.buttons[@backingInt(glfw.Gamepad.Button.dpad_left)] = .press;
    try std.testing.expect(glfwButtonDown(st, 7)); // RIGHT_FACE_DOWN
    try std.testing.expect(glfwButtonDown(st, 4)); // LEFT_FACE_LEFT
    try std.testing.expect(!glfwButtonDown(st, 6)); // RIGHT_FACE_RIGHT
    try std.testing.expect(!glfwButtonDown(st, 0)); // UNKNOWN
}

test "gamepad: trigger buttons come from the trigger axes" {
    var st: glfw.Gamepad.State = .{};
    st.axes[@backingInt(glfw.Gamepad.Axis.left_trigger)] = -1.0; // at rest
    st.axes[@backingInt(glfw.Gamepad.Axis.right_trigger)] = 0.8;
    try std.testing.expect(!glfwButtonDown(st, 10));
    try std.testing.expect(glfwButtonDown(st, 12));
}

test "gamepad: pressed is a rising edge" {
    var st: glfw.Gamepad.State = .{};
    st.buttons[@backingInt(glfw.Gamepad.Button.start)] = .press;
    gp_prev_down[3] = @splat(false);
    updateEdges(3, st);
    try std.testing.expect(glfwButtonPressed(3, 15));
    updateEdges(3, st); // still held
    try std.testing.expect(!glfwButtonPressed(3, 15));
    try std.testing.expect(!glfwButtonPressed(99, 15));
}

test "gamepad: getters are safe with no controller attached" {
    // Exercises whichever source this build routes to (SDL by default, GLFW
    // with -Dgamepad_enabled=false). Out-of-range slots read as absent on both.
    try std.testing.expect(!isGamepadAvailable(99));
    try std.testing.expect(!isGamepadButtonDown(99, 7));
    try std.testing.expect(!isGamepadButtonPressed(99, 7));
    try std.testing.expectEqual(@as(f32, 0), getGamepadAxisValue(99, 0));
    if (comptime use_sdl_gamepad) {
        // SDL is initialized lazily by `newFrame`; before that every slot is
        // empty, and the queries never touch SDL.
        try std.testing.expect(!isGamepadAvailable(0));
        try std.testing.expect(!isGamepadButtonDown(0, 7));
        try std.testing.expect(!isGamepadButtonPressed(0, 7));
        try std.testing.expectEqual(@as(f32, 0), getGamepadAxisValue(0, 0));
    }
}
