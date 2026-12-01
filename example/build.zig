const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // ── Fetch the WebGPU backend package (parent directory) ───────────
    const wgpu_backend = b.dependency("labelle_wgpu", .{
        .target = target,
        .optimize = optimize,
    });

    // ── Build the example executable ─────────────────────────────────
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("main.zig"),
        .target = target,
        .optimize = optimize,
    });

    exe_mod.addImport("gfx", wgpu_backend.module("gfx"));
    exe_mod.addImport("input", wgpu_backend.module("input"));
    exe_mod.addImport("audio", wgpu_backend.module("audio"));
    exe_mod.addImport("window", wgpu_backend.module("window"));
    // TrueType demo font: the backend's Roboto test fixture, embedded via
    // `@embedFile("demo_font")`. Read through the path dependency, so the
    // example ships no font of its own.
    exe_mod.addAnonymousImport("demo_font", .{ .root_source_file = wgpu_backend.path("tests/fixtures/Roboto-Medium.ttf") });

    if (target.result.os.tag == .emscripten) return buildWeb(b, exe_mod, optimize);

    const exe = b.addExecutable(.{
        .name = "wgpu-demo",
        .root_module = exe_mod,
    });

    // Link native artifacts.
    // Zig 0.16 moved `linkLibrary` / `linkSystemLibrary` / `addLibraryPath`
    // (and friends like `addCSourceFile`, `addIncludePath`) from
    // `*Build.Step.Compile` onto the executable's `root_module`.
    //
    // The actual WebGPU runtime is the wgpu-native static library
    // (`libwgpu_native.a`), which `wgpu_native_zig` already embeds into its
    // `wgpu` module via `addObjectFile`. That module is imported by the
    // backend's `gfx`/`window` modules, so the native symbols travel into
    // this exe transitively — no explicit wgpu library link is needed here.
    // We only need the GLFW windowing artifact plus, on Apple platforms, the
    // system frameworks wgpu-native depends on (Metal/QuartzCore/Foundation),
    // which upstream links at the Compile step rather than on the module.
    exe.root_module.linkLibrary(wgpu_backend.artifact("glfw"));

    const target_result = target.result;
    if (target_result.os.tag == .macos or target_result.os.tag == .ios) {
        exe.root_module.linkFramework("Foundation", .{});
        exe.root_module.linkFramework("QuartzCore", .{});
        exe.root_module.linkFramework("Metal", .{});
    }

    b.installArtifact(exe);

    // ── Run step ─────────────────────────────────────────────────────
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const run_step = b.step("run", "Run the WebGPU backend demo");
    run_step.dependOn(&run_cmd.step);
}

/// Browser build: `zig build -Dtarget=wasm32-emscripten` →
/// `zig-out/web/wgpu-demo.{html,js,wasm}`. The demo compiles to a static lib
/// and is linked by the backend hook's `emLinkStep` — the same emcc link a
/// generated game gets from `post_wire`. emcc comes from a valid `EMSDK`
/// (upstream/emscripten/emcc + .emscripten), else from the lazy `emsdk`
/// package, which must be installed first (`emsdk install latest`, as the
/// generated build.zig asks).
fn buildWeb(b: *std.Build, exe_mod: *std.Build.Module, optimize: std.builtin.OptimizeMode) void {
    const hook = @import("labelle_wgpu").hook;
    exe_mod.link_libc = true;
    const lib = b.addLibrary(.{
        .name = "wgpu-demo",
        .linkage = .static,
        .root_module = exe_mod,
    });
    const link_opt = hook.resolveWasmLinkOpt(b);
    const emsdk: ?*std.Build.Dependency = if (hook.externalEmsdkValid(b)) null else b.lazyDependency("emsdk", .{}) orelse return;
    const install = hook.emLinkStep(b, .{
        .optimize = optimize,
        .lib_main = lib,
        .emsdk = emsdk,
        .link_opt = link_opt,
    });
    b.getInstallStep().dependOn(&install.step);
}
