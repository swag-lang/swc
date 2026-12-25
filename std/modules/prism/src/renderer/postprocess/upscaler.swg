#global internal

using Core, Core.Math

// Push constants of `shaders/sharpen.frag`.
struct SharpenConstants
{
    settings:   Vector4         // Strength in X.
    sceneColor: ColorSource     // Table entries of the scene color it sharpens.
}

// Draws the sharpened scene color, texel for texel, into the output color.
struct SharpenPass
{
    pipeline:  PipelineHandle
    source:    GraphResource     // Upscaled or anti-aliased scene color: a texture, or a target.
    target:    GraphResource     // Output color it draws into.
    sampler:   u32     // Sampler table entry the source is read with.
    constants: SharpenConstants
}

impl IRenderPass for SharpenPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginPass(graph.target(.target), {})
        commands.setPipeline(.pipeline)
        var constants = .constants
        constants.sceneColor = ColorSource.of(graph, .source, .sampler)
        commands.setPushConstants(constants)
        commands.draw(3)
        commands.endPass()
    }
}

// Brings the lit scene color of a frame from the render size to the output size, and sharpens it
// into the output color that post-processing, tone mapping and the output overlays read
// (std.prism.034).
//
// The temporal upscaler (`shaders/upscale.comp`) reads the G-buffer of the screen-space passes and
// keeps two histories at the output size: the color, and the weight each texel accumulated with
// its lock, the remaining lifetime and luminance of a thin feature whose history is kept
// unclipped, as FSR 2 does. It drops the history where the previous depth shows a disocclusion,
// and lowers it where a reactive mask says the history cannot follow the scene: where transparent
// draws change the scene, and where the G-buffer pass marks a surface, as a material that shows a
// view. It resolves the jitter of the frame as it upscales, in place of the temporal
// anti-aliasing. The spatial upscaler reads one frame alone. Both run where the screen-space
// passes can ([[ScreenSpaceLighting.supports]]); the pipelines are compiled the first time a frame
// needs them.
//
// The sharpening pass ([[SharpenPass]]) draws into a single-sampled `Rgba16Float` target of the
// output size, with a depth image the output overlays clear and test against: the seam where the
// passes after the upscale begin.
#[Swag.NoCopy]
struct Upscaler
{
    temporalPipeline: PipelineHandle
    spatialPipeline:  PipelineHandle
    sharpenPipeline:  PipelineHandle
    upscale:          ScreenDispatch     // The upscale of the frame.
    sharpen:          SharpenPass        // The sharpening of the frame.
}

impl Upscaler
{
    // Most weight a texel of the temporal history accumulates, in frames of full confidence: the
    // share of the current frame never falls below one part in seventeen.
    const MaxWeight = 16.0_f32

    // Format of the output color.
    const OutputFormat = TextureFormat.Rgba16Float

    private const UpscaleSource = #run shaderText(#include("shaders/upscale.comp"))
    private const SwagUpscale   = #run swagFile("upscale.swg", #include("shaders/upscale.swg"))
    private const TemporalSwag  = #run kept(swagStage("upscaleTemporal", [SwagCommon, SwagScreenSpace, SwagUpscale]))
    private const SpatialSwag   = #run kept(swagStage("upscaleFrame", [SwagCommon, SwagScreenSpace, SwagUpscale]))
    private const SharpenSource = #run shaderText(#include("shaders/sharpen.frag"))
    private const SpatialDefine = "#define SPATIAL\n"

    // Reports whether a device with `features` runs the upscalers.
    func supports(features: DeviceFeatures)->bool => ScreenSpaceLighting.supports(features)

    // Returns the description of the output color of a frame of `width` by `height` pixels.
    func outputDesc(width, height: u32)->TargetDesc => {width: width, height: height, samples: 1, format: OutputFormat, sampled: true}

    // Returns the description of the sharpening pass.
    private func sharpenDesc(fullScreenVertex: string)->PipelineDesc
    {
        return {shaders: {fullScreenVertex, SharpenSource, name: "sharpen.frag"},
                cullMode: .None,
                depthTest: false,
                attachments: {color: OutputFormat, samples: 1},
                pushConstantBytes: cast(u32, #sizeof(SharpenConstants))}
    }

    // Returns the GLSL of the temporal or of the spatial upscaler.
    internal func source(isTemporal: bool)->String => ScreenSpaceLighting.source(UpscaleSource, isTemporal ? "" : SpatialDefine)

    // Returns the stage of the temporal or of the spatial upscaler, whose GLSL is `glsl`.
    internal func shaders(glsl: string, isTemporal: bool)->ShaderSources
    {
        return {glslCompute: glsl, swagCompute: isTemporal ? TemporalSwag : SpatialSwag, name: isTemporal ? "upscale.temporal.comp" : "upscale.spatial.comp"}
    }

    // Starts building the pipelines of both upscalers and of the sharpening pass on the shared
    // task pool of `device`.
    internal func preparePipelines(device: *VulkanDevice, fullScreenVertex: string)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        for isTemporal in [true, false]
        {
            let glsl = source(isTemporal)
            device.prepareComputePipeline({shaders: shaders(glsl, isTemporal)})
        }

        device.preparePipeline(sharpenDesc(fullScreenVertex))
    }

    // A native resolve and an output overlay need neither compute variant.
    mtd prepareUpscale(device: IDevice, temporal: bool) fail
    {
        let bytes = ScreenDispatch.PushConstantBytes
        if temporal and not .temporalPipeline.id
        {
            let glsl = source(true)
            .temporalPipeline = try device.createComputePipeline({shaders: shaders(glsl, true), pushConstantBytes: bytes})
        }
        else if not temporal and not .spatialPipeline.id
        {
            let glsl = source(false)
            .spatialPipeline = try device.createComputePipeline({shaders: shaders(glsl, false), pushConstantBytes: bytes})
        }
    }

    mtd prepareSharpen(device: IDevice, fullScreenVertex: string) fail
    {
        if .sharpenPipeline.id
        {
            return
        }

        .sharpenPipeline = try device.createPipeline(sharpenDesc(fullScreenVertex))
    }

    mtd release(device: IDevice)
    {
        if .temporalPipeline.id
        {
            device.destroyPipeline(.temporalPipeline)
            .temporalPipeline = {}
        }

        if .spatialPipeline.id
        {
            device.destroyPipeline(.spatialPipeline)
            .spatialPipeline = {}
        }

        if .sharpenPipeline.id
        {
            device.destroyPipeline(.sharpenPipeline)
            .sharpenPipeline = {}
        }
    }

    // Declares the temporal upscale of `sceneColor`, a target of the render size declared with
    // descriptors, to `width` by `height`, after every pass that draws it; returns the upscaled
    // image, whose recorder is `.upscale`. The view and the G-buffer are those `screenSpace`
    // declared for the frame; `historyValid` says whether the previous frame had this output size.
    // A lock lasts `jitterPhases` frames, the length of the jitter sequence, after its feature was
    // last seen.
    mtd declareTemporal(graph: *RenderGraph, screenSpace: *const ScreenSpaceLighting, sceneColor: GraphResource, width, height: u32, historyValid: bool, settings: ScreenSpaceSettings, jitterPhases: u32)->GraphResource
        where ends graph
    {
        let colors  = graph.createHistory("upscaled scene", {width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true})
        let weights = graph.createHistory("upscale weights", {width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true})
        let valid   = historyValid and
                      screenSpace.previousDepthValid and
                      graph.isHistoryValid(colors.previous) and
                      graph.isHistoryValid(weights.previous)
        let constants = Shading.UpscalePush{view: screenSpace.viewDescriptor.index,
                                            hasHistory: valid ? 1 : 0,
                                            width: width,
                                            height: height,
                                            clipGamma: settings.antiAliasing.clipGamma,
                                            maxWeight: MaxWeight,
                                            lockDecay: 1.0 / cast(f32, Math.max(jitterPhases, 1)),
                                            depthTolerance: settings.temporal.depthTolerance,
                                            response: settings.antiAliasing.transparencyResponse}
        .upscale = ScreenDispatch.of(.temporalPipeline, constants, width, height)
        .upscale.bind(#offsetof(Shading.UpscalePush.color), sceneColor, .Color, 0)
        .upscale.bind(#offsetof(Shading.UpscalePush.depth), screenSpace.gbuffer, .Depth)
        .upscale.bind(#offsetof(Shading.UpscalePush.motion), screenSpace.gbuffer, .Color, 1)
        .upscale.bind(#offsetof(Shading.UpscalePush.destination), colors.current, .Storage)
        .upscale.bind(#offsetof(Shading.UpscalePush.weightDestination), weights.current, .Storage)
        let pass = graph.addPass("temporal upscale", .Compute)
        graph.read(pass, screenSpace.gbuffer)
        graph.use(pass, screenSpace.gbuffer, .DepthRead)
        graph.read(pass, sceneColor)
        if screenSpace.opaque.isValid()
        {
            .upscale.bind(#offsetof(Shading.UpscalePush.opaque), screenSpace.opaque, .Texture)
            graph.read(pass, screenSpace.opaque)
        }

        if valid
        {
            .upscale.bind(#offsetof(Shading.UpscalePush.history), colors.previous, .Texture)
            .upscale.bind(#offsetof(Shading.UpscalePush.weights), weights.previous, .Texture)
            .upscale.bind(#offsetof(Shading.UpscalePush.previousDepth), screenSpace.previousDepth, .Texture)
            graph.read(pass, colors.previous)
            graph.read(pass, weights.previous)
            graph.read(pass, screenSpace.previousDepth)
            if screenSpace.cut.isValid()
            {
                .upscale.bind(#offsetof(Shading.UpscalePush.cut), screenSpace.cut, .Texture)
                graph.read(pass, screenSpace.cut)
            }
        }

        graph.write(pass, colors.current)
        graph.write(pass, weights.current)
        return colors.current
    }

    // Declares the spatial upscale of `color`, the lit scene color at the render size, to `width`
    // by `height`; returns the upscaled image, whose recorder is `.upscale`. `color` is a target
    // declared with descriptors, or a texture such as the anti-aliased scene color.
    mtd declareSpatial(graph: *RenderGraph, color: GraphResource, width, height: u32)->GraphResource
        where ends graph
    {
        let result    = graph.createTexture("upscaled scene", {width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true})
        let constants = Shading.UpscalePush{width: width, height: height}
        let kind      = graph.resources[color.id - 1].kind == .Target ? ScreenBindingKind.Color : ScreenBindingKind.Texture
        .upscale = ScreenDispatch.of(.spatialPipeline, constants, width, height)
        .upscale.bind(#offsetof(Shading.UpscalePush.color), color, kind, 0)
        .upscale.bind(#offsetof(Shading.UpscalePush.destination), result, .Storage)
        let pass = graph.addPass("spatial upscale", .Compute)
        graph.read(pass, color)
        graph.write(pass, result)
        return result
    }

    // Declares the sharpening of `source`, the scene color at the output size, by `sharpness`
    // into a new output color of `width` by `height`, read with sampler table entry `sampler`, and
    // returns it; its recorder is `.sharpen`. A sharpness of zero copies the scene color.
    mtd declareSharpen(graph: *RenderGraph, source: GraphResource, width, height: u32, sharpness: f32, sampler: u32)->GraphResource
        where ends graph
    {
        let target = graph.createTarget("output color", outputDesc(width, height), descriptors: true)
        .sharpen = SharpenPass{pipeline: .sharpenPipeline, source: source, target: target, sampler: sampler,
                               constants: {settings: {Math.clamp(sharpness, 0, 1), 0, 0, 0}}}
        let pass = graph.addPass("sharpen")
        graph.read(pass, source)
        graph.write(pass, target)
        return target
    }
}
