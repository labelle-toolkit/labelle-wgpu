//! Compile-time ABI check of `src/web/wgpu.zig` against emdawnwebgpu's
//! `webgpu.h` (`zig build web-abi-check -Dtarget=wasm32-emscripten`, needs an
//! activated EMSDK whose cache holds the port, i.e. one emcc link with
//! `--use-port=emdawnwebgpu` done). `c` is the translated header. Every struct
//! the binding declares is compared field by field (count, offsets, size) and
//! every enum value / flag the backend uses against the C constant.
const std = @import("std");
const c = @import("c");
const w = @import("wgpu");

fn expectSameLayout(comptime Z: type, comptime C: type) void {
    const zi = @typeInfo(Z).@"struct";
    const ci = @typeInfo(C).@"struct";
    if (zi.field_names.len != ci.field_names.len)
        @compileError(@typeName(Z) ++ ": field count differs from " ++ @typeName(C));
    for (zi.field_names, ci.field_names) |zn, cn| {
        if (@offsetOf(Z, zn) != @offsetOf(C, cn))
            @compileError(@typeName(Z) ++ "." ++ zn ++ " offset differs from " ++ @typeName(C) ++ "." ++ cn);
    }
    if (@sizeOf(Z) != @sizeOf(C)) @compileError(@typeName(Z) ++ ": size differs from " ++ @typeName(C));
}

fn expectValue(comptime z: anytype, comptime cv: anytype, comptime what: []const u8) void {
    const zv: u64 = switch (@typeInfo(@TypeOf(z))) {
        .@"enum" => @backingInt(z),
        else => z,
    };
    if (zv != cv) @compileError(what ++ " value differs from webgpu.h");
}

comptime {
    @setEvalBranchQuota(100_000);
    const pairs = .{
        .{ w.StringView, c.WGPUStringView },
        .{ w.ChainedStruct, c.WGPUChainedStruct },
        .{ w.Color, c.WGPUColor },
        .{ w.Extent3D, c.WGPUExtent3D },
        .{ w.Origin3D, c.WGPUOrigin3D },
        .{ w.BlendComponent, c.WGPUBlendComponent },
        .{ w.BlendState, c.WGPUBlendState },
        .{ w.ColorTargetState, c.WGPUColorTargetState },
        .{ w.VertexAttribute, c.WGPUVertexAttribute },
        .{ w.VertexBufferLayout, c.WGPUVertexBufferLayout },
        .{ w.VertexState, c.WGPUVertexState },
        .{ w.FragmentState, c.WGPUFragmentState },
        .{ w.PrimitiveState, c.WGPUPrimitiveState },
        .{ w.MultisampleState, c.WGPUMultisampleState },
        .{ w.RenderPipelineDescriptor, c.WGPURenderPipelineDescriptor },
        .{ w.BufferDescriptor, c.WGPUBufferDescriptor },
        .{ w.TextureDescriptor, c.WGPUTextureDescriptor },
        .{ w.TextureViewDescriptor, c.WGPUTextureViewDescriptor },
        .{ w.SamplerDescriptor, c.WGPUSamplerDescriptor },
        .{ w.BufferBindingLayout, c.WGPUBufferBindingLayout },
        .{ w.SamplerBindingLayout, c.WGPUSamplerBindingLayout },
        .{ w.TextureBindingLayout, c.WGPUTextureBindingLayout },
        .{ w.StorageTextureBindingLayout, c.WGPUStorageTextureBindingLayout },
        .{ w.BindGroupLayoutEntry, c.WGPUBindGroupLayoutEntry },
        .{ w.BindGroupLayoutDescriptor, c.WGPUBindGroupLayoutDescriptor },
        .{ w.BindGroupEntry, c.WGPUBindGroupEntry },
        .{ w.BindGroupDescriptor, c.WGPUBindGroupDescriptor },
        .{ w.PipelineLayoutDescriptor, c.WGPUPipelineLayoutDescriptor },
        .{ w.ShaderModuleDescriptor, c.WGPUShaderModuleDescriptor },
        .{ w.ShaderSourceWGSL, c.WGPUShaderSourceWGSL },
        .{ w.SurfaceDescriptor, c.WGPUSurfaceDescriptor },
        .{ w.EmscriptenSurfaceSourceCanvasHTMLSelector, c.WGPUEmscriptenSurfaceSourceCanvasHTMLSelector },
        .{ w.SurfaceConfiguration, c.WGPUSurfaceConfiguration },
        .{ w.SurfaceTexture, c.WGPUSurfaceTexture },
        .{ w.ColorAttachment, c.WGPURenderPassColorAttachment },
        .{ w.RenderPassDescriptor, c.WGPURenderPassDescriptor },
        .{ w.CommandEncoderDescriptor, c.WGPUCommandEncoderDescriptor },
        .{ w.CommandBufferDescriptor, c.WGPUCommandBufferDescriptor },
        .{ w.TexelCopyTextureInfo, c.WGPUTexelCopyTextureInfo },
        .{ w.TexelCopyBufferLayout, c.WGPUTexelCopyBufferLayout },
        .{ w.RequestAdapterOptions, c.WGPURequestAdapterOptions },
        .{ w.Future, c.WGPUFuture },
        .{ w.RequestAdapterCallbackInfo, c.WGPURequestAdapterCallbackInfo },
        .{ w.RequestDeviceCallbackInfo, c.WGPURequestDeviceCallbackInfo },
        .{ w.DeviceLostCallbackInfo, c.WGPUDeviceLostCallbackInfo },
        .{ w.UncapturedErrorCallbackInfo, c.WGPUUncapturedErrorCallbackInfo },
        .{ w.QueueDescriptor, c.WGPUQueueDescriptor },
        .{ w.DeviceDescriptor, c.WGPUDeviceDescriptor },
    };
    for (pairs) |p| expectSameLayout(p[0], p[1]);

    const values = .{
        .{ w.SType.shader_source_wgsl, c.WGPUSType_ShaderSourceWGSL, "SType.ShaderSourceWGSL" },
        .{ w.SType.emscripten_surface_source_canvas_html_selector, c.WGPUSType_EmscriptenSurfaceSourceCanvasHTMLSelector, "SType.EmscriptenSurfaceSourceCanvasHTMLSelector" },
        .{ w.FeatureName.texture_compression_astc, c.WGPUFeatureName_TextureCompressionASTC, "FeatureName.TextureCompressionASTC" },
        .{ w.TextureFormat.rgba8_unorm, c.WGPUTextureFormat_RGBA8Unorm, "TextureFormat.RGBA8Unorm" },
        .{ w.TextureFormat.bgra8_unorm, c.WGPUTextureFormat_BGRA8Unorm, "TextureFormat.BGRA8Unorm" },
        .{ w.TextureFormat.astc4x4_unorm, c.WGPUTextureFormat_ASTC4x4Unorm, "TextureFormat.ASTC4x4Unorm" },
        .{ w.TextureFormat.astc5x4_unorm, c.WGPUTextureFormat_ASTC5x4Unorm, "TextureFormat.ASTC5x4Unorm" },
        .{ w.TextureFormat.astc5x5_unorm, c.WGPUTextureFormat_ASTC5x5Unorm, "TextureFormat.ASTC5x5Unorm" },
        .{ w.TextureFormat.astc6x5_unorm, c.WGPUTextureFormat_ASTC6x5Unorm, "TextureFormat.ASTC6x5Unorm" },
        .{ w.TextureFormat.astc6x6_unorm, c.WGPUTextureFormat_ASTC6x6Unorm, "TextureFormat.ASTC6x6Unorm" },
        .{ w.TextureFormat.astc8x5_unorm, c.WGPUTextureFormat_ASTC8x5Unorm, "TextureFormat.ASTC8x5Unorm" },
        .{ w.TextureFormat.astc8x6_unorm, c.WGPUTextureFormat_ASTC8x6Unorm, "TextureFormat.ASTC8x6Unorm" },
        .{ w.TextureFormat.astc8x8_unorm, c.WGPUTextureFormat_ASTC8x8Unorm, "TextureFormat.ASTC8x8Unorm" },
        .{ w.TextureFormat.astc10x5_unorm, c.WGPUTextureFormat_ASTC10x5Unorm, "TextureFormat.ASTC10x5Unorm" },
        .{ w.TextureFormat.astc10x6_unorm, c.WGPUTextureFormat_ASTC10x6Unorm, "TextureFormat.ASTC10x6Unorm" },
        .{ w.TextureFormat.astc10x8_unorm, c.WGPUTextureFormat_ASTC10x8Unorm, "TextureFormat.ASTC10x8Unorm" },
        .{ w.TextureFormat.astc10x10_unorm, c.WGPUTextureFormat_ASTC10x10Unorm, "TextureFormat.ASTC10x10Unorm" },
        .{ w.TextureFormat.astc12x10_unorm, c.WGPUTextureFormat_ASTC12x10Unorm, "TextureFormat.ASTC12x10Unorm" },
        .{ w.TextureFormat.astc12x12_unorm, c.WGPUTextureFormat_ASTC12x12Unorm, "TextureFormat.ASTC12x12Unorm" },
        .{ w.VertexFormat.float32x2, c.WGPUVertexFormat_Float32x2, "VertexFormat.Float32x2" },
        .{ w.VertexFormat.uint32, c.WGPUVertexFormat_Uint32, "VertexFormat.Uint32" },
        .{ w.VertexStepMode.vertex, c.WGPUVertexStepMode_Vertex, "VertexStepMode.Vertex" },
        .{ w.BlendFactor.one, c.WGPUBlendFactor_One, "BlendFactor.One" },
        .{ w.BlendFactor.src_alpha, c.WGPUBlendFactor_SrcAlpha, "BlendFactor.SrcAlpha" },
        .{ w.BlendFactor.one_minus_src_alpha, c.WGPUBlendFactor_OneMinusSrcAlpha, "BlendFactor.OneMinusSrcAlpha" },
        .{ w.BlendOperation.add, c.WGPUBlendOperation_Add, "BlendOperation.Add" },
        .{ w.LoadOp.clear, c.WGPULoadOp_Clear, "LoadOp.Clear" },
        .{ w.StoreOp.store, c.WGPUStoreOp_Store, "StoreOp.Store" },
        .{ w.StoreOp.discard, c.WGPUStoreOp_Discard, "StoreOp.Discard" },
        .{ w.IndexFormat.uint32, c.WGPUIndexFormat_Uint32, "IndexFormat.Uint32" },
        .{ w.PresentMode.fifo, c.WGPUPresentMode_Fifo, "PresentMode.Fifo" },
        .{ w.PresentMode.immediate, c.WGPUPresentMode_Immediate, "PresentMode.Immediate" },
        .{ w.PresentMode.mailbox, c.WGPUPresentMode_Mailbox, "PresentMode.Mailbox" },
        .{ w.CompositeAlphaMode.auto, c.WGPUCompositeAlphaMode_Auto, "CompositeAlphaMode.Auto" },
        .{ w.AddressMode.clamp_to_edge, c.WGPUAddressMode_ClampToEdge, "AddressMode.ClampToEdge" },
        .{ w.FilterMode.nearest, c.WGPUFilterMode_Nearest, "FilterMode.Nearest" },
        .{ w.MipmapFilterMode.nearest, c.WGPUMipmapFilterMode_Nearest, "MipmapFilterMode.Nearest" },
        .{ w.TextureSampleType.float, c.WGPUTextureSampleType_Float, "TextureSampleType.Float" },
        .{ w.TextureViewDimension.@"2d", c.WGPUTextureViewDimension_2D, "TextureViewDimension.2D" },
        .{ w.TextureDimension.@"2d", c.WGPUTextureDimension_2D, "TextureDimension.2D" },
        .{ w.TextureAspect.all, c.WGPUTextureAspect_All, "TextureAspect.All" },
        .{ w.SamplerBindingType.filtering, c.WGPUSamplerBindingType_Filtering, "SamplerBindingType.Filtering" },
        .{ w.PrimitiveTopology.triangle_list, c.WGPUPrimitiveTopology_TriangleList, "PrimitiveTopology.TriangleList" },
        .{ w.FrontFace.ccw, c.WGPUFrontFace_CCW, "FrontFace.CCW" },
        .{ w.CullMode.none, c.WGPUCullMode_None, "CullMode.None" },
        .{ w.CallbackMode.allow_spontaneous, c.WGPUCallbackMode_AllowSpontaneous, "CallbackMode.AllowSpontaneous" },
        .{ w.RequestAdapterStatus.success, c.WGPURequestAdapterStatus_Success, "RequestAdapterStatus.Success" },
        .{ w.RequestDeviceStatus.success, c.WGPURequestDeviceStatus_Success, "RequestDeviceStatus.Success" },
        .{ w.DeviceLostReason.destroyed, c.WGPUDeviceLostReason_Destroyed, "DeviceLostReason.Destroyed" },
        .{ w.DeviceLostReason.callback_cancelled, c.WGPUDeviceLostReason_CallbackCancelled, "DeviceLostReason.CallbackCancelled" },
        .{ w.FeatureLevel.core, c.WGPUFeatureLevel_Core, "FeatureLevel.Core" },
        .{ w.BufferUsages.copy_dst, c.WGPUBufferUsage_CopyDst, "BufferUsage.CopyDst" },
        .{ w.BufferUsages.index, c.WGPUBufferUsage_Index, "BufferUsage.Index" },
        .{ w.BufferUsages.vertex, c.WGPUBufferUsage_Vertex, "BufferUsage.Vertex" },
        .{ w.TextureUsages.copy_dst, c.WGPUTextureUsage_CopyDst, "TextureUsage.CopyDst" },
        .{ w.TextureUsages.texture_binding, c.WGPUTextureUsage_TextureBinding, "TextureUsage.TextureBinding" },
        .{ w.TextureUsages.render_attachment, c.WGPUTextureUsage_RenderAttachment, "TextureUsage.RenderAttachment" },
        .{ w.ShaderStages.fragment, c.WGPUShaderStage_Fragment, "ShaderStage.Fragment" },
        .{ w.ColorWriteMasks.all, c.WGPUColorWriteMask_All, "ColorWriteMask.All" },
    };
    for (values) |v| expectValue(v[0], v[1], v[2]);
}
