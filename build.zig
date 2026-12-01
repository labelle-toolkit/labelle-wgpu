const std = @import("std");
const builtin = @import("builtin");
// SDL2 link + the one-line "SDL2 not found" failure (labelle-cli#471 S2).
// Same file as labelle-bgfx / labelle-raylib.
const sdl2_link = @import("sdl2_link.zig");
// Which emsdk the wasm C compiles take their sysroot from (see `emscriptenSysroot`).
const emsdk_source = @import("emsdk_source.zig");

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

/// The manifest-v2 build hook (the emcc link of a wasm game). Re-exported so
/// `example/build.zig` links the web demo through the same code a generated
/// game runs.
pub const hook = @import("backend.hook.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Browser WebGPU (wasm32-emscripten): a separate module graph, see
    // `buildWeb`. Desktop below is unchanged.
    if (target.result.os.tag == .emscripten) return buildWeb(b, target, optimize);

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
    // forwards to `labelle_audio.Mixer(audio_device)` (miniaudio sink) and to
    // the OGG/MP3/WAV decoders + resampler in `labelle-audio-decode`. Both
    // modules come from the SAME dependency instance: the decode module imports
    // the base one by name, so one instance keeps each file in one module.
    const labelle_audio_dep = b.dependency("labelle_audio", .{ .target = target, .optimize = optimize });
    const labelle_audio_mod = labelle_audio_dep.module("labelle-audio");
    const labelle_audio_decode_mod = labelle_audio_dep.module("labelle-audio-decode");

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
    addStbTruetype(b, gfx_mod);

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
    // `link_libc = true` for the path-based `loadSound`/`loadMusic` libc
    // file-read shim (see `readFileBytes` in src/audio.zig) and for miniaudio.
    // `wireAudio` adds the shared mixer + decoders and the miniaudio playback
    // device (C TU + per-OS system libs, which propagate to whatever exe
    // imports this module — the generated app needs no extra link lines).
    const audio_mod = b.addModule("audio", .{
        .root_source_file = b.path("src/audio.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    wireAudio(b, audio_mod, target, labelle_audio_mod, labelle_audio_decode_mod);

    // ── Window backend module ───────────────────────────────────────
    // `link_libc = true` for libc `getenv`, which reads the `labelle run`
    // knobs (LABELLE_HEADLESS*, see `isHeadless` in src/window.zig).
    const window_mod = b.addModule("window", .{
        .root_source_file = b.path("src/window.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    configureWindow(window_mod, zglfw_mod, wgpu_mod_opt, input_mod, gfx_mod);

    // ── Re-export native artifacts so consumers can link them ───────
    b.installArtifact(glfw_artifact);

    // ── Audio adapter tests ────────────────────────────────────────
    // The mixer / WAV-decode behaviour is tested by `labelle-audio`; these
    // tests cover the wgpu adapter (loader seam: OGG/MP3 decode + resample,
    // uploadSound, stale-handle unload, f32 `mixOutput`). Under `zig test` the
    // adapter uses the headless `NullSink`, so they RUN on the host without
    // opening a device; the test module is pinned to `host_target`.
    const host_target = b.resolveTargetQuery(.{});
    const audio_test_mod = b.createModule(.{
        .root_source_file = b.path("src/audio.zig"),
        .target = host_target,
        .optimize = optimize,
        .link_libc = true,
    });
    const labelle_audio_host_dep = b.dependency("labelle_audio", .{ .target = host_target, .optimize = optimize });
    wireAudio(
        b,
        audio_test_mod,
        host_target,
        labelle_audio_host_dep.module("labelle-audio"),
        labelle_audio_host_dep.module("labelle-audio-decode"),
    );
    const audio_tests = b.addTest(.{ .root_module = audio_test_mod });

    // ── Audio device probe (`zig build audio-probe`) ────────────────
    // Plays the OGG fixture through the REAL miniaudio device for ~1 s and
    // reports the frames the device pulled (exit 2 when none, e.g. no audio
    // hardware). Not part of `test` (CI runners have no sound card), but the
    // test step compiles it for the requested target, which compile-proves the
    // shipped (non-test) audio module + device code, cross targets included.
    const audio_probe = b.addExecutable(.{
        .name = "audio-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/audio_probe.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "audio", .module = audio_mod }},
        }),
    });
    const probe_step = b.step("audio-probe", "Play a sound on the real output device and report frames consumed");
    probe_step.dependOn(&b.addRunArtifact(audio_probe).step);

    // ── Unit tests for the CPU image decoders (PNG/BMP/TGA) ─────────
    // gfx.zig only imports `std` (the `wgpu` import is gated behind the
    // native artifact and unused by the decode path), so its decode
    // tests build on any host. `link_libc = true` resolves the libc
    // FILE externs used by the legacy `loadTexture` path-loader.
    const gfx_test_mod = b.createModule(.{
        .root_source_file = b.path("src/gfx.zig"),
        .target = host_target,
        .optimize = optimize,
        .link_libc = true,
    });
    addStbTruetype(b, gfx_test_mod);
    // Real-TTF fixture for the `decodeFont` tests, embedded via
    // `@embedFile("roboto_ttf")`. Test-only and outside `src/`, so it never
    // ships in the package tarball (`build.zig.zon` `.paths`).
    gfx_test_mod.addAnonymousImport("roboto_ttf", .{ .root_source_file = b.path("tests/fixtures/Roboto-Medium.ttf") });
    const gfx_tests = b.addTest(.{ .root_module = gfx_test_mod });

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

    // ── Screenshot encoder tests ────────────────────────────────────
    // `src/screenshot.zig` (PNG/TGA/BMP from padded BGRA readback rows) is
    // pure std, so it runs on the host like the ASTC parser.
    const screenshot_run = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/screenshot.zig"),
            .target = host_target,
            .optimize = optimize,
        }),
    });

    const test_step = b.step("test", "Run wgpu backend unit tests");
    test_step.dependOn(&b.addRunArtifact(audio_tests).step);
    test_step.dependOn(&b.addRunArtifact(gfx_tests).step);
    test_step.dependOn(&b.addRunArtifact(astc_run).step);
    test_step.dependOn(&b.addRunArtifact(screenshot_run).step);
    test_step.dependOn(&audio_probe.step);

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
    // COFF can't fold several objects into one test object ("coff does not
    // support linking multiple objects into one"), and the window and
    // contract proofs carry C objects (stb_truetype in gfx; miniaudio,
    // stb_vorbis and dr_mp3 in audio). On a foreign Windows target those two
    // proofs therefore compile as static libraries: an archive keeps the
    // objects apart, and the analysis is the same (the contract checks are
    // `comptime` blocks; the contract suite's two runtime tests only run
    // natively anyway). `input` carries no C and stays a test object.
    const coff_proof = cross_sdl and target.result.ofmt == .coff;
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
    addHostWebTests(b, test_step, optimize);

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
        if (coff_proof) {
            test_step.dependOn(&b.addLibrary(.{ .name = "window_proof", .linkage = .static, .root_module = window_test_mod }).step);
        } else {
            const window_tests = b.addTest(.{ .root_module = window_test_mod, .emit_object = cross_sdl });
            test_step.dependOn(&window_tests.step);
        }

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
                    .{ .name = "audio", .module = audio_mod },
                },
            });
            if (coff_proof) {
                test_step.dependOn(&b.addLibrary(.{ .name = "contract_proof", .linkage = .static, .root_module = contract_check_mod }).step);
                return;
            }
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

/// The audio module's imports and native side: the shared mixer + decoders
/// (`labelle-audio`, `labelle-audio-decode`, from one dependency instance) and
/// the miniaudio playback device — `src/audio_device.c` compiles the vendored
/// `libs/miniaudio/miniaudio.h` (v0.11.25, the header labelle-bgfx vendors)
/// plus a small C ABI that `src/audio_device.zig` declares as externs, so no
/// translate-c step is needed. The system libraries mirror labelle-bgfx's
/// `wireMiniaudio`.
fn wireAudio(
    b: *std.Build,
    mod: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    labelle_audio_mod: *std.Build.Module,
    labelle_audio_decode_mod: *std.Build.Module,
) void {
    mod.addImport("labelle-audio", labelle_audio_mod);
    mod.addImport("labelle-audio-decode", labelle_audio_decode_mod);
    mod.addIncludePath(b.path("libs/miniaudio"));
    mod.addCSourceFile(.{ .file = b.path("src/audio_device.c"), .flags = &.{"-std=c99"} });
    switch (target.result.os.tag) {
        .macos => {
            mod.linkFramework("CoreAudio", .{});
            mod.linkFramework("AudioToolbox", .{});
            mod.linkFramework("CoreFoundation", .{});
        },
        .linux => {
            // miniaudio dlopen()s ALSA / PulseAudio / JACK at runtime, so no
            // audio dev packages are needed to build — only libdl/pthread/m.
            mod.linkSystemLibrary("dl", .{});
            mod.linkSystemLibrary("pthread", .{});
            mod.linkSystemLibrary("m", .{});
        },
        .windows => {
            // WASAPI / DirectSound through COM; the rest is loaded at runtime.
            mod.linkSystemLibrary("ole32", .{});
            mod.linkSystemLibrary("user32", .{});
        },
        else => {},
    }
}

/// stb_truetype (vendored at `src/c/`) — the TTF/OTF baker behind the
/// `.fonts` capability (`src/gfx/font_ttf.zig`'s `decodeFont`). One C TU;
/// the Zig side declares the `stbtt_*` symbols it calls as `extern fn`, so no
/// translate-c step is needed. stb_truetype pulls `malloc`/`free` and libm
/// (`sqrt`, `floor`, …) from libc, which every gfx module already links.
fn addStbTruetype(b: *std.Build, mod: *std.Build.Module) void {
    mod.addIncludePath(b.path("src/c"));
    mod.addCSourceFile(.{ .file = b.path("src/c/stb_truetype_impl.c"), .flags = &.{} });
}

/// Host-run tests for the web pieces that are pure logic: the build hook's
/// emcc/emsdk decisions and the browser input key/wheel mapping. Shared by
/// the desktop and the web graph's `test` step.
fn addHostWebTests(b: *std.Build, test_step: *std.Build.Step, optimize: std.builtin.OptimizeMode) void {
    for ([_][]const u8{ "backend.hook.zig", "emsdk_source.zig", "src/web/input.zig" }) |root| {
        const t = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(root),
            .target = b.graph.host,
            .optimize = optimize,
        }) });
        test_step.dependOn(&b.addRunArtifact(t).step);
    }
}

/// Browser WebGPU build (wasm32-emscripten).
///
/// The browser provides WebGPU; Emscripten's `emdawnwebgpu` port implements
/// webgpu.h on top of it. `wgpu_native_zig` (prebuilt wgpu-native, v25 header
/// revision) has no wasm library and its enums/structs do not match the
/// header emdawnwebgpu ships, so on the web the `wgpu` import is
/// `src/web/wgpu.zig`, a binding with the same Zig API laid out against
/// emdawnwebgpu's header. Neither `wgpu_native_zig`, `zglfw` nor
/// `labelle_sdl_gamepad` is resolved. The `input` module is rooted at
/// `src/web/input.zig` (HTML5 callbacks, no gamepads).
///
/// The C sources (stb_truetype for `.fonts`, miniaudio's Web Audio backend
/// for the audio device, and labelle-audio-decode's stb_vorbis/dr_mp3) need
/// emscripten's libc headers, which Zig does not ship for this target: they
/// come from the emsdk sysroot (`emscriptenSysroot`, same rule as labelle-bgfx
/// and labelle-audio). The final `emcc` link is done by the consumer through
/// `hook.emLinkStep` (a generated game's `post_wire`, or `example/`), which
/// adds `--use-port=emdawnwebgpu`.
fn buildWeb(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) void {
    const sysroot = emscriptenSysroot(b);

    const wgpu_web_mod = b.createModule(.{
        .root_source_file = b.path("src/web/wgpu.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    // labelle-audio resolves the same sysroot for its decoder C itself.
    const labelle_audio_dep = b.dependency("labelle_audio", .{ .target = target, .optimize = optimize });
    const labelle_audio_decode_mod = labelle_audio_dep.module("labelle-audio-decode");
    // Zig compiles C with full UBSan in Debug, which calls `__ubsan_handle_*`
    // from a runtime emcc's link does not have (bundling Zig's then needs
    // `__extendxftf2`, which emscripten's compiler-rt lacks). Trap instead,
    // as ReleaseSafe does: the decoder's stb_vorbis / dr_mp3 here, and our
    // own C below. Set on this graph's instance of the module, which is the
    // one the `audio` module (and so a generated game) imports.
    labelle_audio_decode_mod.sanitize_c = .trap;

    // Same CPU-side gfx as desktop (link_libc for the libc file loader), with
    // stb_truetype compiled against the emscripten sysroot.
    const gfx_mod = b.addModule("gfx", .{
        .root_source_file = b.path("src/gfx.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    gfx_mod.sanitize_c = .trap;
    if (sysroot) |p| gfx_mod.addSystemIncludePath(p);
    addStbTruetype(b, gfx_mod);

    const input_mod = b.addModule("input", .{
        .root_source_file = b.path("src/web/input.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    // Same adapter as desktop: the shared mixer + decoders, and the miniaudio
    // device in `src/audio_device.c`, which on emscripten selects only the
    // Web Audio backend (ScriptProcessorNode; no AudioWorklet, threads or
    // COOP/COEP). gnu99 because that backend uses EM_ASM, which emscripten
    // refuses under strict -std=c*.
    const audio_mod = b.addModule("audio", .{
        .root_source_file = b.path("src/audio.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    audio_mod.addImport("labelle-audio", labelle_audio_dep.module("labelle-audio"));
    audio_mod.addImport("labelle-audio-decode", labelle_audio_decode_mod);
    audio_mod.sanitize_c = .trap;
    if (sysroot) |p| audio_mod.addSystemIncludePath(p);
    audio_mod.addIncludePath(b.path("libs/miniaudio"));
    audio_mod.addCSourceFile(.{ .file = b.path("src/audio_device.c"), .flags = &.{"-std=gnu99"} });

    const window_mod = b.addModule("window", .{
        .root_source_file = b.path("src/window.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    window_mod.addImport("wgpu", wgpu_web_mod);
    window_mod.addImport("input", input_mod);
    window_mod.addImport("gfx", gfx_mod);

    addWebAbiCheck(b, target, optimize, wgpu_web_mod);

    // `zig build test -Dtarget=wasm32-emscripten` runs the host-side tests;
    // the wasm modules themselves are compile-proven by linking the example
    // (`example/`, `zig build -Dtarget=wasm32-emscripten`).
    const test_step = b.step("test", "Run the host tests (the wasm modules are proven by the example build)");
    addHostWebTests(b, test_step, optimize);
}

/// Emscripten's libc include dir for the wasm C compiles. From a valid
/// `EMSDK` (`upstream/emscripten/emcc` + `.emscripten`, what labelle-web's
/// provider exports), filling a cold sysroot with `embuilder build sysroot`
/// at configure time; otherwise from the lazy `emsdk` package, which must
/// have been installed and activated (`emsdk install/activate`) first. The
/// rule is `emsdk_source.zig`, an identical copy of labelle-bgfx's and
/// labelle-audio's; the emcc link in `backend.hook.zig` picks the same emsdk.
fn emscriptenSysroot(b: *std.Build) ?std.Build.LazyPath {
    const BuildFs = struct {
        b: *std.Build,
        pub fn exists(self: @This(), path: []const u8) bool {
            self.b.graph.poisonCache();
            std.Io.Dir.cwd().access(self.b.graph.io, path, .{}) catch |err| switch (err) {
                error.FileNotFound => return false,
                // Anything else (permissions, I/O) is not "missing": report it
                // rather than silently falling back to the package.
                else => std.debug.panic("emsdk: cannot check EMSDK path '{s}': {s}", .{ path, @errorName(err) }),
            };
            return true;
        }
    };
    b.graph.poisonCache();
    const source = emsdk_source.resolve(b.allocator, b.graph.environ_map.get("EMSDK"), .{
        .emcc_name = emsdk_source.emccName(builtin.target.os.tag),
        .em_cache = b.graph.environ_map.get("EM_CACHE"),
    }, BuildFs{ .b = b });
    switch (source) {
        .external => |ext| {
            emsdk_source.ensureSysroot(b, ext);
            return b.graph.cwdRelativePath(ext.sysroot);
        },
        .package => {
            const emsdk = b.lazyDependency("emsdk", .{}) orelse return null;
            return emsdk.path("upstream/emscripten/cache/sysroot/include");
        },
    }
}

/// `zig build web-abi-check -Dtarget=wasm32-emscripten`: compile-time check of
/// `src/web/wgpu.zig` against the webgpu.h of the emdawnwebgpu port in
/// `$EMSDK`'s emscripten cache (struct layouts and the enum/flag values the
/// backend uses; see src/web/abi_check.zig). Opt-in: it needs an activated
/// EMSDK that has fetched the port (any emcc link of the example does).
fn addWebAbiCheck(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, wgpu_web_mod: *std.Build.Module) void {
    const step = b.step("web-abi-check", "Check src/web/wgpu.zig against emdawnwebgpu's webgpu.h (needs EMSDK with the port fetched)");
    // Reads the environment at configure time.
    b.graph.poisonCache();
    const emsdk = b.graph.environ_map.get("EMSDK") orelse "";
    if (emsdk.len == 0) {
        step.dependOn(&b.addFail("web-abi-check: set EMSDK to an activated emsdk").step);
        return;
    }
    const cache = b.pathJoin(&.{ emsdk, "upstream", "emscripten", "cache" });
    const translate = b.addTranslateC(.{
        .root_source_file = b.graph.cwdRelativePath(b.pathJoin(&.{ cache, "ports", "emdawnwebgpu", "emdawnwebgpu_pkg", "webgpu", "include", "webgpu", "webgpu.h" })),
        .target = target,
        .optimize = optimize,
    });
    translate.addSystemIncludePath(b.graph.cwdRelativePath(b.pathJoin(&.{ cache, "sysroot", "include" })));
    const check = b.addLibrary(.{
        .name = "web_abi_check",
        .linkage = .static,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/web/abi_check.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "c", .module = translate.createModule() },
                .{ .name = "wgpu", .module = wgpu_web_mod },
            },
        }),
    });
    step.dependOn(&check.step);
}
