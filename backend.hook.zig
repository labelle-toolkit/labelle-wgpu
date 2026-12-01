//! wgpu backend build hook (manifest v2) — the file `backend.manifest.v2.zon`
//! points at via `.build_hook`. Like labelle-bgfx's, it is imported into the
//! GENERATED root package (as `backend_build_hook.zig`), so it may only
//! `@import("std")`/`@import("builtin")` and takes everything else from the
//! hook context. The labelle-wgpu `build.zig` re-exports it (`hook`) so the
//! in-repo example links through this exact code.
//!
//! ## Scope — wgpu is DESKTOP + WASM; only WASM has a residual
//!
//! DESKTOP is fully declarative (the `glfw` artifact and the Apple frameworks
//! come from the manifest; `.target = .native`), so `post_wire` does nothing
//! there and there is no `resolve_target` platform.
//!
//! WASM (browser WebGPU). The target is the static triple `wasm32-emscripten`.
//! `post_wire`'s wasm arm adds the `emcc` link of the game's static lib into
//! `web/<name>.{html,js,wasm}`, mirroring labelle-bgfx's wasm arm (same emsdk
//! contract, same EM_CONFIG pin, same link-opt / editor-preview / pthread
//! knobs) with the WebGPU flag set instead of bgfx's WebGL2 one:
//!   * `--use-port=emdawnwebgpu` — Dawn's webgpu.h implementation for
//!     Emscripten, which the backend's `src/web/wgpu.zig` binds to. Emscripten
//!     fetches the pinned port on first use (network on the first link, then
//!     it is cached in the emscripten cache). The binding is laid out against
//!     the port emcc 4.0.23 pins (the port itself needs emcc >= 4.0.10); with
//!     another emcc, check it with `zig build web-abi-check`.
//!   * `-sDEFAULT_TO_CXX=1` — the port is C++ and refuses a C link.
//!   * memory growth + a 512 KB stack (the bgfx values).
//! No WebGL flags, no GLFW emulation and no ASYNCIFY: adapter/device creation
//! is callback-driven and the frame comes from `emscripten_set_main_loop`.
//! There is no backend archive to link: wgpu's web code is all Zig and lives
//! in the game's static lib.
//!
//! emsdk contract (same as labelle-bgfx#159/#161/#163): a valid, activated
//! `EMSDK` wins and the emsdk dependency is never fetched; otherwise the
//! root's lazy `emsdk` dependency (manifest `.root_build_deps`) is used and,
//! if installed but not activated, activated before emcc runs. emcc always
//! runs with `EM_CONFIG` pinned to the chosen emsdk's `.emscripten`.

const std = @import("std");
const builtin = @import("builtin");

/// Asserted `== HOOK_ABI_VERSION` by the assembler; matches
/// `manifest_v2.HOOK_ABI_VERSION`.
pub const HOOK_ABI_VERSION: u8 = 2;

/// Mirrors `config.Platform` structurally (no assembler import). wgpu declares
/// desktop + wasm platform entries; ios/android exist for shape compatibility.
pub const Platform = enum { desktop, ios, android, wasm };

pub const ResolvedTargetInfo = struct {
    target: std.Build.ResolvedTarget,
    ios_sdk_path: ?[]const u8 = null,
};

pub const ResolveContext = struct {
    platform: Platform,
};

/// wgpu has no `.resolved` target: desktop is `.native` and wasm a static
/// triple, both resolved by the generated build.zig without the hook.
pub fn resolve_target(b: *std.Build, ctx: ResolveContext) ResolvedTargetInfo {
    _ = b;
    std.debug.panic("resolve_target: the wgpu backend has no resolved target for {s}", .{@tagName(ctx.platform)});
}

/// `post_wire` context, kept structurally in sync with
/// `manifest_v2.HookContext` (identical to labelle-bgfx's).
pub const HookContext = struct {
    manifest_version: u8,
    backend_dep: *std.Build.Dependency,
    root_module: *std.Build.Module,
    root_artifact: *std.Build.Step.Compile,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    platform: Platform,
    ios_sdk_path: ?[]const u8,
    android_target_sdk: ?u32,
    /// Editor-preview build (wasm only): keep the `editor_*` exports.
    editor_preview: bool = false,
    /// Threaded web build (wasm only): link Emscripten pthreads.
    wasm_threads: bool = false,
};

// ── Configure-time environment / filesystem (poison the configure cache) ──

fn configureEnv(b: *std.Build, key: []const u8) ?[]const u8 {
    b.graph.poisonCache();
    return b.graph.environ_map.get(key);
}

fn configurePathExists(b: *std.Build, path: []const u8) bool {
    b.graph.poisonCache();
    return if (std.Io.Dir.cwd().access(b.graph.io, path, .{})) |_| true else |_| false;
}

/// Absolute path of `sub_path` inside the fetched package `dep`, for a value
/// that cannot be a `LazyPath` (the EM_CONFIG environment variable).
fn depPathString(b: *std.Build, dep: *std.Build.Dependency, sub_path: []const u8) []const u8 {
    const arena = b.graph.arena;
    const joined = dep.builder.root.join(arena, sub_path) catch @panic("OOM");
    const rel = joined.toString(arena) catch @panic("OOM");
    if (std.fs.path.isAbsolute(rel)) return rel;
    const cwd = std.process.currentPathAlloc(b.graph.io, arena) catch |err|
        std.debug.panic("cannot resolve the working directory for '{s}': {t}", .{ rel, err });
    return b.pathResolve(&.{ cwd, rel });
}

// ── wasm emcc link ──────────────────────────────────────────────────────

/// Emscripten defaults to a 64 KB C stack, which the engine's scene load
/// overflows. Same value as labelle-bgfx/raylib.
pub const wasm_stack_size_arg = "-sSTACK_SIZE=524288";
/// Let the wasm heap grow at runtime.
pub const wasm_allow_memory_growth_arg = "-sALLOW_MEMORY_GROWTH=1";
/// Dawn's webgpu.h for Emscripten (browser WebGPU). `src/web/wgpu.zig` is
/// laid out against the header of the port version this emcc pins.
pub const wasm_webgpu_port_arg = "--use-port=emdawnwebgpu";
/// emdawnwebgpu is C++ and errors out on a C link ("Link using em++ (or emcc
/// -sDEFAULT_TO_CXX)"); the game lib itself is Zig, so emcc links as C++.
pub const wasm_link_as_cxx_arg = "-sDEFAULT_TO_CXX=1";

/// Editor-preview exports — identical list and rules to labelle-bgfx (`_main`
/// first; only added on an editor-preview generation, since emcc hard-errors
/// on exported symbols that don't exist).
pub const wasm_editor_exported_functions_arg =
    "-sEXPORTED_FUNCTIONS=_main,_editor_alloc,_editor_free,_editor_pause,_editor_step," ++
    "_editor_set_scene,_editor_load_scene,_editor_set_entity_position,_editor_pick," ++
    "_editor_scene_digest,_editor_set_camera,_editor_release_camera,_editor_set_state," ++
    "_editor_load_animation_def,_editor_reload_prefab";
pub const wasm_editor_exported_runtime_methods_arg =
    "-sEXPORTED_RUNTIME_METHODS=ccall,cwrap,HEAPU8";

/// Emscripten pthreads link args for a threaded build (labelle-web#24), as in
/// labelle-bgfx. Untested with wgpu: emdawnwebgpu is used from the main
/// thread only.
pub const wasm_pthread_args = [_][]const u8{ "-pthread", "-sPTHREAD_POOL_SIZE=4", "-sINITIAL_MEMORY=67108864" };

pub fn pthreadArgs(wasm_threads: bool) []const []const u8 {
    return if (wasm_threads) &wasm_pthread_args else &.{};
}

/// emcc link optimization, independent of `-Doptimize` (labelle-bgfx#208):
/// `-Dwasm_link_opt=<level>` or `LABELLE_WASM_LINK_OPT=<level>`.
pub const WasmLinkOpt = enum { default, O0, O1, O2, O3, Os, Oz };
pub const wasm_link_opt_env = "LABELLE_WASM_LINK_OPT";
pub const wasm_link_opt_option = "wasm_link_opt";

pub fn parseWasmLinkOpt(value: ?[]const u8) error{InvalidWasmLinkOpt}!WasmLinkOpt {
    const raw = value orelse return .default;
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (trimmed.len == 0) return .default;
    return std.meta.stringToEnum(WasmLinkOpt, trimmed) orelse error.InvalidWasmLinkOpt;
}

pub fn emccOptArg(optimize: std.lang.Optimize, link_opt: WasmLinkOpt) []const u8 {
    return switch (link_opt) {
        .default => switch (optimize) {
            .debug => "-Og",
            .small => "-Oz",
            .safe, .fast => "-O3",
        },
        .O0 => "-O0",
        .O1 => "-O1",
        .O2 => "-O2",
        .O3 => "-O3",
        .Os => "-Os",
        .Oz => "-Oz",
    };
}

pub const EmccOptimizeArgs = struct {
    buf: [3][]const u8,
    len: usize,
    pub fn slice(self: *const EmccOptimizeArgs) []const []const u8 {
        return self.buf[0..self.len];
    }
};

/// Debug: `<-O> -sSAFE_HEAP=1 -sSTACK_OVERFLOW_CHECK=1`; ReleaseSafe keeps
/// assertions explicitly; ReleaseFast/Small turn them off.
pub fn emccOptimizeArgs(optimize: std.lang.Optimize, link_opt: WasmLinkOpt) EmccOptimizeArgs {
    const o = emccOptArg(optimize, link_opt);
    return switch (optimize) {
        .debug => .{ .buf = .{ o, "-sSAFE_HEAP=1", "-sSTACK_OVERFLOW_CHECK=1" }, .len = 3 },
        .safe => .{ .buf = .{ "-sASSERTIONS=1", o, "" }, .len = 2 },
        .fast, .small => .{ .buf = .{ "-sASSERTIONS=0", o, "" }, .len = 2 },
    };
}

/// `-Dwasm_link_opt` if given, else `LABELLE_WASM_LINK_OPT`, else `default`.
/// Declares the build option on `b`: call it once per builder.
pub fn resolveWasmLinkOpt(b: *std.Build) WasmLinkOpt {
    const from_option = b.option(
        WasmLinkOpt,
        wasm_link_opt_option,
        "emcc link optimization, independent of -Doptimize (default: the -Doptimize mapping; O1 = fast CI/preview link). Overrides " ++ wasm_link_opt_env,
    );
    if (from_option) |v| return v;
    const from_env = configureEnv(b, wasm_link_opt_env);
    return parseWasmLinkOpt(from_env) catch std.debug.panic(
        "{s}='{s}' is not a WASM link level; use one of default, O0, O1, O2, O3, Os, Oz",
        .{ wasm_link_opt_env, from_env.? },
    );
}

pub const EmLinkOptions = struct {
    optimize: std.lang.Optimize,
    /// The game (or example) compiled to a static lib. emcc gets it plus every
    /// static lib in its compile-dependency graph (plugin C libs etc.).
    lib_main: *std.Build.Step.Compile,
    /// The emsdk dependency, or null when a valid `EMSDK` is set (then the
    /// package is never fetched). Falling back without one panics.
    emsdk: ?*std.Build.Dependency,
    editor_preview: bool = false,
    wasm_threads: bool = false,
    link_opt: WasmLinkOpt = .default,
};

const EmToolResolution = union(enum) {
    managed: Managed,
    dep,

    const Managed = struct {
        tool: []const u8,
        em_config: []const u8,

        fn deinit(self: Managed, gpa: std.mem.Allocator) void {
            gpa.free(self.tool);
            gpa.free(self.em_config);
        }
    };
};

/// Prefer an external `EMSDK` when `<EMSDK>/upstream/emscripten/<tool>` and
/// `<EMSDK>/.emscripten` both exist; otherwise the emsdk dependency. `fs`
/// exposes `exists(path) bool`, so the decision is testable.
fn emToolPath(gpa: std.mem.Allocator, env_emsdk: ?[]const u8, tool: []const u8, fs: anytype) EmToolResolution {
    const root = env_emsdk orelse return .dep;
    if (root.len == 0) return .dep;
    const abs = std.fs.path.join(gpa, &.{ root, "upstream", "emscripten", tool }) catch return .dep;
    if (!fs.exists(abs)) {
        gpa.free(abs);
        return .dep;
    }
    const em_config = std.fs.path.join(gpa, &.{ root, ".emscripten" }) catch {
        gpa.free(abs);
        return .dep;
    };
    if (!fs.exists(em_config)) {
        gpa.free(abs);
        gpa.free(em_config);
        return .dep;
    }
    return .{ .managed = .{ .tool = abs, .em_config = em_config } };
}

const EmTool = struct {
    exe: std.Build.LazyPath,
    em_config: []const u8,
    activate: ?*std.Build.Step.Run = null,
};

const EmSource = enum { managed, dep };

/// Activate (never install) the dependency emsdk, only on the dependency
/// fallback and only while it has no `.emscripten`.
fn needsDepActivation(source: EmSource, dep_activated: bool) bool {
    return source == .dep and !dep_activated;
}

const dep_activate_step_name = "hook: emsdk activate latest (zig-pkg emsdk)";

/// Pin `run`'s EM_CONFIG to the chosen emsdk's `.emscripten` and pass only
/// toolchain-relevant environment (so CI job ids don't bust the cache key).
pub fn pinEmConfig(run: *std.Build.Step.Run, em_config: []const u8) void {
    const b = run.step.owner;
    b.graph.poisonCache();
    const source = &b.graph.environ_map;
    const keys = b.allocator.dupe([]const u8, source.keys()) catch @panic("OOM");
    std.mem.sort([]const u8, keys, {}, struct {
        fn lessThan(_: void, a: []const u8, c: []const u8) bool {
            return std.mem.order(u8, a, c) == .lt;
        }
    }.lessThan);
    run.clearEnvironment();
    for (keys) |key| {
        if (emccEnvironmentKey(key)) run.setEnvironmentVariable(key, source.get(key).?);
    }
    run.setEnvironmentVariable("EM_CONFIG", em_config);
}

fn emccEnvironmentKey(key: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(key, "EM_CONFIG")) return false;
    for ([_][]const u8{ "EM_", "EMCC_", "EMSDK", "LLVM_", "BINARYEN_", "NODE_", "PYTHON", "LC_" }) |prefix| {
        if (std.mem.startsWith(u8, key, prefix)) return true;
    }
    for ([_][]const u8{
        "PATH",              "HOME",                       "USERPROFILE",       "SYSTEMROOT",         "WINDIR",         "COMSPEC",
        "PATHEXT",           "TMP",                        "TEMP",              "TMPDIR",             "LANG",           "LD_LIBRARY_PATH",
        "DYLD_LIBRARY_PATH", "DYLD_FALLBACK_LIBRARY_PATH", "SOURCE_DATE_EPOCH",
        // emcc downloads the emdawnwebgpu port on first use (Python urllib):
        // keep the user's proxy and CA settings.
        "HTTP_PROXY",         "HTTPS_PROXY",    "NO_PROXY",
        "ALL_PROXY",         "SSL_CERT_FILE",              "SSL_CERT_DIR",      "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE",
    }) |name| {
        if (std.ascii.eqlIgnoreCase(key, name)) return true;
    }
    return false;
}

const BuildFs = struct {
    b: *std.Build,
    fn exists(self: @This(), path: []const u8) bool {
        return configurePathExists(self.b, path);
    }
};

fn emccName() []const u8 {
    return if (builtin.target.os.tag == .windows) "emcc.bat" else "emcc";
}

fn emTool(b: *std.Build, emsdk_opt: ?*std.Build.Dependency) EmTool {
    const tool = emccName();
    switch (emToolPath(b.allocator, configureEnv(b, "EMSDK"), tool, BuildFs{ .b = b })) {
        .managed => |m| return .{ .exe = b.graph.cwdRelativePath(m.tool), .em_config = m.em_config },
        .dep => {
            const emsdk = emsdk_opt orelse std.debug.panic(
                "emsdk: no valid EMSDK (needs upstream/emscripten/{s} and .emscripten) and no emsdk dependency was passed to emLinkStep",
                .{tool},
            );
            const em_config = depPathString(b, emsdk, ".emscripten");
            return .{
                .exe = emsdk.path(b.fmt("upstream/emscripten/{s}", .{tool})),
                .em_config = em_config,
                .activate = if (needsDepActivation(.dep, configurePathExists(b, em_config)))
                    depActivateStep(b, emsdk)
                else
                    null,
            };
        },
    }
}

/// Whether emcc will come from a valid external `EMSDK`, i.e. the emsdk
/// dependency is not needed and must not be fetched.
pub fn externalEmsdkValid(b: *std.Build) bool {
    switch (emToolPath(b.allocator, configureEnv(b, "EMSDK"), emccName(), BuildFs{ .b = b })) {
        .managed => |m| {
            m.deinit(b.allocator);
            return true;
        },
        .dep => return false,
    }
}

fn depActivateStep(b: *std.Build, emsdk: *std.Build.Dependency) *std.Build.Step.Run {
    const run = std.Build.Step.Run.create(b, dep_activate_step_name);
    if (builtin.target.os.tag == .windows) {
        run.addFileArg2(emsdk.path("emsdk.bat"), .{ .make_absolute = true });
    } else {
        run.addArg("bash");
        run.addFileArg2(emsdk.path("emsdk"), .{ .make_absolute = true });
    }
    run.addArgs(&.{ "activate", "latest" });
    return run;
}

/// The emcc link: `lib_main` and its static-lib dependencies into
/// `<lib_main.name>.{html,js,wasm}`, installed under `web/`.
pub fn emLinkStep(b: *std.Build, options: EmLinkOptions) *std.Build.Step.InstallDir {
    const emcc = std.Build.Step.Run.create(b, "emcc");
    const em = emTool(b, options.emsdk);
    emcc.addFileArg2(em.exe, .{});
    pinEmConfig(emcc, em.em_config);
    if (em.activate) |activate| {
        activate.step.dependOn(&options.lib_main.step);
        emcc.step.dependOn(&activate.step);
    }
    const opt_args = emccOptimizeArgs(options.optimize, options.link_opt);
    emcc.addArgs(opt_args.slice());
    emcc.addArg(wasm_webgpu_port_arg);
    emcc.addArg(wasm_link_as_cxx_arg);
    emcc.addArg(wasm_allow_memory_growth_arg);
    emcc.addArg(wasm_stack_size_arg);
    if (options.editor_preview) {
        emcc.addArg(wasm_editor_exported_functions_arg);
        emcc.addArg(wasm_editor_exported_runtime_methods_arg);
    }
    emcc.addArgs(pthreadArgs(options.wasm_threads));
    for (options.lib_main.getCompileDependencies(false)) |dep| {
        if (dep.kind == .lib) emcc.addArtifactArg2(dep, .{});
    }
    emcc.addArg("-o");
    const out_file = emcc.addOutputFileArg2(b.fmt("{s}.html", .{options.lib_main.name}), .{});

    const install = b.addInstallDirectory(.{
        .source_dir = out_file.dirname(),
        .install_dir = .prefix,
        .install_subdir = "web",
    });
    install.step.dependOn(&emcc.step);
    return install;
}

/// Runs after the generic module/artifact wiring. Desktop has no residual;
/// wasm adds the emcc link + install/run wiring.
pub fn post_wire(b: *std.Build, ctx: HookContext) void {
    switch (ctx.platform) {
        .desktop => {},
        .wasm => {
            // Declares the option first, so it exists on the pass that returns
            // early below while the emsdk package is being fetched.
            const link_opt = resolveWasmLinkOpt(b);
            const emsdk: ?*std.Build.Dependency = if (externalEmsdkValid(b))
                null
            else
                b.dependencyLazy("emsdk", .{}) catch return;
            const install = emLinkStep(b, .{
                .optimize = ctx.optimize,
                .lib_main = ctx.root_artifact,
                .emsdk = emsdk,
                .editor_preview = ctx.editor_preview,
                .wasm_threads = ctx.wasm_threads,
                .link_opt = link_opt,
            });
            b.getInstallStep().dependOn(&install.step);
            const run_step = b.step("run", "Serve WASM build");
            run_step.dependOn(&install.step);
        },
        .android, .ios => std.debug.panic("the wgpu backend has no {s} platform", .{@tagName(ctx.platform)}),
    }
}

// ── Tests ───────────────────────────────────────────────────────────────

const testing = std.testing;

test "emLinkStep and post_wire typecheck against std.Build" {
    _ = &emLinkStep;
    _ = &resolve_target;
}

test "HOOK_ABI_VERSION is 2 (matches manifest_v2)" {
    try testing.expectEqual(@as(u8, 2), HOOK_ABI_VERSION);
}

test "wasm emcc args: emdawnwebgpu port, C++ link, memory growth, 512 KB stack" {
    try testing.expectEqualStrings("--use-port=emdawnwebgpu", wasm_webgpu_port_arg);
    try testing.expectEqualStrings("-sDEFAULT_TO_CXX=1", wasm_link_as_cxx_arg);
    try testing.expectEqualStrings("-sALLOW_MEMORY_GROWTH=1", wasm_allow_memory_growth_arg);
    try testing.expectEqualStrings("-sSTACK_SIZE=524288", wasm_stack_size_arg);
}

test "editor-preview exports: _main first" {
    try testing.expect(std.mem.startsWith(u8, wasm_editor_exported_functions_arg, "-sEXPORTED_FUNCTIONS=_main,"));
}

test "wasm link opt: default mapping and explicit levels" {
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "-Og", "-sSAFE_HEAP=1", "-sSTACK_OVERFLOW_CHECK=1" }), emccOptimizeArgs(.debug, .default).slice());
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "-sASSERTIONS=1", "-O3" }), emccOptimizeArgs(.safe, .default).slice());
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "-sASSERTIONS=0", "-Oz" }), emccOptimizeArgs(.small, .default).slice());
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "-sASSERTIONS=1", "-O1" }), emccOptimizeArgs(.safe, .O1).slice());
    try testing.expectEqual(WasmLinkOpt.default, try parseWasmLinkOpt(null));
    try testing.expectEqual(WasmLinkOpt.Oz, try parseWasmLinkOpt(" Oz\n"));
    try testing.expectError(error.InvalidWasmLinkOpt, parseWasmLinkOpt("-O1"));
}

test "wasm threads: pthread args only when threaded" {
    try testing.expectEqual(@as(usize, 0), pthreadArgs(false).len);
    try testing.expectEqualSlices([]const u8, &wasm_pthread_args, pthreadArgs(true));
}

test "emToolPath: EMSDK unset or empty → dependency" {
    const Fs = struct {
        fn exists(_: @This(), _: []const u8) bool {
            return true;
        }
    };
    try testing.expect(emToolPath(testing.allocator, null, "emcc", Fs{}) == .dep);
    try testing.expect(emToolPath(testing.allocator, "", "emcc", Fs{}) == .dep);
}

test "emToolPath: activated EMSDK → its emcc under its own .emscripten" {
    const Fs = struct {
        fn exists(_: @This(), path: []const u8) bool {
            return std.mem.endsWith(u8, path, "emcc") or std.mem.endsWith(u8, path, ".emscripten");
        }
    };
    const root = "/opt/emsdk";
    switch (emToolPath(testing.allocator, root, "emcc", Fs{})) {
        .managed => |p| {
            defer p.deinit(testing.allocator);
            const tool = try std.fs.path.join(testing.allocator, &.{ root, "upstream", "emscripten", "emcc" });
            defer testing.allocator.free(tool);
            const cfg = try std.fs.path.join(testing.allocator, &.{ root, ".emscripten" });
            defer testing.allocator.free(cfg);
            try testing.expectEqualStrings(tool, p.tool);
            try testing.expectEqualStrings(cfg, p.em_config);
        },
        .dep => return error.TestExpectedManaged,
    }
}

test "emToolPath: installed but not activated EMSDK → dependency" {
    const Fs = struct {
        fn exists(_: @This(), path: []const u8) bool {
            return std.mem.endsWith(u8, path, "emcc");
        }
    };
    try testing.expect(emToolPath(testing.allocator, "/opt/emsdk", "emcc", Fs{}) == .dep);
}

test "needsDepActivation: only the unactivated dependency fallback" {
    try testing.expect(!needsDepActivation(.managed, false));
    try testing.expect(needsDepActivation(.dep, false));
    try testing.expect(!needsDepActivation(.dep, true));
}

test "emcc environment excludes CI identity and keeps toolchain inputs" {
    for ([_][]const u8{ "GITHUB_RUN_ID", "CI_JOB_TOKEN", "EM_CONFIG" }) |key| try testing.expect(!emccEnvironmentKey(key));
    for ([_][]const u8{ "PATH", "HOME", "EM_CACHE", "EMCC_CFLAGS", "LLVM_ROOT", "https_proxy", "SSL_CERT_FILE" }) |key| try testing.expect(emccEnvironmentKey(key));
}
