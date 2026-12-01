# labelle-wgpu

The **wgpu** (WebGPU via [wgpu-native](https://github.com/gfx-rs/wgpu-native)) rendering backend for the [labelle](https://github.com/labelle-toolkit) 2D engine, as an **out-of-tree pluggable backend** (labelle-assembler#386).

Desktop-only with a loop-style lifecycle. GLFW supplies the native window for wgpu-native on macOS (Metal), Windows (Win32), and Linux (X11 or Wayland, whichever GLFW selects).

## Use it

In a labelle project's `project.labelle`:

```zig
.backend = .wgpu,
.backend_package = .{ .name = "wgpu", .repo = "github.com/labelle-toolkit/labelle-wgpu", .version = "0.4.0" },
```

Requires Zig 0.17.1 (labelle CLI 5.0.0 or newer, engine 5.x). The Zig 0.16 line stays on the `zig-0.16` branch (v0.3.0).

(Once `.backend = .wgpu` is flipped to resolve here by default, the `.backend_package` line is optional.)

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
