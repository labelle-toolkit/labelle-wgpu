const std = @import("std");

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
    const input_mod = b.addModule("input", .{
        .root_source_file = b.path("src/input.zig"),
        .target = target,
        .optimize = optimize,
    });
    input_mod.addImport("zglfw", zglfw_mod);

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
    addHostWebTests(b, test_step, optimize);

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

/// Host-run tests for the web pieces that are pure logic: the build hook's
/// emcc/emsdk decisions and the browser input key/wheel mapping. Shared by
/// the desktop and the web graph's `test` step.
fn addHostWebTests(b: *std.Build, test_step: *std.Build.Step, optimize: std.builtin.OptimizeMode) void {
    for ([_][]const u8{ "backend.hook.zig", "src/web/input.zig" }) |root| {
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
/// emdawnwebgpu's header. Neither `wgpu_native_zig` nor `zglfw` is resolved.
/// The `input` module is rooted at `src/web/input.zig` (HTML5 callbacks).
///
/// Everything here is Zig, so no emscripten sysroot is needed to compile:
/// the only emsdk use is the final `emcc` link, done by the consumer through
/// `hook.emLinkStep` (a generated game's `post_wire`, or `example/`), which
/// adds `--use-port=emdawnwebgpu`.
fn buildWeb(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) void {
    const wgpu_web_mod = b.createModule(.{
        .root_source_file = b.path("src/web/wgpu.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    const labelle_audio_dep = b.dependency("labelle_audio", .{ .target = target, .optimize = optimize });

    // Same CPU-side gfx as desktop (link_libc for the libc file loader).
    const gfx_mod = b.addModule("gfx", .{
        .root_source_file = b.path("src/gfx.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    const input_mod = b.addModule("input", .{
        .root_source_file = b.path("src/web/input.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    // The audio adapter is the same software mixer (NullSink): it builds and
    // its API works, but nothing reaches the speakers on the web yet.
    const audio_mod = b.addModule("audio", .{
        .root_source_file = b.path("src/audio.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    audio_mod.addImport("labelle-audio", labelle_audio_dep.module("labelle-audio"));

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
