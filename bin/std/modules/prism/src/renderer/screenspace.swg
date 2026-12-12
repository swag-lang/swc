#global internal

using Core, Core.Math

// The view of a frame as the screen-space passes read it, one record of a storage buffer, in the
// std430 layout of `ScreenView` in `shaders/screenspace.glsl`.
struct ScreenView
{
    viewProjection:         Matrix4x4     // World to clip, jittered as the frame draws.
    inverseViewProjection:  Matrix4x4
    view:                   Matrix4x4     // World to view.
    inverseView:            Matrix4x4
    previousViewProjection: Matrix4x4     // World to clip of the previous frame, without jitter.
    projection:             Vector4       // Scales of view X and Y to clip, then the depth terms m22 and m32.
    viewport:               Vector4       // Width and height of the frame, then their inverses.
    jitter:                 Vector4       // Offset of this frame's projection in clip units, then the previous one's.
    camera:                 Vector4       // World position of the camera, then the frame index.
    exposure:               Vector4       // Exposure of this frame, of the previous one, and their ratio.
    samplers:               [4] u32       // Nearest and linear clamped samplers, in the sampler table.
}

// Push constants of `shaders/hzb.comp`.
struct HzbConstants
{
    view:        u32
    depth:       u32
    source:      u32
    destination: u32
    linear:      u32
    level:       u32
    sourceSize:  [2] u32
    size:        [2] u32
}

// Push constants of `shaders/gtao.comp`.
struct GtaoConstants
{
    view:        u32
    depth:       u32
    normals:     u32
    destination: u32
    size:        [2] u32
    scale:       u32
    slices:      u32
    steps:       u32
    radius:      f32
    falloff:     f32
    power:       f32
}

// Push constants of `shaders/guide.comp`.
struct ScreenGuideConstants
{
    view:        u32
    depth:       u32
    normals:     u32
    destination: u32
    size:        [2] u32
    scale:       u32
}

// Push constants of `shaders/bilateral.comp`.
struct ScreenBilateralConstants
{
    guide:       u32
    source:      u32
    destination: u32
    stride:      u32
    size:        [2] u32
    depthSigma:  f32
    normalPower: f32
}

// Push constants of `shaders/temporal.comp`: the shared inputs, then those of each signal, in
// the order of [[ScreenTemporalSignal]].
struct ScreenTemporalConstants
{
    view:           u32
    depth:          u32
    normals:        u32
    motion:         u32
    previousDepth:  u32
    cut:            u32
    current:        [3] u32
    guide:          [3] u32
    history:        [3] u32
    destination:    [3] u32
    signals:        u32                     // Eight bits of [[ScreenTemporalFlags]] per signal.
    flags:          ScreenTemporalPassFlags
    blend:          f32
    depthTolerance: f32
    clipGamma:      f32
}

// The signals the temporal pass accumulates, each into its history, by their index in
// [[ScreenTemporalConstants]].
enum ScreenTemporalSignal: u32
{
    Occlusion
    Reflections
    Diffuse
}

// What the temporal pass does with one signal, as `shaders/temporal.comp` reads its eight bits.
#[Swag.EnumFlags]
enum ScreenTemporalFlags: u32
{
    None         = 0
    Present      = 1      // The frame computes the signal.
    HistoryValid = 2      // The previous image of the history holds the last frame's result.
    Colors       = 4      // Light and its coverage, clipped in YCoCg; occlusion otherwise, clamped per channel.
    Filter       = 8      // The upsample also blurs the signal, in place of a blur pass.
    HalfScale    = 16     // The signal has half the resolution of the frame.
}

// What the temporal pass shares between its signals, as `shaders/temporal.comp` reads its flags.
#[Swag.EnumFlags]
enum ScreenTemporalPassFlags: u32
{
    None      = 0
    CutTested = 1     // The cut flag of the frame is bound, and a cut drops every history.
}

// Push constants of `shaders/cut.comp`.
struct ScreenCutConstants
{
    view:           u32
    depth:          u32
    motion:         u32
    previousDepth:  u32
    destination:    u32
    depthTolerance: f32
}

// Push constants of `shaders/trace.comp`.
struct ScreenTraceConstants
{
    view:         u32
    depth:        u32
    normals:      u32
    hzb:          u32
    destination:  u32
    levels:       u32
    scale:        u32
    iterations:   u32
    size:         [2] u32
    maxRoughness: f32
    thickness:    f32
    distance:     f32
}

// Push constants of `shaders/resolve.comp`.
struct ScreenResolveConstants
{
    view:        u32
    guide:       u32
    motion:      u32
    rays:        u32
    lit:         u32
    destination: u32
    scale:       u32
    samples:     u32
    raySize:     [2] u32
    spread:      f32
}

// Push constants of `shaders/taa.comp`.
struct ScreenAntiAliasingConstants
{
    view:         u32
    color:        u32
    depth:        u32
    motion:       u32
    history:      u32
    destination:  u32
    historyValid: u32
    blend:        f32
    clipGamma:    f32
    cut:          u32     // Cut flag of the frame, sampled, when `cutTested`.
    cutTested:    u32
    opaque:       u32     // Copy of the scene color before the transparent pass.
    reactive:     u32     // Previous reactive mask, sampled.
    reactiveOut:  u32     // Storage view of this frame's reactive mask.
    flags:        ScreenAntiAliasingFlags
    response:     f32
}

// What the anti-aliasing knows of the transparent draws, as `shaders/taa.comp` reads its flags.
#[Swag.EnumFlags]
enum ScreenAntiAliasingFlags: u32
{
    None             = 0
    Reactive         = 1     // The frame has transparent draws: the opaque copy and the reactive mask are bound.
    PreviousReactive = 2     // The previous reactive mask is bound.
}

// Push constants of `shaders/opaquecopy.comp`.
struct ScreenOpaqueCopyConstants
{
    color:       u32
    destination: u32
    size:        [2] u32
}

// One signal of a frame that the temporal pass accumulates into its history.
struct ScreenTemporalInput
{
    signal:   GraphResource            // Signal of this frame, at its resolution; invalid when the frame does not compute it.
    guide:    GraphResource            // Guide of the signal's resolution.
    current:  GraphResource            // Current image of the history, which the pass writes.
    previous: GraphResource            // Previous image of the history, read when it is valid.
    flags:    ScreenTemporalFlags
}

// What the screen-space passes of a frame leave for the shading, as resources of its graph;
// invalid resources name what the frame does not compute.
struct ScreenLightingInputs
{
    occlusion:   GraphResource     // World bent normal and ambient visibility.
    reflections: GraphResource     // Reflected light and the share of the lobe its hits cover.
    diffuse:     GraphResource     // Diffuse light and the share of the hemisphere its hits cover.
    sampler:     u32               // Clamped linear sampler that reads them, in the sampler table.
}

impl ScreenLightingInputs
{
    // Returns the `screenTextures` of the frame constants: the entries of the inputs in the
    // texture table, then the sampler, zero for what the frame does not compute.
    mtd const textures(graph: *const RenderGraph)->[4] u32
    {
        var result: [4] u32
        if not .occlusion.isValid() and not .reflections.isValid() and not .diffuse.isValid()
        {
            return result
        }

        if .occlusion.isValid()
        {
            result[0] = graph.textureDescriptor(.occlusion).index
        }

        if .reflections.isValid()
        {
            result[1] = graph.textureDescriptor(.reflections).index
        }

        if .diffuse.isValid()
        {
            result[2] = graph.textureDescriptor(.diffuse).index
        }

        result[3] = .sampler
        return result
    }
}

// The screen-space half of the renderer's indirect lighting (std.prism.023): ambient occlusion
// with bent normals, stochastic reflections and diffuse light traced through a hierarchical
// depth, each denoised over space and time.
//
// It runs where the device has compute, storage textures, sampled depth and two color images per
// target ([[ScreenSpaceLighting.supports]]); elsewhere the frame shades with the environment
// alone, and its graph has none of these passes. The pipelines are compiled the first time a
// frame needs them.
//
// A frame declares, after the G-buffer pass of the renderer:
//
// - the hierarchical depth, one compute pass per level, its first level also writing the linear
//   depth that the next frame's temporal passes compare against;
// - a guide of each signal resolution in use: the depth, normal and roughness of the pixel each
//   signal texel stands for, which every later pass compares texels with;
// - from the second frame, the test of a camera cut against the depth history, one workgroup;
// - the ambient occlusion (GTAO), at half or full resolution;
// - the reflections: rays drawn from the GGX distribution of visible normals and traced through
//   the hierarchical depth, then a resolve at the resolution of the rays that reuses the rays of
//   neighbors with the ratio estimator and reads the light of the previous frame at the hits;
// - the diffuse light, when asked: the same tracer and resolve with cosine-distributed rays, and a
//   bilateral blur at the resolution of the rays;
// - one temporal pass that accumulates the three signals into their histories at full resolution:
//   it reads the G-buffer and tests the reprojection once per pixel, upsamples each signal (the
//   upsample of the occlusion also blurs it), and clips the light in YCoCg.
//
// Only the temporal pass works at full resolution: everything before it runs at the resolution
// of its signal, and its upsample, weighted by depth and normal, restores the edges.
//
// After the transparent pass, the lit scene color is copied, with its mips, into the history the
// next frame's resolves read; a debug view can replace the displayed image after the output pass.
// Reflections and diffuse light start on the second frame, once that history holds a frame.
#[Swag.NoCopy]
struct ScreenSpaceLighting
{
    prepared:             bool
    hzbPipeline:          PipelineHandle
    gtaoPipeline:         PipelineHandle
    bilateralPipeline:    PipelineHandle
    temporalPipeline:     PipelineHandle
    cutPipeline:          PipelineHandle
    opaqueCopyPipeline:   PipelineHandle
    guidePipeline:        PipelineHandle
    tracePipelines:       [2] PipelineHandle         // Reflections, then diffuse light.
    resolvePipelines:     [2] PipelineHandle
    debugPipeline:        PipelineHandle
    depthCopyPipeline:    PipelineHandle
    antiAliasingPipeline: PipelineHandle
    nearestSampler:       SamplerHandle
    linearSampler:        SamplerHandle
    nearest:              Descriptor
    linear:               Descriptor
    views:                BufferHandle               // The view record of the frame.
    viewDescriptor:       Descriptor
    dispatches:           Array!{ScreenDispatch}     // Compute passes of the frame, in order, kept between frames.
    litCopy:              TransmissionCopyPass       // Copy of the lit scene into its history.
    debugPass:            ScreenDebugPass
    depthCopy:            ScreenDepthCopyPass        // Depth of the G-buffer into a single-sampled scene color.
    antiAliasing:         ScreenDispatch             // Temporal anti-aliasing of the lit scene color.
    opaqueCopy:           ScreenDispatch             // Copy of the scene color before the transparent pass, for the anti-aliasing.
    opaque:               GraphResource              // That copy; invalid when the frame has no transparent draw.
    gbuffer:              GraphResource              // G-buffer of the frame.
    cut:                  GraphResource              // Camera cut flag of the frame; invalid when the frame does not test it.
    temporalInputs:       [3] ScreenTemporalInput    // Signals of the temporal pass, by [[ScreenTemporalSignal]].
    lit:                  GraphResource              // Current image of the lit history.
    history:              {occlusion: GraphResource, reflections: GraphResource, diffuse: GraphResource}
    guides:               [2] GraphResource          // Guide of each signal scale of the frame, full then half; invalid until a pass needs it.
}

impl ScreenSpaceLighting
{
    // Binding of the `Temporal` block of the G-buffer pipelines, after the forward blocks and the
    // deformation block.
    const TemporalBinding     = 3_u32
    const PreviousDrawBinding = 4_u32

    // Uniform blocks of the G-buffer pipelines, by binding: those of the forward pass, the
    // deformation block, then the G-buffer's own.
    const UniformBlocks: [5] string = ["Frame", Environment.UniformBlockName, "Deform", "Temporal", "PreviousDraw"]

    // Formats of the G-buffer: octahedral normal and roughness, then motion.
    const NormalFormat = TextureFormat.Rgb10A2
    const MotionFormat = TextureFormat.Rg16Float

    private const CommonSource    = #include("shaders/screenspace.glsl")
    private const HzbSource       = #include("shaders/hzb.comp")
    private const GtaoSource      = #include("shaders/gtao.comp")
    private const BilateralSource = #include("shaders/bilateral.comp")
    private const TemporalSource  = #include("shaders/temporal.comp")
    private const CutSource       = #include("shaders/cut.comp")
    private const OpaqueSource    = #include("shaders/opaquecopy.comp")
    private const GuideSource     = #include("shaders/guide.comp")
    private const TaaSource       = #include("shaders/taa.comp")
    private const TraceSource     = #include("shaders/trace.comp")
    private const ResolveSource   = #include("shaders/resolve.comp")
    private const DebugSource     = #include("shaders/debugview.frag")
    private const DepthCopySource = #include("shaders/depthcopy.frag")

    // Reports whether a device with `features` runs the screen-space passes.
    func supports(features: DeviceFeatures)->bool
    {
        return features.compute and
               features.storageTextures and
               features.storageBuffers and
               features.sampledDepth and
               features.maxColorImages >= 2 and
               features.maxBindlessTextures >= 32 and
               features.maxBindlessStorageTextures >= 32 and
               features.maxBindlessBuffers >= 32
    }

    // Returns the source of a screen-space stage: the version line, `defines`, the shared
    // declarations, then `body`.
    func source(body: string, defines: string = "")->String
    {
        var result = String.from("#version 450\n")
        result += defines
        result += cast(string, CommonSource)
        result += body
        return result
    }

    // Compiles the pipelines and creates the samplers and the view buffer, once.
    mtd prepare(device: IDevice, fullScreenVertex: string) fail
    {
        if .prepared
        {
            return
        }

        func compute(device: IDevice, body: string, defines: string = "")->PipelineHandle fail
        {
            let text = ScreenSpaceLighting.source(body, defines)
            return try device.createComputePipeline({shaders: {glslCompute: text}, pushConstantBytes: ScreenDispatch.PushConstantBytes})
        }

        .hzbPipeline         = try compute(device, cast(string, HzbSource))
        .gtaoPipeline        = try compute(device, cast(string, GtaoSource))
        .bilateralPipeline   = try compute(device, cast(string, BilateralSource))
        .temporalPipeline    = try compute(device, cast(string, TemporalSource))
        .cutPipeline         = try compute(device, cast(string, CutSource))
        .opaqueCopyPipeline  = try compute(device, cast(string, OpaqueSource))
        .guidePipeline       = try compute(device, cast(string, GuideSource))
        .antiAliasingPipeline = try compute(device, cast(string, TaaSource))
        .tracePipelines[0]   = try compute(device, cast(string, TraceSource))
        .tracePipelines[1]   = try compute(device, cast(string, TraceSource), "#define INDIRECT_DIFFUSE\n")
        .resolvePipelines[0] = try compute(device, cast(string, ResolveSource))
        .resolvePipelines[1] = try compute(device, cast(string, ResolveSource), "#define INDIRECT_DIFFUSE\n")

        let debugText = source(cast(string, DebugSource))
        .debugPipeline = try device.createPipeline({shaders: {fullScreenVertex, debugText},
                                                    cullMode: .None,
                                                    depthTest: false,
                                                    pushConstantBytes: cast(u32, #sizeof(ScreenDebugConstants))})

        let depthCopyText = source(cast(string, DepthCopySource))
        .depthCopyPipeline = try device.createPipeline({shaders: {fullScreenVertex, depthCopyText},
                                                        cullMode: .None,
                                                        depthCompare: .Always,
                                                        colorWrite: false,
                                                        attachments: {color: .Rgba16Float, samples: 1},
                                                        pushConstantBytes: 4})

        .nearestSampler = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, magFilter: .Nearest, minFilter: .Nearest, mipFilter: .Nearest})
        .linearSampler  = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge})
        .nearest        = try device.createSamplerDescriptor(.nearestSampler)
        .linear         = try device.createSamplerDescriptor(.linearSampler)
        .views          = try device.createBuffer(BufferDesc{size: #sizeof(ScreenView), usage: .Storage}, [])
        .viewDescriptor = try device.createBufferDescriptor(.views, 0, #sizeof(ScreenView))
        .prepared       = true
    }

    // Releases what `prepare` created.
    mtd release(device: IDevice)
    {
        if not .prepared
        {
            return
        }

        device.destroyPipeline(.hzbPipeline)
        device.destroyPipeline(.gtaoPipeline)
        device.destroyPipeline(.bilateralPipeline)
        device.destroyPipeline(.temporalPipeline)
        device.destroyPipeline(.cutPipeline)
        device.destroyPipeline(.opaqueCopyPipeline)
        device.destroyPipeline(.guidePipeline)
        device.destroyPipeline(.antiAliasingPipeline)
        for i in 2
        {
            device.destroyPipeline(.tracePipelines[i])
            device.destroyPipeline(.resolvePipelines[i])
        }

        device.destroyPipeline(.debugPipeline)
        device.destroyPipeline(.depthCopyPipeline)
        device.destroyDescriptor(.nearest)
        device.destroyDescriptor(.linear)
        device.destroyDescriptor(.viewDescriptor)
        device.destroySampler(.nearestSampler)
        device.destroySampler(.linearSampler)
        device.destroyBuffer(.views)
        .prepared = false
    }

    // Returns the description of the G-buffer of a frame of `width` by `height` pixels.
    func gbufferDesc(width, height: u32)->TargetDesc
    {
        var result = TargetDesc{width: width, height: height, samples: 1, format: NormalFormat, sampled: true, colorCount: 2, sampledDepth: true}
        result.extraFormats[0] = MotionFormat
        return result
    }

    // Writes the view record of the frame: `viewProjection` is the jittered transform it draws
    // with, `view` and `projection` the camera's, unjittered.
    mtd writeView(device: IDevice, temporal: *const TemporalState, viewProjection, view, projection: Matrix4x4, eye: Vector3) fail
    {
        var record: ScreenView
        record.viewProjection         = viewProjection
        record.inverseViewProjection  = viewProjection.inverted()
        record.view                   = view
        record.inverseView            = view.inverted()
        record.previousViewProjection = temporal.previousViewProjection
        record.projection             = {projection.m[0, 0], projection.m[1, 1], projection.m[2, 2], projection.m[3, 2]}
        record.viewport               = {cast(f32, temporal.width), cast(f32, temporal.height), 1 / cast(f32, temporal.width), 1 / cast(f32, temporal.height)}
        record.jitter                 = {temporal.jitter.x, temporal.jitter.y, temporal.previousJitter.x, temporal.previousJitter.y}
        record.camera                 = {eye.x, eye.y, eye.z, cast(f32, temporal.frameIndex % 65536)}
        record.exposure               = {temporal.exposure, temporal.previousExposure, temporal.exposure / Math.max(temporal.previousExposure, 1e-8), 0}
        record.samplers               = [.nearest.index, .linear.index, 0, 0]
        try device.writeBuffer(.views, 0, Swag.makeSlice(cast([*] const u8, ref record), #sizeof(ScreenView)))
    }

    // Declares the screen-space passes of a frame into `graph`, after the pass that wrote
    // `gbuffer`, and returns what the shading reads. `historyValid` says whether the previous
    // frame was drawn the same way, so that the histories hold it.
    mtd declare(graph: *RenderGraph, settings: ScreenSpaceSettings, gbuffer: GraphResource, width, height: u32, historyValid: bool)->ScreenLightingInputs
    {
        .dispatches.clear()
        .gbuffer        = gbuffer
        .guides         = [{}, {}]
        .cut            = {}
        .opaque         = {}
        .temporalInputs = [{}, {}, {}]
        let view = .viewDescriptor.index
        var result = ScreenLightingInputs{sampler: .linear.index}

        // The histories of the previous frame: its linear depth, and its lit scene, which the
        // resolves read at the hits of the rays.
        let linearDepth = graph.createHistory("linear depth", {width: width, height: height, format: .R32Float, mipmaps: false, storage: true})
        let lit         = graph.createHistory("lit scene", {width: width, height: height, format: .Rgba16Float, mipmaps: true, renderable: true})
        let depthValid  = historyValid and graph.isHistoryValid(linearDepth.previous)
        let litValid    = depthValid and graph.isHistoryValid(lit.previous)
        let tracing     = litValid and (settings.reflections.enabled or settings.diffuse.enabled)
        .lit = lit.current

        // Hierarchical depth, whose first level also writes the linear depth the next frame
        // compares with; the levels above it serve the rays alone.
        let layout = HzbLayout.of(width, height)
        let hzb    = graph.createTexture("hierarchical depth", {width: layout.width, height: layout.height, format: .Rg32Float, mipmaps: true, levels: layout.levels, storage: true})
        for level in tracing ? layout.levels : 1
        {
            let size = layout.levelSize(level)
            var constants = HzbConstants{view: view, level: level, size: [size.width, size.height]}
            if level == 0
            {
                constants.sourceSize = [width, height]
            }
            else
            {
                let below = layout.levelSize(level - 1)
                constants.sourceSize = [below.width, below.height]
            }

            var dispatch = ScreenDispatch.of(.hzbPipeline, constants, size.width, size.height)
            dispatch.bind(#offsetof(HzbConstants.destination), hzb, .Storage, level)
            let pass = graph.addPass("hierarchical depth", .Compute)
            if level == 0
            {
                dispatch.bind(#offsetof(HzbConstants.depth), gbuffer, .Depth)
                dispatch.bind(#offsetof(HzbConstants.linear), linearDepth.current, .Storage)
                graph.use(pass, gbuffer, .DepthRead)
                graph.write(pass, linearDepth.current)
            }
            else
            {
                dispatch.bind(#offsetof(HzbConstants.source), hzb, .Storage, level - 1)
            }

            graph.write(pass, hzb)
            .dispatches.add(dispatch)
        }

        // A camera cut, told from the depth history, drops every history of the frame.
        if depthValid
        {
            .declareCut(graph, settings, linearDepth.previous)
        }

        if settings.occlusion.enabled
        {
            result.occlusion = .declareOcclusion(graph, settings, width, height, depthValid)
        }

        if litValid and settings.reflections.enabled
        {
            let traced = settings.reflections
            let trace  = ScreenTraceConstants{view: view, iterations: traced.iterations, maxRoughness: traced.maxRoughness, thickness: traced.thickness, distance: traced.distance}
            result.reflections = .declareTraced(graph, "reflections", .Reflections, trace, traced.resolution, traced.samples, hzb, layout.levels, width, height, lit.previous)
        }

        if litValid and settings.diffuse.enabled
        {
            let traced = settings.diffuse
            let trace  = ScreenTraceConstants{view: view, iterations: traced.iterations, maxRoughness: 1, thickness: traced.thickness, distance: traced.distance}
            result.diffuse = .declareTraced(graph, "indirect diffuse", .Diffuse, trace, traced.resolution, traced.samples, hzb, layout.levels, width, height, lit.previous)
        }

        .declareTemporalPass(graph, settings, width, height, linearDepth.previous, depthValid)

        .history = {result.occlusion, result.reflections, result.diffuse}
        return result
    }

    // Declares the copy of the depth of `gbuffer` into `sceneColor`, a single-sampled target, in
    // place of a depth prepass; returns the recorder to add.
    mtd declareDepthCopy(graph: *RenderGraph, gbuffer, sceneColor: GraphResource)->*ScreenDepthCopyPass
    {
        .depthCopy = ScreenDepthCopyPass{pipeline: .depthCopyPipeline, gbuffer: gbuffer, color: sceneColor}
        let pass = graph.addPass("depth copy")
        graph.use(pass, gbuffer, .DepthRead)
        graph.write(pass, sceneColor)
        return ref .depthCopy
    }

    // Declares the temporal anti-aliasing of `sceneColor`, a target declared with descriptors,
    // after every pass that draws it, and returns the anti-aliased image that post-processing and
    // the output read; its recorder is `.antiAliasing`. `historyValid` says whether the previous
    // frame was drawn the same way.
    mtd declareAntiAliasing(graph: *RenderGraph, settings: AntiAliasingSettings, sceneColor: GraphResource, width, height: u32, historyValid: bool)->GraphResource
    {
        let history = graph.createHistory("anti-aliased scene", {width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true})
        let valid   = historyValid and graph.isHistoryValid(history.previous)

        // The reactive mask of the transparent draws, kept for the next frame.
        let reactive = .opaque.isValid() and settings.transparencyResponse > 0
        var mask: {current: GraphResource, previous: GraphResource}
        var flags = ScreenAntiAliasingFlags.None
        if reactive
        {
            mask  = graph.createHistory("anti-aliasing reactive mask", {width: width, height: height, format: .R32Float, mipmaps: false, storage: true})
            flags = .Reactive
            if valid and graph.isHistoryValid(mask.previous)
            {
                flags |= .PreviousReactive
            }
        }

        let constants = ScreenAntiAliasingConstants{view: .viewDescriptor.index,
                                                    historyValid: valid ? 1 : 0,
                                                    blend: Math.clamp(settings.blend, 0.01, 1),
                                                    clipGamma: settings.clipGamma,
                                                    cutTested: .cut.isValid() ? 1 : 0,
                                                    flags: flags,
                                                    response: settings.transparencyResponse}
        .antiAliasing = ScreenDispatch.of(.antiAliasingPipeline, constants, width, height)
        .antiAliasing.bind(#offsetof(ScreenAntiAliasingConstants.color), sceneColor, .Color, 0)
        .antiAliasing.bind(#offsetof(ScreenAntiAliasingConstants.depth), .gbuffer, .Depth)
        .antiAliasing.bind(#offsetof(ScreenAntiAliasingConstants.motion), .gbuffer, .Color, 1)
        .antiAliasing.bind(#offsetof(ScreenAntiAliasingConstants.destination), history.current, .Storage)
        let pass = graph.addPass("anti-aliasing", .Compute)
        .readGBuffer(graph, pass)
        graph.read(pass, sceneColor)
        if valid
        {
            .antiAliasing.bind(#offsetof(ScreenAntiAliasingConstants.history), history.previous, .Texture)
            graph.read(pass, history.previous)
        }

        if .cut.isValid()
        {
            .antiAliasing.bind(#offsetof(ScreenAntiAliasingConstants.cut), .cut, .Texture)
            graph.read(pass, .cut)
        }

        if reactive
        {
            .antiAliasing.bind(#offsetof(ScreenAntiAliasingConstants.opaque), .opaque, .Texture)
            .antiAliasing.bind(#offsetof(ScreenAntiAliasingConstants.reactiveOut), mask.current, .Storage)
            graph.read(pass, .opaque)
            if flags.has(.PreviousReactive)
            {
                .antiAliasing.bind(#offsetof(ScreenAntiAliasingConstants.reactive), mask.previous, .Texture)
                graph.read(pass, mask.previous)
            }

            graph.write(pass, mask.current)
        }

        graph.write(pass, history.current)
        return history.current
    }

    // Declares the copy of `sceneColor`, a target declared with descriptors, that the
    // anti-aliasing compares with to tell the pixels the transparent draws change, before the
    // transparent pass; returns the recorder to add.
    mtd declareOpaqueCopy(graph: *RenderGraph, sceneColor: GraphResource, width, height: u32)->*ScreenDispatch
    {
        .opaque = graph.createTexture("opaque scene", {width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true})
        .opaqueCopy = ScreenDispatch.of(.opaqueCopyPipeline, ScreenOpaqueCopyConstants{size: [width, height]}, width, height)
        .opaqueCopy.bind(#offsetof(ScreenOpaqueCopyConstants.color), sceneColor, .Color, 0)
        .opaqueCopy.bind(#offsetof(ScreenOpaqueCopyConstants.destination), .opaque, .Storage)
        let pass = graph.addPass("opaque scene copy", .Compute)
        graph.read(pass, sceneColor)
        graph.write(pass, .opaque)
        return ref .opaqueCopy
    }

    // Declares the copy of the lit scene color into the history the next frame's resolves read,
    // after every pass that draws the scene color; returns the recorder to add.
    mtd declareLitCopy(graph: *RenderGraph, pipeline: PipelineHandle, sceneColor: GraphResource)->*TransmissionCopyPass
    {
        .litCopy = TransmissionCopyPass{pipeline: pipeline, sceneColor: sceneColor, copy: .lit}
        let pass = graph.addPass("lit scene copy")
        graph.read(pass, sceneColor)
        graph.write(pass, .lit)
        return ref .litCopy
    }

    // Declares the pass that shows `settings.debugView` over `display`, after the output pass;
    // returns the recorder to add, or null when the view shows nothing the frame computed.
    mtd declareDebug(graph: *RenderGraph, settings: ScreenSpaceSettings, display: GraphResource, width, height: u32, exposure: f32)->maybe *ScreenDebugPass
    {
        var source = GraphResource{}
        var kind   = ScreenBindingKind.Texture
        var color  = 0_u32
        switch settings.debugView
        {
        case .AmbientOcclusion, .BentNormals:
            source = .history.occlusion
        case .Reflections, .ReflectionHits:
            source = .history.reflections
        case .IndirectDiffuse:
            source = .history.diffuse
        case .MotionVectors:
            source = .gbuffer
            kind   = .Color
            color  = 1
        case .Normals, .Roughness:
            source = .gbuffer
            kind   = .Color
        default:
            break
        }

        if not source.isValid()
        {
            return null
        }

        .debugPass = ScreenDebugPass{pipeline: .debugPipeline, display: display, source: source, kind: kind, color: color}
        .debugPass.constants = ScreenDebugConstants{mode: cast(u32, settings.debugView) - 1,
                                                    nearest: .nearest.index,
                                                    exposure: exposure,
                                                    size: [cast(f32, width), cast(f32, height)],
                                                    range: settings.motionRange}
        let pass = graph.addPass("screen-space debug view")
        graph.read(pass, source)
        graph.read(pass, display)
        graph.write(pass, display)
        return ref .debugPass
    }
}

private impl ScreenSpaceLighting
{
    // Returns the texels of a signal at `resolution` for a frame of `width` by `height`, and the
    // frame texels per signal texel.
    func signalSize(resolution: ScreenSpaceResolution, width, height: u32)->{width: u32, height: u32, scale: u32}
    {
        if resolution == .Half
        {
            return {Math.max((width + 1) / 2, 1), Math.max((height + 1) / 2, 1), 2}
        }

        return {width, height, 1}
    }

    // Declares a pass that reads the G-buffer: its normals and motion, and its depth.
    mtd readGBuffer(graph: *RenderGraph, pass: GraphPass)
    {
        graph.read(pass, .gbuffer)
        graph.use(pass, .gbuffer, .DepthRead)
    }

    // Returns the guide of the signals of `size`, declaring the pass that writes it the first
    // time the frame needs it.
    mtd guide(graph: *RenderGraph, size: {width: u32, height: u32, scale: u32})->GraphResource
    {
        let index = size.scale - 1
        if .guides[index].isValid()
        {
            return .guides[index]
        }

        let name      = size.scale == 1 ? "signal guide" : "half-resolution signal guide"
        let result    = graph.createTexture(name, {width: size.width, height: size.height, format: .Rgba32Float, mipmaps: false, storage: true})
        let constants = ScreenGuideConstants{view: .viewDescriptor.index, scale: size.scale, size: [size.width, size.height]}
        var dispatch  = ScreenDispatch.of(.guidePipeline, constants, size.width, size.height)
        dispatch.bind(#offsetof(ScreenGuideConstants.depth), .gbuffer, .Depth)
        dispatch.bind(#offsetof(ScreenGuideConstants.normals), .gbuffer, .Color, 0)
        dispatch.bind(#offsetof(ScreenGuideConstants.destination), result, .Storage)
        let pass = graph.addPass(name, .Compute)
        .readGBuffer(graph, pass)
        graph.write(pass, result)
        .dispatches.add(dispatch)
        .guides[index] = result
        return result
    }

    // Declares the edge-aware blur of `source` into a new texture of the same size, and returns it.
    // `stride`, the texels between taps, is one or two, which the shared tile of
    // `shaders/bilateral.comp` holds.
    mtd declareBlur(graph: *RenderGraph, name: string, source: GraphResource, size: {width: u32, height: u32, scale: u32}, stride: u32, depthSigma, normalPower: f32)->GraphResource
    {
        Swag.assert(stride >= 1 and stride <= 2)
        let guide     = .guide(graph, size)
        let result    = graph.createTexture(name, {width: size.width, height: size.height, format: .Rgba16Float, mipmaps: false, storage: true})
        let constants = ScreenBilateralConstants{size: [size.width, size.height], stride: stride, depthSigma: depthSigma, normalPower: normalPower}
        var dispatch  = ScreenDispatch.of(.bilateralPipeline, constants, size.width, size.height)
        dispatch.bind(#offsetof(ScreenBilateralConstants.guide), guide, .Texture)
        dispatch.bind(#offsetof(ScreenBilateralConstants.source), source, .Texture)
        dispatch.bind(#offsetof(ScreenBilateralConstants.destination), result, .Storage)
        let pass = graph.addPass(name, .Compute)
        graph.read(pass, guide)
        graph.read(pass, source)
        graph.write(pass, result)
        .dispatches.add(dispatch)
        return result
    }

    // Adds `signal` to the signals the temporal pass accumulates, as `which`, into the history
    // `name` at full resolution, and returns the current image of the history. `flags` says what
    // the signal is, and whether the upsample blurs it; the history's validity is added here.
    mtd addTemporal(graph: *RenderGraph, name: string, which: ScreenTemporalSignal, signal: GraphResource, size: {width: u32, height: u32, scale: u32}, width, height: u32, flags: ScreenTemporalFlags, depthValid: bool)->GraphResource
    {
        let history = graph.createHistory(name, {width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true})
        var bits    = flags | .Present
        if depthValid and graph.isHistoryValid(history.previous)
        {
            bits |= .HistoryValid
        }

        if size.scale == 2
        {
            bits |= .HalfScale
        }

        .temporalInputs[cast(u32, which)] = {signal, .guide(graph, size), history.current, history.previous, bits}
        return history.current
    }

    // Declares the temporal pass, which accumulates every signal of the frame into its history,
    // once the passes that write the signals are declared. The previous linear depth is read when
    // a history is valid, the cut flag when the frame tests it.
    mtd declareTemporalPass(graph: *RenderGraph, settings: ScreenSpaceSettings, width, height: u32, previousDepth: GraphResource, depthValid: bool)
    {
        var constants = ScreenTemporalConstants{view: .viewDescriptor.index,
                                                blend: settings.temporal.blend,
                                                depthTolerance: settings.temporal.depthTolerance,
                                                clipGamma: settings.temporal.clipGamma}
        var present = false
        var valid   = false
        for input, i in .temporalInputs where input.signal.isValid()
        {
            constants.signals |= cast(u32, input.flags) << cast(u32, 8 * i)
            present = true
            valid   = valid or input.flags.has(.HistoryValid)
        }

        if not present
        {
            return
        }

        if .cut.isValid()
        {
            constants.flags = .CutTested
        }

        var dispatch = ScreenDispatch.of(.temporalPipeline, constants, width, height)
        dispatch.bind(#offsetof(ScreenTemporalConstants.depth), .gbuffer, .Depth)
        dispatch.bind(#offsetof(ScreenTemporalConstants.normals), .gbuffer, .Color, 0)
        dispatch.bind(#offsetof(ScreenTemporalConstants.motion), .gbuffer, .Color, 1)
        let pass = graph.addPass("screen-space temporal", .Compute)
        .readGBuffer(graph, pass)
        if valid
        {
            Swag.assert(depthValid)
            dispatch.bind(#offsetof(ScreenTemporalConstants.previousDepth), previousDepth, .Texture)
            graph.read(pass, previousDepth)
        }

        if .cut.isValid()
        {
            dispatch.bind(#offsetof(ScreenTemporalConstants.cut), .cut, .Texture)
            graph.read(pass, .cut)
        }

        for input, i in .temporalInputs where input.signal.isValid()
        {
            let word = cast(u64, i) * 4
            dispatch.bind(#offsetof(ScreenTemporalConstants.current) + word, input.signal, .Texture)
            dispatch.bind(#offsetof(ScreenTemporalConstants.guide) + word, input.guide, .Texture)
            dispatch.bind(#offsetof(ScreenTemporalConstants.destination) + word, input.current, .Storage)
            graph.read(pass, input.signal)
            graph.read(pass, input.guide)
            if input.flags.has(.HistoryValid)
            {
                dispatch.bind(#offsetof(ScreenTemporalConstants.history) + word, input.previous, .Texture)
                graph.read(pass, input.previous)
            }

            graph.write(pass, input.current)
        }

        .dispatches.add(dispatch)
    }

    // Declares the test of a camera cut against the previous frame's linear depth, which writes
    // the cut flag of the frame (`.cut`) that the temporal pass and the anti-aliasing read.
    mtd declareCut(graph: *RenderGraph, settings: ScreenSpaceSettings, previousDepth: GraphResource)
    {
        .cut = graph.createTexture("camera cut", {width: 1, height: 1, format: .R32Float, mipmaps: false, storage: true})
        let constants = ScreenCutConstants{view: .viewDescriptor.index, depthTolerance: settings.temporal.depthTolerance}
        var dispatch  = ScreenDispatch.of(.cutPipeline, constants, 1, 1)
        dispatch.bind(#offsetof(ScreenCutConstants.depth), .gbuffer, .Depth)
        dispatch.bind(#offsetof(ScreenCutConstants.motion), .gbuffer, .Color, 1)
        dispatch.bind(#offsetof(ScreenCutConstants.previousDepth), previousDepth, .Texture)
        dispatch.bind(#offsetof(ScreenCutConstants.destination), .cut, .Storage)
        let pass = graph.addPass("camera cut", .Compute)
        .readGBuffer(graph, pass)
        graph.read(pass, previousDepth)
        graph.write(pass, .cut)
        .dispatches.add(dispatch)
    }

    // Declares the ambient occlusion: horizon search, then its place in the temporal pass, whose
    // upsample blurs it.
    mtd declareOcclusion(graph: *RenderGraph, settings: ScreenSpaceSettings, width, height: u32, depthValid: bool)->GraphResource
    {
        let size = signalSize(settings.occlusion.resolution, width, height)
        let raw  = graph.createTexture("ambient occlusion", {width: size.width, height: size.height, format: .Rgba16Float, mipmaps: false, storage: true})
        let occlusion = settings.occlusion
        let constants = GtaoConstants{view: .viewDescriptor.index,
                                      size: [size.width, size.height],
                                      scale: size.scale,
                                      slices: Math.max(occlusion.slices, 1),
                                      steps: Math.max(occlusion.steps, 1),
                                      radius: occlusion.radius,
                                      falloff: Math.clamp(occlusion.falloff, 0.01, 1),
                                      power: occlusion.power}
        var dispatch = ScreenDispatch.of(.gtaoPipeline, constants, size.width, size.height)
        dispatch.bind(#offsetof(GtaoConstants.depth), .gbuffer, .Depth)
        dispatch.bind(#offsetof(GtaoConstants.normals), .gbuffer, .Color, 0)
        dispatch.bind(#offsetof(GtaoConstants.destination), raw, .Storage)
        let pass = graph.addPass("ambient occlusion", .Compute)
        .readGBuffer(graph, pass)
        graph.write(pass, raw)
        .dispatches.add(dispatch)

        return .addTemporal(graph, "ambient occlusion history", .Occlusion, raw, size, width, height, .Filter, depthValid)
    }

    // Declares a traced signal, reflections or diffuse light: the rays, their resolve at the same
    // resolution, for diffuse light a blur, then its place in the temporal pass, which upsamples
    // it into the history `name`.
    mtd declareTraced(graph: *RenderGraph, name: string, which: ScreenTemporalSignal, trace: ScreenTraceConstants, resolution: ScreenSpaceResolution, samples: u32, hzb: GraphResource, levels, width, height: u32, lit: GraphResource)->GraphResource
    {
        let diffuse = which == .Diffuse
        let variant = diffuse ? 1 : 0
        let size = signalSize(resolution, width, height)
        let rays = graph.createTexture(diffuse ? "diffuse rays" : "reflection rays", {width: size.width, height: size.height, format: .Rgba32Float, mipmaps: false, storage: true})
        var traceConstants = trace
        traceConstants.levels = levels
        traceConstants.scale  = size.scale
        traceConstants.size   = [size.width, size.height]
        var traced = ScreenDispatch.of(.tracePipelines[variant], traceConstants, size.width, size.height)
        traced.bind(#offsetof(ScreenTraceConstants.depth), .gbuffer, .Depth)
        traced.bind(#offsetof(ScreenTraceConstants.normals), .gbuffer, .Color, 0)
        traced.bind(#offsetof(ScreenTraceConstants.hzb), hzb, .Texture)
        traced.bind(#offsetof(ScreenTraceConstants.destination), rays, .Storage)
        let tracing = graph.addPass(diffuse ? "diffuse trace" : "reflection trace", .Compute)
        .readGBuffer(graph, tracing)
        graph.read(tracing, hzb)
        graph.write(tracing, rays)
        .dispatches.add(traced)

        let guide     = .guide(graph, size)
        let resolved  = graph.createTexture(diffuse ? "diffuse resolve" : "reflection resolve", {width: size.width, height: size.height, format: .Rgba16Float, mipmaps: false, storage: true})
        let constants = ScreenResolveConstants{view: .viewDescriptor.index,
                                               scale: size.scale,
                                               raySize: [size.width, size.height],
                                               samples: Math.clamp(samples, 1, 8),
                                               spread: diffuse ? 2 : 1}
        var resolve = ScreenDispatch.of(.resolvePipelines[variant], constants, size.width, size.height)
        resolve.bind(#offsetof(ScreenResolveConstants.guide), guide, .Texture)
        resolve.bind(#offsetof(ScreenResolveConstants.motion), .gbuffer, .Color, 1)
        resolve.bind(#offsetof(ScreenResolveConstants.rays), rays, .Texture)
        resolve.bind(#offsetof(ScreenResolveConstants.lit), lit, .Texture)
        resolve.bind(#offsetof(ScreenResolveConstants.destination), resolved, .Storage)
        let resolving = graph.addPass(diffuse ? "diffuse resolve" : "reflection resolve", .Compute)
        graph.read(resolving, .gbuffer)
        graph.read(resolving, guide)
        graph.read(resolving, rays)
        graph.read(resolving, lit)
        graph.write(resolving, resolved)
        .dispatches.add(resolve)

        // The blur of diffuse light spans two full-resolution texels between taps, whatever the
        // resolution of its rays.
        var signal = resolved
        if diffuse
        {
            signal = .declareBlur(graph, "diffuse blur", resolved, size, 2 / size.scale, 0.05, 8)
        }

        return .addTemporal(graph, name, which, signal, size, width, height, .Colors, true)
    }
}
