//! Browser WebGPU binding for the wasm32-emscripten build.
//!
//! On the web, `webgpu.h` is implemented by Emscripten's `emdawnwebgpu` port
//! (Dawn's webgpu.h on top of the browser's WebGPU JS API, linked with
//! `--use-port=emdawnwebgpu`). The desktop binding, `wgpu_native_zig`, is
//! written against wgpu-native v25's header revision, which is NOT
//! ABI-compatible with the stabilised webgpu.h that emdawnwebgpu ships:
//! enum values were renumbered (`TextureFormat`, `FeatureName`, `VertexFormat`,
//! the request statuses, ...) and several structs gained fields
//! (`VertexAttribute.nextInChain`, `VertexBufferLayout.nextInChain`,
//! `BindGroupLayoutEntry.bindingArraySize`,
//! `PipelineLayoutDescriptor.immediateSize`). Swapping the native library for
//! emdawnwebgpu at link time would therefore pass wrong values.
//!
//! This file is the subset of webgpu.h that `src/window.zig` uses, laid out
//! exactly as emdawnwebgpu's header (Dawn release v20251002.162335, the one
//! Emscripten 4.0.23 pins), under the SAME Zig names and call shapes as
//! `wgpu_native_zig`. `build.zig` hands it to `window.zig` as the `wgpu`
//! import on emscripten, so the render code is shared with desktop. Only what
//! the backend calls is declared; extend it together with window.zig.
//! Field layouts are checked against the C header by `zig build
//! web-abi-check` (see build.zig), which needs an emsdk with the port fetched.
const std = @import("std");

pub const WGPUBool = u32;
pub const WGPUFlags = u64;
pub const WGPU_STRLEN: usize = std.math.maxInt(usize);
pub const WGPU_DEPTH_SLICE_UNDEFINED: u32 = std.math.maxInt(u32);
pub const WGPU_MIP_LEVEL_COUNT_UNDEFINED: u32 = std.math.maxInt(u32);
pub const WGPU_ARRAY_LAYER_COUNT_UNDEFINED: u32 = std.math.maxInt(u32);
pub const WGPU_WHOLE_SIZE: u64 = std.math.maxInt(u64);

pub const StringView = extern struct {
    data: ?[*]const u8 = null,
    length: usize = WGPU_STRLEN,

    pub inline fn fromSlice(slice: []const u8) StringView {
        return .{ .data = slice.ptr, .length = slice.len };
    }

    pub fn toSlice(self: StringView) ?[]const u8 {
        const data = self.data orelse return null;
        if (self.length == WGPU_STRLEN) return std.mem.sliceTo(@as([*:0]const u8, @ptrCast(data)), 0);
        return data[0..self.length];
    }
};

pub const SType = enum(u32) {
    shader_source_wgsl = 0x00000002,
    emscripten_surface_source_canvas_html_selector = 0x00040000,
    _,
};

pub const ChainedStruct = extern struct {
    next: ?*const ChainedStruct = null,
    s_type: SType,
};

pub const Status = enum(u32) {
    success = 0x00000001,
    @"error" = 0x00000002,
    _,
};

// ── Enums (values from emdawnwebgpu's webgpu.h) ─────────────────────────

pub const FeatureName = enum(u32) {
    texture_compression_astc = 0x00000007,
    _,
};

pub const TextureFormat = enum(u32) {
    undefined = 0x00000000,
    rgba8_unorm = 0x00000016,
    bgra8_unorm = 0x0000001B,
    astc4x4_unorm = 0x0000004A,
    astc5x4_unorm = 0x0000004C,
    astc5x5_unorm = 0x0000004E,
    astc6x5_unorm = 0x00000050,
    astc6x6_unorm = 0x00000052,
    astc8x5_unorm = 0x00000054,
    astc8x6_unorm = 0x00000056,
    astc8x8_unorm = 0x00000058,
    astc10x5_unorm = 0x0000005A,
    astc10x6_unorm = 0x0000005C,
    astc10x8_unorm = 0x0000005E,
    astc10x10_unorm = 0x00000060,
    astc12x10_unorm = 0x00000062,
    astc12x12_unorm = 0x00000064,
    _,
};

pub const VertexFormat = enum(u32) {
    float32x2 = 0x0000001D,
    uint32 = 0x00000020,
    _,
};

pub const VertexStepMode = enum(u32) {
    undefined = 0x00000000,
    vertex = 0x00000001,
    instance = 0x00000002,
};

pub const BlendFactor = enum(u32) {
    undefined = 0x00000000,
    zero = 0x00000001,
    one = 0x00000002,
    src = 0x00000003,
    one_minus_src = 0x00000004,
    src_alpha = 0x00000005,
    one_minus_src_alpha = 0x00000006,
    dst = 0x00000007,
    one_minus_dst = 0x00000008,
    dst_alpha = 0x00000009,
    one_minus_dst_alpha = 0x0000000A,
    _,
};

pub const BlendOperation = enum(u32) {
    undefined = 0x00000000,
    add = 0x00000001,
    subtract = 0x00000002,
    reverse_subtract = 0x00000003,
    min = 0x00000004,
    max = 0x00000005,
};

pub const LoadOp = enum(u32) {
    undefined = 0x00000000,
    load = 0x00000001,
    clear = 0x00000002,
};

pub const StoreOp = enum(u32) {
    undefined = 0x00000000,
    store = 0x00000001,
    discard = 0x00000002,
};

pub const IndexFormat = enum(u32) {
    undefined = 0x00000000,
    uint16 = 0x00000001,
    uint32 = 0x00000002,
};

pub const PresentMode = enum(u32) {
    undefined = 0x00000000,
    fifo = 0x00000001,
    fifo_relaxed = 0x00000002,
    immediate = 0x00000003,
    mailbox = 0x00000004,
};

pub const CompositeAlphaMode = enum(u32) {
    auto = 0x00000000,
    @"opaque" = 0x00000001,
    premultiplied = 0x00000002,
    unpremultiplied = 0x00000003,
    inherit = 0x00000004,
};

pub const AddressMode = enum(u32) {
    undefined = 0x00000000,
    clamp_to_edge = 0x00000001,
    repeat = 0x00000002,
    mirror_repeat = 0x00000003,
};

pub const FilterMode = enum(u32) {
    undefined = 0x00000000,
    nearest = 0x00000001,
    linear = 0x00000002,
};

pub const MipmapFilterMode = enum(u32) {
    undefined = 0x00000000,
    nearest = 0x00000001,
    linear = 0x00000002,
};

pub const CompareFunction = enum(u32) {
    undefined = 0x00000000,
    _,
};

pub const TextureSampleType = enum(u32) {
    binding_not_used = 0x00000000,
    undefined = 0x00000001,
    float = 0x00000002,
    unfilterable_float = 0x00000003,
    _,
};

pub const TextureViewDimension = enum(u32) {
    undefined = 0x00000000,
    @"1d" = 0x00000001,
    @"2d" = 0x00000002,
    @"2d_array" = 0x00000003,
    _,
};

pub const TextureDimension = enum(u32) {
    undefined = 0x00000000,
    @"1d" = 0x00000001,
    @"2d" = 0x00000002,
    @"3d" = 0x00000003,
};

pub const TextureAspect = enum(u32) {
    undefined = 0x00000000,
    all = 0x00000001,
    _,
};

pub const SamplerBindingType = enum(u32) {
    binding_not_used = 0x00000000,
    undefined = 0x00000001,
    filtering = 0x00000002,
    non_filtering = 0x00000003,
    comparison = 0x00000004,
};

pub const BufferBindingType = enum(u32) {
    binding_not_used = 0x00000000,
    _,
};

pub const StorageTextureAccess = enum(u32) {
    binding_not_used = 0x00000000,
    _,
};

pub const PrimitiveTopology = enum(u32) {
    undefined = 0x00000000,
    point_list = 0x00000001,
    line_list = 0x00000002,
    line_strip = 0x00000003,
    triangle_list = 0x00000004,
    triangle_strip = 0x00000005,
};

pub const FrontFace = enum(u32) {
    undefined = 0x00000000,
    ccw = 0x00000001,
    cw = 0x00000002,
};

pub const CullMode = enum(u32) {
    undefined = 0x00000000,
    none = 0x00000001,
    front = 0x00000002,
    back = 0x00000003,
};

pub const CallbackMode = enum(u32) {
    wait_any_only = 0x00000001,
    allow_process_events = 0x00000002,
    allow_spontaneous = 0x00000003,
};

pub const RequestAdapterStatus = enum(u32) {
    success = 0x00000001,
    callback_cancelled = 0x00000002,
    unavailable = 0x00000003,
    @"error" = 0x00000004,
    _,
};

pub const RequestDeviceStatus = enum(u32) {
    success = 0x00000001,
    callback_cancelled = 0x00000002,
    @"error" = 0x00000003,
    _,
};

pub const ErrorType = enum(u32) {
    no_error = 0x00000001,
    validation = 0x00000002,
    out_of_memory = 0x00000003,
    internal = 0x00000004,
    unknown = 0x00000005,
    _,
};

pub const DeviceLostReason = enum(u32) {
    unknown = 0x00000001,
    destroyed = 0x00000002,
    callback_cancelled = 0x00000003,
    failed_creation = 0x00000004,
    _,
};

pub const SurfaceGetCurrentTextureStatus = enum(u32) {
    success_optimal = 0x00000001,
    success_suboptimal = 0x00000002,
    timeout = 0x00000003,
    outdated = 0x00000004,
    lost = 0x00000005,
    @"error" = 0x00000006,
    _,
};

pub const FeatureLevel = enum(u32) {
    undefined = 0x00000000,
    compatibility = 0x00000001,
    core = 0x00000002,
};

pub const PowerPreference = enum(u32) {
    undefined = 0x00000000,
    low_power = 0x00000001,
    high_performance = 0x00000002,
};

pub const BackendType = enum(u32) {
    undefined = 0x00000000,
    _,
};

pub const OptionalBool = enum(u32) {
    false = 0x00000000,
    true = 0x00000001,
    undefined = 0x00000002,
};

// ── Bit flags ───────────────────────────────────────────────────────────

pub const BufferUsage = WGPUFlags;
pub const BufferUsages = struct {
    pub const none: BufferUsage = 0x0;
    pub const map_read: BufferUsage = 0x1;
    pub const map_write: BufferUsage = 0x2;
    pub const copy_src: BufferUsage = 0x4;
    pub const copy_dst: BufferUsage = 0x8;
    pub const index: BufferUsage = 0x10;
    pub const vertex: BufferUsage = 0x20;
    pub const uniform: BufferUsage = 0x40;
    pub const storage: BufferUsage = 0x80;
};

pub const TextureUsage = WGPUFlags;
pub const TextureUsages = struct {
    pub const none: TextureUsage = 0x0;
    pub const copy_src: TextureUsage = 0x1;
    pub const copy_dst: TextureUsage = 0x2;
    pub const texture_binding: TextureUsage = 0x4;
    pub const storage_binding: TextureUsage = 0x8;
    pub const render_attachment: TextureUsage = 0x10;
};

pub const ShaderStage = WGPUFlags;
pub const ShaderStages = struct {
    pub const none: ShaderStage = 0x0;
    pub const vertex: ShaderStage = 0x1;
    pub const fragment: ShaderStage = 0x2;
    pub const compute: ShaderStage = 0x4;
};

pub const ColorWriteMask = WGPUFlags;
pub const ColorWriteMasks = struct {
    pub const none: ColorWriteMask = 0x0;
    pub const all: ColorWriteMask = 0xF;
};

// ── Plain structs ───────────────────────────────────────────────────────

pub const Color = extern struct {
    r: f64 = 0,
    g: f64 = 0,
    b: f64 = 0,
    a: f64 = 0,
};

pub const Extent3D = extern struct {
    width: u32,
    height: u32 = 1,
    depth_or_array_layers: u32 = 1,
};

pub const Origin3D = extern struct {
    x: u32 = 0,
    y: u32 = 0,
    z: u32 = 0,
};

pub const BlendComponent = extern struct {
    operation: BlendOperation = .add,
    src_factor: BlendFactor = .one,
    dst_factor: BlendFactor = .zero,
};

pub const BlendState = extern struct {
    color: BlendComponent = .{},
    alpha: BlendComponent = .{},
};

pub const ColorTargetState = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    format: TextureFormat,
    blend: ?*const BlendState = null,
    write_mask: ColorWriteMask = ColorWriteMasks.all,
};

pub const VertexAttribute = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    format: VertexFormat,
    offset: u64,
    shader_location: u32,
};

pub const VertexBufferLayout = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    step_mode: VertexStepMode = .vertex,
    array_stride: u64,
    attribute_count: usize,
    attributes: [*]const VertexAttribute,
};

pub const ConstantEntry = opaque {};

pub const VertexState = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    module: *ShaderModule,
    entry_point: StringView = .{},
    constant_count: usize = 0,
    constants: ?*const ConstantEntry = null,
    buffer_count: usize = 0,
    buffers: [*]const VertexBufferLayout = &[0]VertexBufferLayout{},
};

pub const FragmentState = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    module: *ShaderModule,
    entry_point: StringView = .{},
    constant_count: usize = 0,
    constants: ?*const ConstantEntry = null,
    target_count: usize,
    targets: [*]const ColorTargetState,
};

pub const PrimitiveState = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    topology: PrimitiveTopology = .triangle_list,
    strip_index_format: IndexFormat = .undefined,
    front_face: FrontFace = .ccw,
    cull_mode: CullMode = .none,
    unclipped_depth: WGPUBool = 0,
};

pub const MultisampleState = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    count: u32 = 1,
    mask: u32 = 0xFFFFFFFF,
    alpha_to_coverage_enabled: WGPUBool = 0,
};

pub const DepthStencilState = opaque {};

pub const RenderPipelineDescriptor = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    label: StringView = .{},
    layout: ?*PipelineLayout = null,
    vertex: VertexState,
    primitive: PrimitiveState = .{},
    depth_stencil: ?*const DepthStencilState = null,
    multisample: MultisampleState = .{},
    fragment: ?*const FragmentState = null,
};

pub const BufferDescriptor = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    label: StringView = .{},
    usage: BufferUsage,
    size: u64,
    mapped_at_creation: WGPUBool = 0,
};

pub const TextureDescriptor = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    label: StringView = .{},
    usage: TextureUsage,
    dimension: TextureDimension = .@"2d",
    size: Extent3D,
    format: TextureFormat,
    mip_level_count: u32 = 1,
    sample_count: u32 = 1,
    view_format_count: usize = 0,
    view_formats: [*]const TextureFormat = &[0]TextureFormat{},
};

pub const TextureViewDescriptor = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    label: StringView = .{},
    format: TextureFormat = .undefined,
    dimension: TextureViewDimension = .undefined,
    base_mip_level: u32 = 0,
    mip_level_count: u32 = WGPU_MIP_LEVEL_COUNT_UNDEFINED,
    base_array_layer: u32 = 0,
    array_layer_count: u32 = WGPU_ARRAY_LAYER_COUNT_UNDEFINED,
    aspect: TextureAspect = .all,
    usage: TextureUsage = TextureUsages.none,
};

pub const SamplerDescriptor = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    label: StringView = .{},
    address_mode_u: AddressMode = .clamp_to_edge,
    address_mode_v: AddressMode = .clamp_to_edge,
    address_mode_w: AddressMode = .clamp_to_edge,
    mag_filter: FilterMode = .nearest,
    min_filter: FilterMode = .nearest,
    mipmap_filter: MipmapFilterMode = .nearest,
    lod_min_clamp: f32 = 0,
    lod_max_clamp: f32 = 32,
    compare: CompareFunction = .undefined,
    max_anisotropy: u16 = 1,
};

pub const BufferBindingLayout = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    type: BufferBindingType = .binding_not_used,
    has_dynamic_offset: WGPUBool = 0,
    min_binding_size: u64 = 0,
};

pub const SamplerBindingLayout = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    type: SamplerBindingType = .binding_not_used,
};

pub const TextureBindingLayout = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    sample_type: TextureSampleType = .binding_not_used,
    view_dimension: TextureViewDimension = .undefined,
    multisampled: WGPUBool = 0,
};

pub const StorageTextureBindingLayout = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    access: StorageTextureAccess = .binding_not_used,
    format: TextureFormat = .undefined,
    view_dimension: TextureViewDimension = .undefined,
};

pub const BindGroupLayoutEntry = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    binding: u32,
    visibility: ShaderStage,
    binding_array_size: u32 = 0,
    buffer: BufferBindingLayout = .{},
    sampler: SamplerBindingLayout = .{},
    texture: TextureBindingLayout = .{},
    storage_texture: StorageTextureBindingLayout = .{},
};

pub const BindGroupLayoutDescriptor = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    label: StringView = .{},
    entry_count: usize,
    entries: [*]const BindGroupLayoutEntry,
};

pub const BindGroupEntry = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    binding: u32,
    buffer: ?*Buffer = null,
    offset: u64 = 0,
    size: u64 = WGPU_WHOLE_SIZE,
    sampler: ?*Sampler = null,
    texture_view: ?*TextureView = null,
};

pub const BindGroupDescriptor = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    label: StringView = .{},
    layout: *BindGroupLayout,
    entry_count: usize,
    entries: [*]const BindGroupEntry,
};

pub const PipelineLayoutDescriptor = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    label: StringView = .{},
    bind_group_layout_count: usize,
    bind_group_layouts: [*]const *BindGroupLayout,
    immediate_size: u32 = 0,
};

pub const ShaderModuleDescriptor = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    label: StringView = .{},
};

pub const ShaderSourceWGSL = extern struct {
    chain: ChainedStruct = .{ .s_type = .shader_source_wgsl },
    code: StringView,
};

pub const ShaderModuleWGSLMergedDescriptor = struct {
    label: []const u8 = "",
    code: []const u8,
};

/// Same call shape as `wgpu_native_zig.shaderModuleWGSLDescriptor`. The WGSL
/// source struct is a temporary of the caller's full expression (the call is
/// inlined), so the returned descriptor is only valid as the direct argument
/// of `createShaderModule`, exactly as window.zig uses it.
pub inline fn shaderModuleWGSLDescriptor(descriptor: ShaderModuleWGSLMergedDescriptor) ShaderModuleDescriptor {
    return .{
        .next_in_chain = @ptrCast(&ShaderSourceWGSL{ .code = StringView.fromSlice(descriptor.code) }),
        .label = StringView.fromSlice(descriptor.label),
    };
}

pub const SurfaceDescriptor = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    label: StringView = .{},
};

pub const EmscriptenSurfaceSourceCanvasHTMLSelector = extern struct {
    chain: ChainedStruct = .{ .s_type = .emscripten_surface_source_canvas_html_selector },
    selector: StringView,
};

pub const SurfaceConfiguration = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    device: *Device,
    format: TextureFormat,
    usage: TextureUsage = TextureUsages.render_attachment,
    width: u32,
    height: u32,
    view_format_count: usize = 0,
    view_formats: [*]const TextureFormat = &[0]TextureFormat{},
    alpha_mode: CompositeAlphaMode = .auto,
    present_mode: PresentMode = .fifo,
};

pub const SurfaceTexture = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    texture: ?*Texture = null,
    status: SurfaceGetCurrentTextureStatus = .@"error",
};

pub const ColorAttachment = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    view: ?*TextureView,
    depth_slice: u32 = WGPU_DEPTH_SLICE_UNDEFINED,
    resolve_target: ?*TextureView = null,
    load_op: LoadOp = .clear,
    store_op: StoreOp = .store,
    clear_value: Color = .{},
};

pub const RenderPassDescriptor = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    label: StringView = .{},
    color_attachment_count: usize,
    color_attachments: [*]const ColorAttachment,
    depth_stencil_attachment: ?*const anyopaque = null,
    occlusion_query_set: ?*anyopaque = null,
    timestamp_writes: ?*const anyopaque = null,
};

pub const CommandEncoderDescriptor = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    label: StringView = .{},
};

pub const CommandBufferDescriptor = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    label: StringView = .{},
};

pub const TexelCopyTextureInfo = extern struct {
    texture: *Texture,
    mip_level: u32 = 0,
    origin: Origin3D = .{},
    aspect: TextureAspect = .all,
};

pub const TexelCopyBufferLayout = extern struct {
    offset: u64 = 0,
    bytes_per_row: u32,
    rows_per_image: u32,
};

pub const RequestAdapterOptions = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    feature_level: FeatureLevel = .core,
    power_preference: PowerPreference = .undefined,
    force_fallback_adapter: WGPUBool = 0,
    backend_type: BackendType = .undefined,
    compatible_surface: ?*Surface = null,
};

pub const Future = extern struct {
    id: u64,
};

pub const RequestAdapterCallback = *const fn (status: RequestAdapterStatus, adapter: ?*Adapter, message: StringView, userdata1: ?*anyopaque, userdata2: ?*anyopaque) callconv(.c) void;
pub const RequestDeviceCallback = *const fn (status: RequestDeviceStatus, device: ?*Device, message: StringView, userdata1: ?*anyopaque, userdata2: ?*anyopaque) callconv(.c) void;
pub const DeviceLostCallback = *const fn (device: *const ?*Device, reason: DeviceLostReason, message: StringView, userdata1: ?*anyopaque, userdata2: ?*anyopaque) callconv(.c) void;
pub const UncapturedErrorCallback = *const fn (device: *const ?*Device, type: ErrorType, message: StringView, userdata1: ?*anyopaque, userdata2: ?*anyopaque) callconv(.c) void;

pub const RequestAdapterCallbackInfo = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    mode: CallbackMode = .allow_spontaneous,
    callback: ?RequestAdapterCallback,
    userdata1: ?*anyopaque = null,
    userdata2: ?*anyopaque = null,
};

pub const RequestDeviceCallbackInfo = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    mode: CallbackMode = .allow_spontaneous,
    callback: ?RequestDeviceCallback,
    userdata1: ?*anyopaque = null,
    userdata2: ?*anyopaque = null,
};

pub const DeviceLostCallbackInfo = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    mode: CallbackMode = .allow_spontaneous,
    callback: ?DeviceLostCallback = null,
    userdata1: ?*anyopaque = null,
    userdata2: ?*anyopaque = null,
};

pub const UncapturedErrorCallbackInfo = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    callback: ?UncapturedErrorCallback = null,
    userdata1: ?*anyopaque = null,
    userdata2: ?*anyopaque = null,
};

pub const QueueDescriptor = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    label: StringView = .{},
};

pub const Limits = opaque {};

pub const DeviceDescriptor = extern struct {
    next_in_chain: ?*const ChainedStruct = null,
    label: StringView = .{},
    required_feature_count: usize = 0,
    required_features: [*]const FeatureName = &[0]FeatureName{},
    required_limits: ?*const Limits = null,
    default_queue: QueueDescriptor = .{},
    device_lost_callback_info: DeviceLostCallbackInfo = .{},
    uncaptured_error_callback_info: UncapturedErrorCallbackInfo = .{},
};

pub const InstanceDescriptor = opaque {};

// ── Handles ─────────────────────────────────────────────────────────────

pub const Instance = opaque {
    pub inline fn create(descriptor: ?*const InstanceDescriptor) ?*Instance {
        return wgpuCreateInstance(descriptor);
    }
    pub inline fn createSurface(self: *Instance, descriptor: *const SurfaceDescriptor) ?*Surface {
        return wgpuInstanceCreateSurface(self, descriptor);
    }
    pub inline fn requestAdapter(self: *Instance, options: ?*const RequestAdapterOptions, info: RequestAdapterCallbackInfo) Future {
        return wgpuInstanceRequestAdapter(self, options, info);
    }
    pub inline fn release(self: *Instance) void {
        wgpuInstanceRelease(self);
    }
};

pub const Adapter = opaque {
    pub inline fn hasFeature(self: *Adapter, feature: FeatureName) bool {
        return wgpuAdapterHasFeature(self, feature) != 0;
    }
    pub inline fn requestDevice(self: *Adapter, descriptor: ?*const DeviceDescriptor, info: RequestDeviceCallbackInfo) Future {
        return wgpuAdapterRequestDevice(self, descriptor, info);
    }
    pub inline fn release(self: *Adapter) void {
        wgpuAdapterRelease(self);
    }
};

pub const Surface = opaque {
    pub inline fn configure(self: *Surface, config: *const SurfaceConfiguration) void {
        wgpuSurfaceConfigure(self, config);
    }
    pub inline fn getCurrentTexture(self: *Surface, surface_texture: *SurfaceTexture) void {
        wgpuSurfaceGetCurrentTexture(self, surface_texture);
    }
    /// The browser presents the canvas when the frame callback returns;
    /// emdawnwebgpu's `wgpuSurfacePresent` aborts. Kept so window.zig's
    /// acquire/present pairing compiles unchanged; it does nothing.
    pub inline fn present(self: *Surface) Status {
        _ = self;
        return .success;
    }
    pub inline fn release(self: *Surface) void {
        wgpuSurfaceRelease(self);
    }
};

pub const Device = opaque {
    pub inline fn getQueue(self: *Device) ?*Queue {
        return wgpuDeviceGetQueue(self);
    }
    pub inline fn createTexture(self: *Device, descriptor: *const TextureDescriptor) ?*Texture {
        return wgpuDeviceCreateTexture(self, descriptor);
    }
    pub inline fn createBuffer(self: *Device, descriptor: *const BufferDescriptor) ?*Buffer {
        return wgpuDeviceCreateBuffer(self, descriptor);
    }
    pub inline fn createShaderModule(self: *Device, descriptor: *const ShaderModuleDescriptor) ?*ShaderModule {
        return wgpuDeviceCreateShaderModule(self, descriptor);
    }
    pub inline fn createRenderPipeline(self: *Device, descriptor: *const RenderPipelineDescriptor) ?*RenderPipeline {
        return wgpuDeviceCreateRenderPipeline(self, descriptor);
    }
    pub inline fn createBindGroupLayout(self: *Device, descriptor: *const BindGroupLayoutDescriptor) ?*BindGroupLayout {
        return wgpuDeviceCreateBindGroupLayout(self, descriptor);
    }
    pub inline fn createBindGroup(self: *Device, descriptor: *const BindGroupDescriptor) ?*BindGroup {
        return wgpuDeviceCreateBindGroup(self, descriptor);
    }
    pub inline fn createPipelineLayout(self: *Device, descriptor: *const PipelineLayoutDescriptor) ?*PipelineLayout {
        return wgpuDeviceCreatePipelineLayout(self, descriptor);
    }
    pub inline fn createSampler(self: *Device, descriptor: ?*const SamplerDescriptor) ?*Sampler {
        return wgpuDeviceCreateSampler(self, descriptor);
    }
    pub inline fn createCommandEncoder(self: *Device, descriptor: ?*const CommandEncoderDescriptor) ?*CommandEncoder {
        return wgpuDeviceCreateCommandEncoder(self, descriptor);
    }
    pub inline fn release(self: *Device) void {
        wgpuDeviceRelease(self);
    }
};

pub const Queue = opaque {
    pub inline fn submit(self: *Queue, commands: []const *const CommandBuffer) void {
        wgpuQueueSubmit(self, commands.len, commands.ptr);
    }
    pub inline fn writeBuffer(self: *Queue, buffer: *Buffer, buffer_offset: u64, data: *const anyopaque, size: usize) void {
        wgpuQueueWriteBuffer(self, buffer, buffer_offset, data, size);
    }
    pub inline fn writeTexture(self: *Queue, destination: *const TexelCopyTextureInfo, data: *const anyopaque, data_size: usize, data_layout: *const TexelCopyBufferLayout, write_size: *const Extent3D) void {
        wgpuQueueWriteTexture(self, destination, data, data_size, data_layout, write_size);
    }
    pub inline fn release(self: *Queue) void {
        wgpuQueueRelease(self);
    }
};

pub const Texture = opaque {
    pub inline fn createView(self: *Texture, descriptor: ?*const TextureViewDescriptor) ?*TextureView {
        return wgpuTextureCreateView(self, descriptor);
    }
    pub inline fn release(self: *Texture) void {
        wgpuTextureRelease(self);
    }
};

pub const TextureView = opaque {
    pub inline fn release(self: *TextureView) void {
        wgpuTextureViewRelease(self);
    }
};

pub const Buffer = opaque {
    pub inline fn release(self: *Buffer) void {
        wgpuBufferRelease(self);
    }
};

pub const Sampler = opaque {
    pub inline fn release(self: *Sampler) void {
        wgpuSamplerRelease(self);
    }
};

pub const BindGroup = opaque {
    pub inline fn release(self: *BindGroup) void {
        wgpuBindGroupRelease(self);
    }
};

pub const BindGroupLayout = opaque {
    pub inline fn release(self: *BindGroupLayout) void {
        wgpuBindGroupLayoutRelease(self);
    }
};

pub const PipelineLayout = opaque {
    pub inline fn release(self: *PipelineLayout) void {
        wgpuPipelineLayoutRelease(self);
    }
};

pub const ShaderModule = opaque {
    pub inline fn release(self: *ShaderModule) void {
        wgpuShaderModuleRelease(self);
    }
};

pub const RenderPipeline = opaque {
    pub inline fn release(self: *RenderPipeline) void {
        wgpuRenderPipelineRelease(self);
    }
};

pub const CommandBuffer = opaque {
    pub inline fn release(self: *CommandBuffer) void {
        wgpuCommandBufferRelease(self);
    }
};

pub const CommandEncoder = opaque {
    pub inline fn beginRenderPass(self: *CommandEncoder, descriptor: *const RenderPassDescriptor) ?*RenderPassEncoder {
        return wgpuCommandEncoderBeginRenderPass(self, descriptor);
    }
    pub inline fn finish(self: *CommandEncoder, descriptor: ?*const CommandBufferDescriptor) ?*CommandBuffer {
        return wgpuCommandEncoderFinish(self, descriptor);
    }
    pub inline fn release(self: *CommandEncoder) void {
        wgpuCommandEncoderRelease(self);
    }
};

pub const RenderPassEncoder = opaque {
    pub inline fn setPipeline(self: *RenderPassEncoder, pipeline: *RenderPipeline) void {
        wgpuRenderPassEncoderSetPipeline(self, pipeline);
    }
    pub inline fn setVertexBuffer(self: *RenderPassEncoder, slot: u32, buffer: *Buffer, offset: u64, size: u64) void {
        wgpuRenderPassEncoderSetVertexBuffer(self, slot, buffer, offset, size);
    }
    pub inline fn setIndexBuffer(self: *RenderPassEncoder, buffer: *Buffer, format: IndexFormat, offset: u64, size: u64) void {
        wgpuRenderPassEncoderSetIndexBuffer(self, buffer, format, offset, size);
    }
    pub inline fn setBindGroup(self: *RenderPassEncoder, group_index: u32, group: *BindGroup, dynamic_offset_count: usize, dynamic_offsets: ?[*]const u32) void {
        wgpuRenderPassEncoderSetBindGroup(self, group_index, group, dynamic_offset_count, dynamic_offsets);
    }
    pub inline fn drawIndexed(self: *RenderPassEncoder, index_count: u32, instance_count: u32, first_index: u32, base_vertex: i32, first_instance: u32) void {
        wgpuRenderPassEncoderDrawIndexed(self, index_count, instance_count, first_index, base_vertex, first_instance);
    }
    pub inline fn end(self: *RenderPassEncoder) void {
        wgpuRenderPassEncoderEnd(self);
    }
    pub inline fn release(self: *RenderPassEncoder) void {
        wgpuRenderPassEncoderRelease(self);
    }
};

// ── C entry points (resolved by emcc from the emdawnwebgpu port) ────────

extern "c" fn wgpuCreateInstance(descriptor: ?*const InstanceDescriptor) ?*Instance;
extern "c" fn wgpuInstanceCreateSurface(instance: *Instance, descriptor: *const SurfaceDescriptor) ?*Surface;
extern "c" fn wgpuInstanceRequestAdapter(instance: *Instance, options: ?*const RequestAdapterOptions, callback_info: RequestAdapterCallbackInfo) Future;
extern "c" fn wgpuInstanceRelease(instance: *Instance) void;
extern "c" fn wgpuAdapterHasFeature(adapter: *Adapter, feature: FeatureName) WGPUBool;
extern "c" fn wgpuAdapterRequestDevice(adapter: *Adapter, descriptor: ?*const DeviceDescriptor, callback_info: RequestDeviceCallbackInfo) Future;
extern "c" fn wgpuAdapterRelease(adapter: *Adapter) void;
extern "c" fn wgpuSurfaceConfigure(surface: *Surface, config: *const SurfaceConfiguration) void;
extern "c" fn wgpuSurfaceGetCurrentTexture(surface: *Surface, surface_texture: *SurfaceTexture) void;
extern "c" fn wgpuSurfaceRelease(surface: *Surface) void;
extern "c" fn wgpuDeviceGetQueue(device: *Device) ?*Queue;
extern "c" fn wgpuDeviceCreateTexture(device: *Device, descriptor: *const TextureDescriptor) ?*Texture;
extern "c" fn wgpuDeviceCreateBuffer(device: *Device, descriptor: *const BufferDescriptor) ?*Buffer;
extern "c" fn wgpuDeviceCreateShaderModule(device: *Device, descriptor: *const ShaderModuleDescriptor) ?*ShaderModule;
extern "c" fn wgpuDeviceCreateRenderPipeline(device: *Device, descriptor: *const RenderPipelineDescriptor) ?*RenderPipeline;
extern "c" fn wgpuDeviceCreateBindGroupLayout(device: *Device, descriptor: *const BindGroupLayoutDescriptor) ?*BindGroupLayout;
extern "c" fn wgpuDeviceCreateBindGroup(device: *Device, descriptor: *const BindGroupDescriptor) ?*BindGroup;
extern "c" fn wgpuDeviceCreatePipelineLayout(device: *Device, descriptor: *const PipelineLayoutDescriptor) ?*PipelineLayout;
extern "c" fn wgpuDeviceCreateSampler(device: *Device, descriptor: ?*const SamplerDescriptor) ?*Sampler;
extern "c" fn wgpuDeviceCreateCommandEncoder(device: *Device, descriptor: ?*const CommandEncoderDescriptor) ?*CommandEncoder;
extern "c" fn wgpuDeviceRelease(device: *Device) void;
extern "c" fn wgpuQueueSubmit(queue: *Queue, command_count: usize, commands: [*]const *const CommandBuffer) void;
extern "c" fn wgpuQueueWriteBuffer(queue: *Queue, buffer: *Buffer, buffer_offset: u64, data: *const anyopaque, size: usize) void;
extern "c" fn wgpuQueueWriteTexture(queue: *Queue, destination: *const TexelCopyTextureInfo, data: *const anyopaque, data_size: usize, data_layout: *const TexelCopyBufferLayout, write_size: *const Extent3D) void;
extern "c" fn wgpuQueueRelease(queue: *Queue) void;
extern "c" fn wgpuTextureCreateView(texture: *Texture, descriptor: ?*const TextureViewDescriptor) ?*TextureView;
extern "c" fn wgpuTextureRelease(texture: *Texture) void;
extern "c" fn wgpuTextureViewRelease(view: *TextureView) void;
extern "c" fn wgpuBufferRelease(buffer: *Buffer) void;
extern "c" fn wgpuSamplerRelease(sampler: *Sampler) void;
extern "c" fn wgpuBindGroupRelease(group: *BindGroup) void;
extern "c" fn wgpuBindGroupLayoutRelease(layout: *BindGroupLayout) void;
extern "c" fn wgpuPipelineLayoutRelease(layout: *PipelineLayout) void;
extern "c" fn wgpuShaderModuleRelease(module: *ShaderModule) void;
extern "c" fn wgpuRenderPipelineRelease(pipeline: *RenderPipeline) void;
extern "c" fn wgpuCommandBufferRelease(buffer: *CommandBuffer) void;
extern "c" fn wgpuCommandEncoderBeginRenderPass(encoder: *CommandEncoder, descriptor: *const RenderPassDescriptor) ?*RenderPassEncoder;
extern "c" fn wgpuCommandEncoderFinish(encoder: *CommandEncoder, descriptor: ?*const CommandBufferDescriptor) ?*CommandBuffer;
extern "c" fn wgpuCommandEncoderRelease(encoder: *CommandEncoder) void;
extern "c" fn wgpuRenderPassEncoderSetPipeline(pass: *RenderPassEncoder, pipeline: *RenderPipeline) void;
extern "c" fn wgpuRenderPassEncoderSetVertexBuffer(pass: *RenderPassEncoder, slot: u32, buffer: ?*Buffer, offset: u64, size: u64) void;
extern "c" fn wgpuRenderPassEncoderSetIndexBuffer(pass: *RenderPassEncoder, buffer: *Buffer, format: IndexFormat, offset: u64, size: u64) void;
extern "c" fn wgpuRenderPassEncoderSetBindGroup(pass: *RenderPassEncoder, group_index: u32, group: ?*BindGroup, dynamic_offset_count: usize, dynamic_offsets: ?[*]const u32) void;
extern "c" fn wgpuRenderPassEncoderDrawIndexed(pass: *RenderPassEncoder, index_count: u32, instance_count: u32, first_index: u32, base_vertex: i32, first_instance: u32) void;
extern "c" fn wgpuRenderPassEncoderEnd(pass: *RenderPassEncoder) void;
extern "c" fn wgpuRenderPassEncoderRelease(pass: *RenderPassEncoder) void;
