# labelle-wgpu

The **wgpu** (WebGPU via [wgpu-native](https://github.com/gfx-rs/wgpu-native)) rendering backend for the [labelle](https://github.com/labelle-toolkit) 2D engine, as an **out-of-tree pluggable backend** (labelle-assembler#386).

Desktop-only with a loop-style lifecycle. GLFW supplies the native window for wgpu-native on macOS (Metal), Windows (Win32), and Linux (X11 or Wayland, whichever GLFW selects).

## Use it

In a labelle project's `project.labelle`:

```zig
.backend = .wgpu,
.backend_package = .{ .name = "wgpu", .repo = "github.com/labelle-toolkit/labelle-wgpu", .version = "0.6.0" },
```

Requires Zig 0.17.1 (labelle CLI 5.0.0 or newer, engine 5.x). The Zig 0.16 line stays on the `zig-0.16` branch (v0.3.0).

With labelle-assembler 0.130.0 or newer, `.backend = .wgpu` alone resolves to 0.6.0; with older assemblers, keep the `.backend_package` line.

Renders with 4x MSAA and vsync (`fifo`). Audio plays through miniaudio (WAV, OGG, MP3), and TTF/OTF fonts load through the font-atlas seam. `setVsync(false)` switches to `immediate` or `mailbox` when the surface offers one, and the project's `fps` caps the loop.

## Gamepads

With `.gamepad = .auto` gamepads come from the shared windowless-SDL source ([labelle-sdl-gamepad](https://github.com/labelle-toolkit/labelle-sdl-gamepad)), the same one labelle-bgfx uses, so the build links SDL2: install it with `brew install sdl2` on macOS or `libsdl2-dev` on Debian/Ubuntu; on Windows point `LABELLE_SDL2_LIB` at the directory holding `SDL2.dll`. `.gamepad_hidapi = true` also turns on SDL's raw-HID drivers (Switch-mode Nintendo and 8BitDo pads), at the cost of a few seconds' stall when such a pad connects on some platforms.

With `.gamepad = .none` (what an unset `.gamepad` means for wgpu from labelle-assembler 0.130.0 on, as for bgfx) no SDL is linked and gamepads are read through GLFW's gamepad mappings; a controller GLFW cannot map (for example a Switch Pro controller in Switch mode) then reads as released.

Building the package directly, the same switches are `-Dgamepad_enabled=false` and `-Dgamepad_hidapi=true`.

`labelle run --screenshot=<path> [--after=<dur>]` writes the frame at exactly `<path>`: PNG, or TGA/BMP when the path ends in `.tga`/`.bmp`. `--headless` hides the window (a display server is still needed), `--uncapped` turns vsync and the `fps` cap off, and `--ticks=N` exits after N frames. The demo in `example/` takes the same `LABELLE_SCREENSHOT_PATH` / `LABELLE_HEADLESS` variables.

## Layout

- `src/` — the four backend modules: `gfx`, `window`, `input`, `audio`
- `backend.manifest.zon` + `build_fragments/` — drive the assembler's manifest-splice codegen
- `templates/desktop.txt` — the generated `main()` run-loop
- `example/` — a standalone desktop wgpu demo

## Build

```sh
zig build test          # host-target unit tests (WAV parser + module compile)
cd example && zig build  # the demo (macOS: links Metal/QuartzCore/Foundation)
```

On Linux, build with the GLFW and SDL2 dependencies listed in [CI](.github/workflows/ci.yml). Run `zig build run` from `example/` in an X11 or Wayland session with a Vulkan driver available.
