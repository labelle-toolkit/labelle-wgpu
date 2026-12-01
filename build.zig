const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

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
    const input_mod = b.addModule("input", .{
        .root_source_file = b.path("src/input.zig"),
        .target = target,
        .optimize = optimize,
    });
    input_mod.addImport("zglfw", zglfw_mod);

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
    window_mod.addImport("zglfw", zglfw_mod);
    if (wgpu_mod_opt) |m| window_mod.addImport("wgpu", m);
    // window.zig hands the created GLFW window to the input module
    // (`input.setWindow`) and pumps `input.newFrame()` per frame.
    window_mod.addImport("input", input_mod);
    // The render submitter in window.zig drains gfx.zig's shape batch
    // (consumeShapeBatch) and routes drawText into it.
    window_mod.addImport("gfx", gfx_mod);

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

    // ── Input tests (gamepad mapping + edge detection) ──────────────
    // The tests build GLFW state structs by hand and never call into GLFW, but
    // the module imports zglfw, so link its artifact. Run them for the native
    // target; keep the compile proof when cross-compiling.
    const input_tests = b.addTest(.{ .root_module = input_mod });
    input_tests.root_module.linkLibrary(glfw_artifact);
    const native_input = target.result.os.tag == host_target.result.os.tag and
        target.result.cpu.arch == host_target.result.cpu.arch and
        target.result.abi == host_target.result.abi;
    if (native_input) {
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
        const window_tests = b.addTest(.{ .root_module = window_mod });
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
                    .{ .name = "window", .module = window_mod },
                    .{ .name = "input", .module = input_mod },
                    .{ .name = "gfx", .module = gfx_mod },
                    .{ .name = "audio", .module = audio_mod },
                },
            });
            const contract_check = b.addTest(.{ .root_module = contract_check_mod });
            contract_check.root_module.linkLibrary(glfw_artifact);
            const native_contract = target.result.os.tag == host_target.result.os.tag and
                target.result.cpu.arch == host_target.result.cpu.arch and
                target.result.abi == host_target.result.abi;
            if (native_contract) {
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
