# labelle-wgpu

The **wgpu** (WebGPU via [wgpu-native](https://github.com/gfx-rs/wgpu-native)) rendering backend for the [labelle](https://github.com/labelle-toolkit) 2D engine, as an **out-of-tree pluggable backend** (labelle-assembler#386).

On the desktop it has a loop-style lifecycle: GLFW supplies the native window for wgpu-native on macOS (Metal), Windows (Win32), and Linux (X11 or Wayland, whichever GLFW selects).

It also builds for the browser (`wasm32-emscripten`), rendering through the browser's WebGPU. See [Web](#web).

## Use it

In a labelle project's `project.labelle`:

```zig
.backend = .wgpu,
.backend_package = .{ .name = "wgpu", .repo = "github.com/labelle-toolkit/labelle-wgpu", .version = "0.5.0" },
```

Requires Zig 0.17.1 (labelle CLI 5.0.0 or newer, engine 5.x). The Zig 0.16 line stays on the `zig-0.16` branch (v0.3.0).

With labelle-assembler 0.129.0 or newer, `.backend = .wgpu` alone resolves to 0.4.0; the `.backend_package` line pins 0.5.0.

Renders with 4x MSAA and vsync (`fifo`). `setVsync(false)` switches to `immediate` or `mailbox` when the surface offers one, and the project's `fps` caps the loop. Gamepads are read through GLFW's gamepad mappings.

## Layout

- `src/` — the four backend modules: `gfx`, `window`, `input`, `audio`
- `src/web/` — the browser pieces: `wgpu.zig` (WebGPU binding for emdawnwebgpu), `input.zig` (HTML5 input), `platform.zig` (canvas, clock, fullscreen)
- `backend.manifest.zon` + `build_fragments/` — drive the assembler's manifest-splice codegen (desktop)
- `backend.manifest.v2.zon` + `backend.hook.zig` — the v2 manifest; its wasm platform entry and the hook's emcc link
- `templates/desktop.txt`, `templates/wasm.txt` — the generated `main()` (desktop loop, browser frame callback)
- `example/` — a standalone wgpu demo (desktop and browser)

## Build

```sh
zig build test          # host-target unit tests (WAV parser + module compile)
cd example && zig build  # the demo (macOS: links Metal/QuartzCore/Foundation)
```

On Linux, build with the GLFW dependencies listed in [CI](.github/workflows/ci.yml). Run `zig build run` from `example/` in an X11 or Wayland session with a Vulkan driver available.

## Web

```sh
cd example
EMSDK=/path/to/emsdk zig build -Dtarget=wasm32-emscripten   # zig-out/web/wgpu-demo.{html,js,wasm}
cd zig-out/web && python3 -m http.server 8000                 # open http://localhost:8000/wgpu-demo.html
```

Needs emcc 4.0.23 (from `EMSDK`, or the lazy `emsdk` package once `emsdk install latest` has run in it). `src/web/wgpu.zig` is laid out against the emdawnwebgpu port that emcc 4.0.23 pins; with another emcc, run `zig build web-abi-check -Dtarget=wasm32-emscripten` first, since a different port header can link and then misbehave at run time. It also needs a browser with WebGPU (verified in Chrome on macOS). The first link downloads Emscripten's `emdawnwebgpu` port.

How it works:

- WebGPU comes from Emscripten's `emdawnwebgpu` port (`--use-port=emdawnwebgpu`). `wgpu_native_zig` follows wgpu-native v25's `webgpu.h`, which has different enum values and struct layouts from the header emdawnwebgpu ships, so the web build binds that header in `src/web/wgpu.zig` instead. It has the same Zig API as `wgpu_native_zig`, so the renderer in `src/window.zig` is shared with the desktop. `zig build web-abi-check -Dtarget=wasm32-emscripten` (with `EMSDK` set) checks the binding against the C header.
- The adapter and device are requested with callbacks, without ASYNCIFY. Frames before the device exists are dropped. The browser drives the frame through `emscripten_set_main_loop`, and the surface is the `#canvas` element.
- Input comes from Emscripten HTML5 callbacks: mouse, wheel, keyboard by physical key, and the first touch point as mouse button 0. This matches labelle-bgfx's web input.
- Not on the web yet: gamepads, audio output (the mixer runs but nothing plays), present modes other than `fifo`, and pthread builds (untested).
