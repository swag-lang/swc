#global internal

using Core, Core.Math

// Shutter reconstruction after anti-aliasing and upscaling. Only the tile bounds and
// reconstructed color are transient. The renderer already owns the depth and motion.
#[Swag.NoCopy]
struct MotionBlur
{
    boundsPipeline:  PipelineHandle
    resolvePipeline: PipelineHandle
    bounds:          ScreenDispatch
    resolve:         ScreenDispatch
}

impl MotionBlur
{
    private const Body        = #run shaderText(#include("shaders/motionblur.comp"))
    private const Shader      = #run swagFile("motionblur.swg", #include("shaders/motionblur.swg"))
    private const BoundsSwag  = #run kept(swagStage("boundMotion", [SwagCommon, SwagScreenSpace, Shader]))
    private const ResolveSwag = #run kept(swagStage("resolveMotion", [SwagCommon, SwagScreenSpace, Shader]))
    private const BoundsGlsl  = #run kept(ScreenSpaceLighting.source(Body, "#define MOTION_BOUNDS\n"))
    private const ResolveGlsl = #run kept(ScreenSpaceLighting.source(Body, "#define MOTION_RESOLVE\n"))

    const BoundsShaders  = ShaderSources{glslCompute: BoundsGlsl, swagCompute: BoundsSwag, name: "motionblur.bounds.comp"}
    const ResolveShaders = ShaderSources{glslCompute: ResolveGlsl, swagCompute: ResolveSwag, name: "motionblur.resolve.comp"}

    func requested(settings: MotionBlurSettings, features: DeviceFeatures)->bool
    {
        return settings.enabled and
               Math.isFinite(settings.shutterAngle) and
               settings.shutterAngle > 0 and
               ScreenSpaceLighting.supports(features)
    }

    // Only the views that request shutter blur prepare its pipelines.
    mtd prepare(device: IDevice, interactive: maybe *VulkanDevice)->bool fail
    {
        if not .boundsPipeline.isValid()
        {
            .boundsPipeline = try prepareStage(device, interactive, BoundsShaders)
        }

        if not .resolvePipeline.isValid()
        {
            .resolvePipeline = try prepareStage(device, interactive, ResolveShaders)
        }

        return .boundsPipeline.isValid() and .resolvePipeline.isValid()
    }

    private func prepareStage(device: IDevice, interactive: maybe *VulkanDevice, shaders: ShaderSources)->PipelineHandle fail
    {
        let desc = ComputePipelineDesc{shaders: shaders, pushConstantBytes: ScreenDispatch.PushConstantBytes}
        return interactive ? interactive.adoptCompute(desc) : try device.createComputePipeline(desc)
    }

    mtd release(device: IDevice)
    {
        if .boundsPipeline.isValid()
        {
            device.destroyPipeline(.boundsPipeline)
            .boundsPipeline = {}
        }

        if .resolvePipeline.isValid()
        {
            device.destroyPipeline(.resolvePipeline)
            .resolvePipeline = {}
        }
    }

    mtd declare(graph: *RenderGraph, color, gbuffer, cut: GraphResource, frame: *const CameraFrame, shutterAngle: f32, view, sampler: u32, recorders: *Array!{IRenderPass})->GraphResource
        where recorders keeps me
        where ends graph
        where ends recorders
    {
        alias Push = Shading.MotionBlurPush
        let width     = frame.outputWidth
        let height    = frame.outputHeight
        let jitter    = frame.antiAliasing or frame.temporalUpscaling ? frame.jitter * 0.5 : Vector2{}
        let constants = Push{
            size: [cast(s32, width), cast(s32, height), cast(s32, frame.width), cast(s32, frame.height)],
            mapping: [1.0 / cast(f32, width), 1.0 / cast(f32, height), jitter.x, jitter.y],
            halfShutter: Math.min(shutterAngle, 360) / 720,
            view: view, linearSampler: sampler}

        // A workgroup covers a 16 by 16 output tile, four pixels per lane.
        let tiles = graph.createTexture("motion blur tile bounds", {width: (width + 15) / 16, height: (height + 15) / 16,
                                                                    format: .Rgba16Float, mipmaps: false, storage: true})
        .bounds = ScreenDispatch.of(.boundsPipeline, constants, (width + 1) / 2, (height + 1) / 2)
        .bounds.bind(#offsetof(Push.depth), gbuffer, .Depth)
        .bounds.bind(#offsetof(Push.motion), gbuffer, .Color, 1)
        .bounds.bind(#offsetof(Push.tiles), tiles, .Storage)
        let bounds = graph.addPass("motion blur bounds", .Compute)
        graph.read(bounds, gbuffer)
        graph.use(bounds, gbuffer, .DepthRead)
        if cut.isValid()
        {
            .bounds.bind(#offsetof(Push.cut), cut, .Texture)
            graph.read(bounds, cut)
        }

        graph.write(bounds, tiles)
        recorders.add(ref .bounds)

        let result = graph.createTexture("motion blurred scene", {width: width, height: height, format: .Rgba16Float,
                                                                  mipmaps: false, storage: true})
        .resolve = ScreenDispatch.of(.resolvePipeline, constants, width, height)
        .resolve.bind(#offsetof(Push.color), color, .Texture)
        .resolve.bind(#offsetof(Push.depth), gbuffer, .Depth)
        .resolve.bind(#offsetof(Push.motion), gbuffer, .Color, 1)
        .resolve.bind(#offsetof(Push.tiles), tiles, .Texture)
        .resolve.bind(#offsetof(Push.destination), result, .Storage)
        let resolve = graph.addPass("motion blur reconstruction", .Compute)
        graph.read(resolve, color)
        graph.read(resolve, gbuffer)
        graph.use(resolve, gbuffer, .DepthRead)
        graph.read(resolve, tiles)
        graph.write(resolve, result)
        recorders.add(ref .resolve)
        return result
    }
}
