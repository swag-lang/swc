#global internal

using Core

const AlphaShaderHeader = "#version 450\n#extension GL_EXT_shader_explicit_arithmetic_types_int64 : require\n#extension GL_EXT_shader_atomic_int64 : require\n"
const AlphaLayerSource  = #include("shaders/alphalayers.glsl")

// The fixed storage keeps two exact layers, with accumulated color and optical depth for the tail.
struct AlphaResources
{
    layers:       GraphResource
    weights:      GraphResource
    opticalDepth: GraphResource
}

impl AlphaResources
{
    const BytesPerPixel = 16_u64

    func supports(features: DeviceFeatures, width, height: u32)->bool
    {
        // Cap the exact layers of a view at 32 MiB, even on devices with larger storage descriptors.
        let budget = Math.min(features.maxStorageBufferBytes, 32_u64 * 1024 * 1024)
        return features.fragmentInt64Atomics and features.compute and features.maxColorImages >= 2 and
               features.r16FloatBlend and cast(u64, width) * height <= budget / BytesPerPixel
    }

    func declare(graph: *RenderGraph, width, height: u32)->AlphaResources
    {
        let bytes = cast(u64, width) * height * BytesPerPixel
        let layers = graph.createBuffer("alpha layers", {size: bytes, usage: .Storage})
        let weights = graph.createTexture("alpha tail weights", {width, height, format: .Rgba16Float, renderable: true, mipmaps: false})
        let opticalDepth = graph.createTexture("alpha tail optical depth", {width, height, format: .R16Float, renderable: true, mipmaps: false})
        return {layers, weights, opticalDepth}
    }
}

struct AlphaClearConstants
{
    layers: u32
    pixels: u32
}

struct AlphaClearPass
{
    pipeline: PipelineHandle
    layers:   GraphResource
    pixels:   u32
}

impl IRenderPass for AlphaClearPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.setPipeline(.pipeline)
        commands.setPushConstants(AlphaClearConstants{graph.bufferDescriptor(.layers).index, .pixels})
        commands.dispatch((.pixels + 63) / 64)
    }
}

struct AlphaResolveConstants
{
    layers:       u32
    weights:      u32
    opticalDepth: u32
    sampler:      u32
    width:        u32
}

struct AlphaResolvePass
{
    pipeline: PipelineHandle
    sampler:  Descriptor
    capture:  AlphaResources
    target:   GraphResource
    width:    u32
}

impl IRenderPass for AlphaResolvePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let layers = graph.bufferDescriptor(.capture.layers)
        let weights = graph.textureDescriptor(.capture.weights)
        let opticalDepth = graph.textureDescriptor(.capture.opticalDepth)
        commands.resumePass(graph.target(.target))
        commands.setPipeline(.pipeline)
        commands.setPushConstants(AlphaResolveConstants{layers.index, weights.index, opticalDepth.index, .sampler.index, .width})
        commands.draw(3)
        commands.endPass()
    }
}
