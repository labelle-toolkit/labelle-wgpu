# labelle-wgpu

The **wgpu** (WebGPU via [wgpu-native](https://github.com/gfx-rs/wgpu-native)) rendering backend for the [labelle](https://github.com/labelle-toolkit) 2D engine, as an **out-of-tree pluggable backend** (labelle-assembler#386).

Desktop-only with a loop-style lifecycle. GLFW supplies the native window for wgpu-native on macOS (Metal), Windows (Win32), and Linux (X11 or Wayland, whichever GLFW selects).

## Use it

In a labelle project's `project.labelle`:

```zig
.backend = .wgpu,
.backend_package = .{ .name = "wgpu", .repo = "github.com/labelle-toolkit/labelle-wgpu", .version = "0.5.0" },
```

Requires Zig 0.17.1 (labelle CLI 5.0.0 or newer, engine 5.x). The Zig 0.16 line stays on the `zig-0.16` branch (v0.3.0).

With labelle-assembler 0.129.0 or newer, `.backend = .wgpu` alone resolves to 0.4.0; the `.backend_package` line pins 0.5.0.

Renders with 4x MSAA and vsync (`fifo`). `setVsync(false)` switches to `immediate` or `mailbox` when the surface offers one, and the project's `fps` caps the loop. Gamepads are read through GLFW's gamepad mappings.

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

On Linux, build with the GLFW dependencies listed in [CI](.github/workflows/ci.yml). Run `zig build run` from `example/` in an X11 or Wayland session with a Vulkan driver available.
