#global internal

using Core, Core.Math

enum DepthOfFieldStage
{
    Prefilter
    Gather
    Compose
}

// Depth of field after temporal reconstruction. The layers and their tile bounds are frame-local.
#[Swag.NoCopy]
struct DepthOfField
{
    prefilterPipelines: [2] PipelineHandle
    gatherPipeline:     PipelineHandle
    composePipeline:    PipelineHandle
    prefilter:          ScreenDispatch
    gather:             ScreenDispatch
    compose:            ScreenDispatch
}

impl DepthOfField
{
    private const Body                      = #run shaderText(#include("shaders/depthoffield.comp"))
    private const Shader                    = #run swagFile("depthoffield.swg", #include("shaders/depthoffield.swg"))
    private const PrefilterSwag             = #run kept(swagStage("prepareDefocus", [SwagCommon, Shader], [0_u64]))
    private const PrefilterMultisampledSwag = #run kept(swagStage("prepareDefocus", [SwagCommon, Shader], [1_u64]))
    private const GatherSwag                = #run kept(swagStage("gatherDefocus", [SwagCommon, Shader]))
    private const ComposeSwag               = #run kept(swagStage("composeDefocus", [SwagCommon, Shader]))
    private const PrefilterGlsl             = #run kept(ScreenSpaceLighting.source(Body, "#define DOF_PREFILTER\n"))
    private const PrefilterMultisampledGlsl = #run kept(ScreenSpaceLighting.source(Body, "#define DOF_PREFILTER\n#define DOF_MSAA\n"))
    private const GatherGlsl                = #run kept(ScreenSpaceLighting.source(Body, "#define DOF_GATHER\n"))
    private const ComposeGlsl               = #run kept(ScreenSpaceLighting.source(Body, "#define DOF_COMPOSE\n"))

    // One optical radius for each unit of (1 - focus / object depth), in half-resolution pixels.
    func optics(settings: DepthOfFieldSettings, projection: Matrix4x4, outputHeight: u32)->Shading.F32x4
    {
        const SensorHeight = 0.024_f64     // Meters, the height of a full-frame sensor.
        let focal = SensorHeight * cast(f64, projection.m[1, 1]) * 0.5
        let focus = cast(f64, settings.focusDistance)
        if not settings.enabled or
           not Math.isFinite(settings.aperture) or
           settings.aperture <= 0 or
           not Math.isFinite(focus) or
           focus <= focal
        {
            return [0, 0, 0, 0]
        }

        // Thin-lens circle of confusion in sensor meters, converted from diameter to a radius
        // in half-resolution pixels. The shader clamps the radius before gathering the aperture.
        let scale            = focal * focal * cast(f64, outputHeight) / (4 * SensorHeight * cast(f64, settings.aperture) * (focus - focal))
        let radiusAtInfinity = Math.min(scale, 1e6)
        let depthScale       = Math.min(radiusAtInfinity * focus, 1e30)
        return [cast(f32, radiusAtInfinity), cast(f32, depthScale), projection.m[2, 2], projection.m[3, 2]]
    }

    func supports(features: DeviceFeatures, samples: u32)->bool
    {
        return features.compute and
               features.storageTextures and
               features.sampledDepth and
               features.maxBindlessTextures >= 16 and
               features.maxBindlessStorageTextures >= 16 and
               (samples == 1 or (features.sampledDepthSamples & samples) != 0)
    }

    func shaders(stage: DepthOfFieldStage, multisampled: bool = false)->ShaderSources
    {
        switch stage
        {
        case .Prefilter: return {glslCompute: multisampled ? PrefilterMultisampledGlsl : PrefilterGlsl,
                                 swagCompute: multisampled ? PrefilterMultisampledSwag : PrefilterSwag,
                                 name: multisampled ? "depthoffield.prefilter.msaa.comp" : "depthoffield.prefilter.comp"}

        case .Gather:  return {glslCompute: GatherGlsl, swagCompute: GatherSwag, name: "depthoffield.gather.comp"}
        case .Compose: return {glslCompute: ComposeGlsl, swagCompute: ComposeSwag, name: "depthoffield.compose.comp"}
        }
    }

    // Queues only the requested variants on an interactive Vulkan device. The view keeps its
    // resolved color while any of these stages is still being prepared.
    mtd prepare(device: IDevice, samples: u32, interactive: maybe *VulkanDevice)->bool fail
    {
        let variant = samples > 1 ? 1 : 0
        if not .prefilterPipelines[variant].id
        {
            .prefilterPipelines[variant] = try prepareStage(device, interactive, .Prefilter, samples > 1)
        }

        if not .gatherPipeline.id
        {
            .gatherPipeline = try prepareStage(device, interactive, .Gather, false)
        }

        if not .composePipeline.id
        {
            .composePipeline = try prepareStage(device, interactive, .Compose, false)
        }

        return .prefilterPipelines[variant].id != 0 and
               .gatherPipeline.id != 0 and
               .composePipeline.id != 0
    }

    private func prepareStage(device: IDevice, interactive: maybe *VulkanDevice, stage: DepthOfFieldStage, multisampled: bool)->PipelineHandle fail
    {
        let desc = ComputePipelineDesc{shaders: shaders(stage, multisampled), pushConstantBytes: ScreenDispatch.PushConstantBytes}
        return interactive ? interactive.adoptCompute(desc) : try device.createComputePipeline(desc)
    }

    mtd release(device: IDevice)
    {
        for ref pipeline in .prefilterPipelines where pipeline.id
        {
            device.destroyPipeline(deref pipeline)
            deref pipeline = {}
        }

        if .composePipeline.id
        {
            device.destroyPipeline(.composePipeline)
            .composePipeline = {}
        }

        if .gatherPipeline.id
        {
            device.destroyPipeline(.gatherPipeline)
            .gatherPipeline = {}
        }
    }

    mtd declare(graph: *RenderGraph, color, depth: GraphResource, frame: *const CameraFrame, optics: Shading.F32x4, samples, sampler: u32, recorders: *Array!{IRenderPass})->GraphResource
        where recorders keeps me
        where ends graph
        where ends recorders
    {
        let width      = frame.outputWidth
        let height     = frame.outputHeight
        let halfWidth  = (width + 1) / 2
        let halfHeight = (height + 1) / 2
        let variant    = samples > 1 ? 1 : 0
        let jitter     = frame.antiAliasing or frame.temporalUpscaling ? frame.jitter * 0.5 : Vector2{}
        let constants  = Shading.DepthOfFieldPush{
            size: [cast(s32, width), cast(s32, height), cast(s32, halfWidth), cast(s32, halfHeight)],
            optics: optics,
            mapping: [cast(f32, frame.width), cast(f32, frame.height), jitter.x, jitter.y],
            linearSampler: sampler, samples: samples}

        let half      = TextureDesc{width: halfWidth, height: halfHeight, format: .Rgba16Float, mipmaps: false, storage: true}
        let nearColor = graph.createTexture("depth of field near color", half)
        let farColor  = graph.createTexture("depth of field far color", half)
        let circles   = graph.createTexture("depth of field circles", half)
        let tiles     = graph.createTexture("depth of field tiles", {width: (halfWidth + 7) / 8, height: (halfHeight + 7) / 8, format: .Rgba16Float, mipmaps: false, storage: true})
        let block     = cast(u32, Shading.ApertureBlock)
        let coarse    = TextureDesc{width: (halfWidth + block - 1) / block, height: (halfHeight + block - 1) / block,
                                    format: .Rgba16Float, mipmaps: false, storage: true}
        let wideNearColor = graph.createTexture("wide near aperture color", coarse)
        let wideNearGuide = graph.createTexture("wide near aperture guide", coarse)
        let wideFarColor  = graph.createTexture("wide far aperture color", coarse)
        let wideFarGuide  = graph.createTexture("wide far aperture guide", coarse)

        // Keep four full-resolution circles per texel so the composite can reuse the depth work.
        let fullCircles = graph.createTexture("depth of field full circles", half)

        alias Push = Shading.DepthOfFieldPush
        .prefilter = ScreenDispatch.of(.prefilterPipelines[variant], constants, halfWidth, halfHeight)
        .prefilter.bind(#offsetof(Push.color), color, .Texture)
        .prefilter.bind(#offsetof(Push.depth), depth, .Depth)
        .prefilter.bind(#offsetof(Push.nearColor), nearColor, .Storage)
        .prefilter.bind(#offsetof(Push.farColor), farColor, .Storage)
        .prefilter.bind(#offsetof(Push.circles), circles, .Storage)
        .prefilter.bind(#offsetof(Push.tiles), tiles, .Storage)
        .prefilter.bind(#offsetof(Push.fullCircles), fullCircles, .Storage)
        .prefilter.bind(#offsetof(Push.wideNearColor), wideNearColor, .Storage)
        .prefilter.bind(#offsetof(Push.wideNearGuide), wideNearGuide, .Storage)
        .prefilter.bind(#offsetof(Push.wideFarColor), wideFarColor, .Storage)
        .prefilter.bind(#offsetof(Push.wideFarGuide), wideFarGuide, .Storage)
        let prepare = graph.addPass("depth of field prefilter", .Compute)
        graph.read(prepare, color)
        graph.use(prepare, depth, .DepthRead)
        graph.write(prepare, nearColor)
        graph.write(prepare, farColor)
        graph.write(prepare, circles)
        graph.write(prepare, tiles)
        graph.write(prepare, fullCircles)
        graph.write(prepare, wideNearColor)
        graph.write(prepare, wideNearGuide)
        graph.write(prepare, wideFarColor)
        graph.write(prepare, wideFarGuide)
        recorders.add(ref .prefilter)

        let nearBlur = graph.createTexture("depth of field near blur", half)
        let farBlur  = graph.createTexture("depth of field far blur", half)
        .gather = ScreenDispatch.of(.gatherPipeline, constants, halfWidth, halfHeight)
        .gather.bind(#offsetof(Push.nearColor), nearColor, .Texture)
        .gather.bind(#offsetof(Push.farColor), farColor, .Texture)
        .gather.bind(#offsetof(Push.circles), circles, .Texture)
        .gather.bind(#offsetof(Push.tiles), tiles, .Texture)
        .gather.bind(#offsetof(Push.nearBlur), nearBlur, .Storage)
        .gather.bind(#offsetof(Push.farBlur), farBlur, .Storage)
        .gather.bind(#offsetof(Push.wideNearColor), wideNearColor, .Texture)
        .gather.bind(#offsetof(Push.wideNearGuide), wideNearGuide, .Texture)
        .gather.bind(#offsetof(Push.wideFarColor), wideFarColor, .Texture)
        .gather.bind(#offsetof(Push.wideFarGuide), wideFarGuide, .Texture)
        let gather = graph.addPass("depth of field bokeh", .Compute)
        graph.read(gather, nearColor)
        graph.read(gather, farColor)
        graph.read(gather, circles)
        graph.read(gather, tiles)
        graph.read(gather, wideNearColor)
        graph.read(gather, wideNearGuide)
        graph.read(gather, wideFarColor)
        graph.read(gather, wideFarGuide)
        graph.write(gather, nearBlur)
        graph.write(gather, farBlur)
        recorders.add(ref .gather)

        let result = graph.createTexture("defocused scene", {width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true})
        .compose = ScreenDispatch.of(.composePipeline, constants, width, height)
        .compose.bind(#offsetof(Push.color), color, .Texture)
        .compose.bind(#offsetof(Push.fullCircles), fullCircles, .Texture)
        .compose.bind(#offsetof(Push.circles), circles, .Texture)
        .compose.bind(#offsetof(Push.nearBlur), nearBlur, .Texture)
        .compose.bind(#offsetof(Push.farBlur), farBlur, .Texture)
        .compose.bind(#offsetof(Push.outputColor), result, .Storage)
        let compose = graph.addPass("depth of field composite", .Compute)
        graph.read(compose, color)
        graph.read(compose, fullCircles)
        graph.read(compose, circles)
        graph.read(compose, nearBlur)
        graph.read(compose, farBlur)
        graph.write(compose, result)
        recorders.add(ref .compose)
        return result
    }
}
