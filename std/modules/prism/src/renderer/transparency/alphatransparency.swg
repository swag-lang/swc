#global internal

using Core, Core.Math

const AlphaShaderHeader = "#version 450\n#extension GL_EXT_shader_explicit_arithmetic_types_int64 : require\n#extension GL_EXT_shader_atomic_int64 : require\n"
const AlphaLayerSource  = #run shaderText(#include("shaders/alphalayers.glsl"))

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
        return features.fragmentInt64Atomics and
               features.compute and
               features.maxColorImages >= 2 and
               features.r16FloatBlend and
               cast(u64, width) * height <= budget / BytesPerPixel
    }

    // Keep the numerator and denominator in full precision through blending.
    func weightFormat(features: DeviceFeatures)->TextureFormat
        => features.rgba32FloatBlend ? .Rgba32Float : .Rgba16Float

    func declare(graph: *RenderGraph, width, height: u32, features: DeviceFeatures)->AlphaResources
        where ends graph
    {
        let bytes        = cast(u64, width) * height * BytesPerPixel
        let layers       = graph.createBuffer("alpha layers", {size: bytes, usage: .Storage})
        let weights      = graph.createTexture("alpha tail weights", {width, height, format: weightFormat(features), renderable: true, mipmaps: false})
        let opticalDepth = graph.createTexture("alpha tail optical depth", {width, height, format: .R16Float, renderable: true, mipmaps: false})
        return {layers, weights, opticalDepth}
    }
}

struct AlphaClearPass
{
    pipeline: PipelineHandle
    layers:   GraphResource
    width:    u32
    region:   TransmissionRegion
}

impl IRenderPass for AlphaClearPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.setPipeline(.pipeline)
        commands.setPushConstants(Shading.AlphaClearPush{graph.bufferDescriptor(.layers).index, .width, .region.left, .region.top, .region.right, .region.bottom})
        commands.dispatch((.region.right - .region.left + 31) / 32, (.region.bottom - .region.top + 1) / 2)
    }
}

struct AlphaResolvePass
{
    pipeline:      PipelineHandle
    sampler:       Descriptor
    capture:       AlphaResources
    target:        GraphResource
    region:        TransmissionRegion
    width, height: u32

    // The push constants of the GLSL: the four descriptor indices of [[Shading.AlphaResolvePush]] occupy `inputs`.
    const ShaderLayout = """

        PRISM_PUSH_CONSTANTS { uvec4 inputs; uvec4 region; uvec2 size; };

        """
}

impl IRenderPass for AlphaResolvePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let layers       = graph.bufferDescriptor(.capture.layers)
        let weights      = graph.textureDescriptor(.capture.weights)
        let opticalDepth = graph.textureDescriptor(.capture.opticalDepth)
        commands.resumePass(graph.target(.target))
        commands.setPipeline(.pipeline)
        commands.setPushConstants(Shading.AlphaResolvePush{layers.index, weights.index, opticalDepth.index, .sampler.index, .region.lanes(), [.width, .height]})
        commands.draw(6)
        commands.endPass()
    }
}

impl Renderer
{
    // Both draw groups write the same layers. Unknown bounds use the full view, and large
    // groups skip projection so clustering many draws does not add another full CPU walk.
    mtd const alphaCaptureRegion(stage: *const TransparentPass, frame: *const CameraFrame)->TransmissionRegion
    {
        let full = TransmissionRegion.full(frame.width, frame.height)
        if stage.gpuParticles.isValid() or stage.keys.count + stage.unclipped.count > 64
        {
            return full
        }

        var low  = Vector2{1, 1}
        var high = Vector2{-1, -1}
        for group in [stage.keys, stage.unclipped]
        {
            for key in group
            {
                let index = key & DrawIndexMask
                let item  = .drawItems[index]
                let state = .drawPipelines[index]
                let box   = state.level == NoLevel ? .primitives[item.primitive].drawBounds : .meshLevels[state.level].drawBounds
                if box.isEmpty() or .pipelines.key(state.shading).has(ShaderKey.DeformedBit)
                {
                    return full
                }

                let bounds = OccludedDrawBounds.of(box, stage.world.transforms[item.instance], frame.viewProjection)
                if bounds.nearest <= 0
                {
                    return full
                }

                low  = {Math.min(low.x, bounds.low.x), Math.min(low.y, bounds.low.y)}
                high = {Math.max(high.x, bounds.high.x), Math.max(high.y, bounds.high.y)}
            }
        }

        let region = TransmissionRegion.projected(low, high, frame.width, frame.height)
        if not stage.particles.keys.count
        {
            return region.isEmpty() ? full : region
        }

        let sprites = stage.particles.region
        if region.isEmpty()
        {
            return sprites.isEmpty() ? full : sprites
        }

        if sprites.isEmpty()
        {
            return full
        }

        return {left: Math.min(region.left, sprites.left), top: Math.min(region.top, sprites.top),
                right: Math.max(region.right, sprites.right), bottom: Math.max(region.bottom, sprites.bottom)}
    }
}
