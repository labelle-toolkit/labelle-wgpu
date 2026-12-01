const std = @import("std");
const builtin = @import("builtin");
// SDL2 link + the one-line "SDL2 not found" failure (labelle-cli#471 S2).
// Same file as labelle-bgfx / labelle-raylib.
const sdl2_link = @import("sdl2_link.zig");

/// True when `t` is a native desktop OS (matches the shared sdl_gamepad
/// source's comptime `is_desktop` and `target_is_desktop` in src/input.zig):
/// only there is the SDL source wired and SDL2 linked.
fn targetIsDesktop(t: std.Target) bool {
    if (t.abi == .android or t.abi == .androideabi) return false;
    if (t.cpu.arch.isWasm()) return false;
    return switch (t.os.tag) {
        .macos, .windows, .linux => true,
        else => false,
    };
}

/// macOS Homebrew SDL2 library path for a NATIVE macOS host build (Zig does
/// not search Homebrew by default). Null when cross-compiling or on
/// Linux/Windows (system search, or `LABELLE_SDL2_LIB` on Windows). No include
/// path is needed: sdl_gamepad declares its SDL calls with `extern fn`.
fn sdlLibPath(b: *std.Build, target_os: std.Target.Os.Tag, host_os: std.Target.Os.Tag) ?[]const u8 {
    if (target_os != .macos or host_os != .macos) return null;
    if (dirExists(b, "/opt/homebrew/lib")) return "/opt/homebrew/lib";
    if (dirExists(b, "/usr/local/lib")) return "/usr/local/lib";
    return null;
}

/// Host filesystem probe at configure time. Zig 0.17 caches the configure
/// result and `dependOnDirectoryMetadata` fails for a missing path (the case
/// being asked about), so the probe poisons the configure cache instead.
fn dirExists(b: *std.Build, path: []const u8) bool {
    b.graph.poisonCache();
    std.Io.Dir.accessAbsolute(b.graph.io, path, .{}) catch return false;
    return true;
}

/// What the `input` module imports. One `build_options` module instance is
/// shared by every input module (two `createModule()` calls on the same
/// `Options` would root one generated file in two modules, which Zig rejects).
const InputDeps = struct {
    zglfw: *std.Build.Module,
    build_options: *std.Build.Module,
    sdl_gamepad: ?*std.Build.Module,
};

/// Wire `mod` (rooted at src/input.zig) with its imports and, when `link_sdl`,
/// SDL2 for the shared gamepad source.
fn configureInput(b: *std.Build, mod: *std.Build.Module, deps: InputDeps, link_sdl: bool) void {
    mod.addImport("zglfw", deps.zglfw);
    mod.addImport("build_options", deps.build_options);
    const sdl_gp = deps.sdl_gamepad orelse return;
    mod.addImport("sdl_gamepad", sdl_gp);
    if (!link_sdl) return;
    // Link SDL2 for the source (desktop only). On Windows, honor
    // `LABELLE_SDL2_LIB` (the MinGW toolchain has no default SDL2 search
    // path); a native Windows build without SDL2 fails with one line
    // (`sdl2_link.missing_message`) instead of a linker error.
    const target = mod.resolved_target.?.result;
    mod.link_libc = true;
    if (sdlLibPath(b, target.os.tag, builtin.target.os.tag)) |p| {
        mod.addLibraryPath(b.graph.cwdRelativePath(p));
    }
    sdl2_link.link(b, mod, .{ .honor_env = target.os.tag == .windows });
}

/// Wire `mod` (rooted at src/window.zig) with its imports.
fn configureWindow(mod: *std.Build.Module, zglfw: *std.Build.Module, wgpu: ?*std.Build.Module, input: *std.Build.Module, gfx: *std.Build.Module) void {
    mod.addImport("zglfw", zglfw);
    if (wgpu) |m| mod.addImport("wgpu", m);
    // window.zig hands the created GLFW window to the input module
    // (`input.setWindow`) and pumps `input.newFrame()` per frame.
    mod.addImport("input", input);
    // The render submitter in window.zig drains gfx.zig's shape batch
    // (consumeShapeBatch) and routes drawText into it.
    mod.addImport("gfx", gfx);
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Desktop gamepad source toggle — same option names and defaults as
    // labelle-bgfx, so the assembler forwards them the same way
    // (`b.dependency("labelle_wgpu", .{ .gamepad_enabled = ..., .gamepad_hidapi = ... })`
    // from the manifest `dep_options`). When true (default, `.gamepad = .auto`)
    // the shared windowless-SDL gamepad source is wired into `input` and SDL2
    // is linked on desktop. When false (`.gamepad = .none`) no SDL is resolved
    // or linked and `input.zig` reads gamepads through GLFW.
    const gamepad_enabled = b.option(bool, "gamepad_enabled", "Wire the shared SDL desktop gamepad source + link SDL2 (default true; false = opt out, GLFW fallback)") orelse true;
    const gamepad_hidapi = b.option(bool, "gamepad_hidapi", "Opt the SDL gamepad source into HIDAPI raw-HID decode (Switch/8BitDo); default false — HIDAPI per-connect init stalls the render thread for seconds on some platforms") orelse false;

    // `wgpu_native_zig` is `lazy = true` in build.zig.zon, so it is resolved
    // with `b.dependencyLazy` and the wgpu-dependent imports are only wired
    // when the dependency is materialized.
    const wgpu_dep_opt: ?*std.Build.Dependency = b.dependencyLazy("wgpu_native_zig", .{ .target = target, .optimize = optimize }) catch null;
    const zglfw_dep = b.dependency("zglfw", .{ .target = target, .optimize = optimize });

    const wgpu_mod_opt: ?*std.Build.Module = if (wgpu_dep_opt) |d| d.module("wgpu") else null;
    const zglfw_mod = zglfw_dep.module("root");
    const glfw_artifact = zglfw_dep.artifact("glfw");

    // Shared audio engine (pluggable-backends RFC, Phase 2). `src/audio.zig`
    // now forwards to `labelle_audio.Mixer(NullSink)` — wgpu has no real OS
    // device, so it injects the shared `NullSink` and pumps the i16 mix manually
    // via `mixOutput`. Wired into the `audio` module (and the host audio test
    // module) under the `labelle-audio` import key. The mixer/decoder are pure
    // Zig, so this resolves on every target.
    const labelle_audio_dep = b.dependency("labelle_audio", .{ .target = target, .optimize = optimize });
    const labelle_audio_mod = labelle_audio_dep.module("labelle-audio");

    // ── Gfx backend module ──────────────────────────────────────────
    // `link_libc = true` so the legacy `loadTexture` path-based loader
    // can call libc `fopen` / `fread` / `fclose`. See the rationale
    // block above `loadTexture` in src/gfx.zig.
    const gfx_mod = b.addModule("gfx", .{
        .root_source_file = b.path("src/gfx.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    if (wgpu_mod_opt) |m| gfx_mod.addImport("wgpu", m);

    // ── Input backend module ────────────────────────────────────────
    // `build_options` tells `input.zig` at comptime whether `sdl_gamepad` is
    // wired; when it is not, input.zig never `@import`s it.
    const input_opts = b.addOptions();
    input_opts.addOption(bool, "gamepad_enabled", gamepad_enabled);
    input_opts.addOption(bool, "gamepad_hidapi", gamepad_hidapi);

    // Shared windowless-SDL desktop gamepad source (labelle-sdl-gamepad), the
    // same package labelle-bgfx/raylib/sokol use. Imported under the
    // `sdl_gamepad` key by `input.zig`. It imports labelle-core under the
    // `labelle_core` key through its own pin; in a generated game the
    // assembler's core-diamond walk (rooted at `backend_input`) overrides that
    // import with the app's core, so its `GamepadEvent` types unify.
    // Lazy and gated on `gamepad_enabled` + a desktop target, so an opted-out
    // build never fetches it and never pulls SDL into the graph.
    const sdl_gp_mod: ?*std.Build.Module = if (gamepad_enabled and targetIsDesktop(target.result)) blk: {
        const dep = b.lazyDependency("labelle_sdl_gamepad", .{ .target = target, .optimize = optimize }) orelse break :blk null;
        break :blk dep.module("sdl_gamepad");
    } else null;

    const input_deps: InputDeps = .{
        .zglfw = zglfw_mod,
        .build_options = input_opts.createModule(),
        .sdl_gamepad = sdl_gp_mod,
    };
    const input_mod = b.addModule("input", .{
        .root_source_file = b.path("src/input.zig"),
        .target = target,
        .optimize = optimize,
    });
    configureInput(b, input_mod, input_deps, true);

    // ── Audio backend module ────────────────────────────────────────
    // `link_libc = true` so the path-based `loadSound`/`loadMusic` shim can
    // call libc `fopen` / `fread` / `fclose`. See the rationale block above
    // `readFileBytes` in src/audio.zig.
    const audio_mod = b.addModule("audio", .{
        .root_source_file = b.path("src/audio.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    // Shared WAV decode + PCM mixer (Phase 2). `audio.zig` instantiates
    // `labelle_audio.Mixer(NullSink)` and forwards every public fn to it.
    // wgpu has no native audio device dep — the mix is software-pumped.
    audio_mod.addImport("labelle-audio", labelle_audio_mod);

    // ── Window backend module ───────────────────────────────────────
    const window_mod = b.addModule("window", .{
        .root_source_file = b.path("src/window.zig"),
        .target = target,
        .optimize = optimize,
    });
    configureWindow(window_mod, zglfw_mod, wgpu_mod_opt, input_mod, gfx_mod);

    // ── Re-export native artifacts so consumers can link them ───────
    b.installArtifact(glfw_artifact);

    // ── Audio adapter smoke tests ──────────────────────────────────
    // The WAV decode / mixer / spinlock / UAF behaviour now lives in (and is
    // tested by) `labelle-audio` — the #12 overflow regression lock moved with
    // the parser into `labelle-audio/src/wav.zig`. These thin tests confirm the
    // wgpu adapter wires the shared `Mixer(NullSink)` correctly (the f32
    // `mixOutput` shim). They RUN (NullSink needs no device), so the test
    // module is pinned to `host_target`. The shared mixer is pure Zig, so it
    // resolves for the host without any native audio dep.
    const host_target = b.resolveTargetQuery(.{});
    const audio_test_mod = b.createModule(.{
        .root_source_file = b.path("src/audio.zig"),
        .target = host_target,
        .optimize = optimize,
        .link_libc = true,
    });
    const labelle_audio_host_dep = b.dependency("labelle_audio", .{ .target = host_target, .optimize = optimize });
    audio_test_mod.addImport("labelle-audio", labelle_audio_host_dep.module("labelle-audio"));
    const audio_tests = b.addTest(.{ .root_module = audio_test_mod });

    // ── Unit tests for the CPU image decoders (PNG/BMP/TGA) ─────────
    // gfx.zig only imports `std` (the `wgpu` import is gated behind the
    // native artifact and unused by the decode path), so its decode
    // tests build on any host. `link_libc = true` resolves the libc
    // FILE externs used by the legacy `loadTexture` path-loader.
    const gfx_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/gfx.zig"),
            .target = host_target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });

    // ── ASTC container-parsing tests (#341) ─────────────────────────
    // `gfx/astc.zig` is pure byte parsing with no wgpu dependency, so it
    // EXECUTES on the host (magic detection, block/image dims, ceil-to-block
    // payload sizing, truncation) — a verbatim port of the bgfx backend's
    // astc_run target. The wgpu-side seam tests (isCompressed /
    // uploadCompressed / getCompressedTexture) ride in `gfx_tests` above,
    // since they live in `gfx/texture.zig`.
    const astc_run = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/gfx/astc.zig"),
            .target = host_target,
            .optimize = optimize,
        }),
    });

    const test_step = b.step("test", "Run wgpu backend unit tests");
    test_step.dependOn(&b.addRunArtifact(audio_tests).step);
    test_step.dependOn(&b.addRunArtifact(gfx_tests).step);
    test_step.dependOn(&b.addRunArtifact(astc_run).step);

    // SDL2 resolution + the one-line missing-SDL2 message (cli#471 S2);
    // `zig build sdl2-link-check` drives the real wiring.
    const sdl2_link_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("sdl2_link.zig"),
        .target = host_target,
        .optimize = optimize,
    }) });
    test_step.dependOn(&b.addRunArtifact(sdl2_link_tests).step);
    sdl2_link.addCheckStep(b, target, sdl_gp_mod != null, .{ .honor_env = target.result.os.tag == .windows });

    const native_target = target.result.os.tag == host_target.result.os.tag and
        target.result.cpu.arch == host_target.result.cpu.arch and
        target.result.abi == host_target.result.abi;
    // A cross-compiled test that links `input` would need the TARGET's SDL2:
    // the module asks for `-lSDL2` and the compile resolves it even for an
    // object. So when the SDL source is wired and the target is foreign, the
    // compile proofs below use test-only copies of `input`/`window` that
    // import `sdl_gamepad` without linking SDL2, and stop at an object file
    // (SDL symbols stay undefined): every test is still analyzed and
    // code-generated, only the final link is skipped.
    const cross_sdl = sdl_gp_mod != null and !native_target;
    const input_test_mod = if (cross_sdl) blk: {
        const m = b.createModule(.{
            .root_source_file = b.path("src/input.zig"),
            .target = target,
            .optimize = optimize,
        });
        configureInput(b, m, input_deps, false);
        break :blk m;
    } else input_mod;
    const window_test_mod = if (cross_sdl) blk: {
        const m = b.createModule(.{
            .root_source_file = b.path("src/window.zig"),
            .target = target,
            .optimize = optimize,
        });
        configureWindow(m, zglfw_mod, wgpu_mod_opt, input_test_mod, gfx_mod);
        break :blk m;
    } else window_mod;

    // ── Input tests (gamepad mapping + edge detection) ──────────────
    // The tests build GLFW state structs by hand and never call into GLFW, but
    // the module imports zglfw, so link its artifact. Run them for the native
    // target; keep the compile proof when cross-compiling.
    const input_tests = b.addTest(.{ .root_module = input_test_mod, .emit_object = cross_sdl });
    // An object file links nothing (COFF also rejects folding a static lib
    // into a test object), so the GLFW link is for linked tests only.
    if (!cross_sdl) input_tests.root_module.linkLibrary(glfw_artifact);
    if (native_target) {
        test_step.dependOn(&b.addRunArtifact(input_tests).step);
    } else {
        test_step.dependOn(&input_tests.step);
    }

    // ── Compile-check window.zig ────────────────────────────────────
    // window.zig owns the GLFW window lifecycle + the fullscreen toggle
    // (GLFW setMonitor → wgpu surface reconfigure). It references
    // `wgpu.SurfaceConfiguration`, so it only compiles when the native
    // wgpu dep is materialized. Gate the compile-check on the lazy dep so
    // hosts without the wgpu artifact still build the rest of the test
    // step; depend on the compile step (not a run step) so it works under
    // cross-compilation where the produced binary can't be executed.
    if (wgpu_mod_opt != null) {
        const window_tests = b.addTest(.{ .root_module = window_test_mod, .emit_object = cross_sdl });
        test_step.dependOn(&window_tests.step);

        // ── labelle-core contract conformance self-check (#502) ─────────
        // Test-only module that imports labelle-core and compile-proves this
        // backend satisfies assertWindow/assertInput/assertBackend — the same
        // gates the assembler emits into every generated main.zig. The shipped
        // src/window.zig deliberately does NOT import labelle-core, so the module
        // graph consumed by generated games stays untouched. The behavioral
        // suite queries cached dimensions and no-op-safe controls; it does not
        // initialize a window or GPU. Run it for native targets, as CI does,
        // and retain the compile proof when the requested target is foreign.
        //
        // labelle-core is resolved LAZILY here (and gated on the lazy wgpu dep,
        // since window.zig imports wgpu) so a normal `zig build` never fetches it.
        // Link the GLFW artifact explicitly for the contract suite's calls.
        if (b.dependencyLazy("labelle_core", .{ .target = target, .optimize = optimize })) |core_dep| {
            const core_mod = core_dep.module("labelle-core");
            const contract_check_mod = b.createModule(.{
                .root_source_file = b.path("src/contract_check.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "labelle_core", .module = core_mod },
                    .{ .name = "window", .module = window_test_mod },
                    .{ .name = "input", .module = input_test_mod },
                    .{ .name = "gfx", .module = gfx_mod },
                },
            });
            const contract_check = b.addTest(.{ .root_module = contract_check_mod, .emit_object = cross_sdl });
            if (!cross_sdl) contract_check.root_module.linkLibrary(glfw_artifact);
            if (native_target) {
                test_step.dependOn(&b.addRunArtifact(contract_check).step);
            } else {
                test_step.dependOn(&contract_check.step);
            }
        } else |_| {}
    }
}
