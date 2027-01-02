#global internal

using Core, Core.Math

// The signal of a temporal pass determines its filter and storage inputs at compilation.
enum ScreenTemporalSignal
{
    Occlusion
    Reflections
    Diffuse
    Gather
}

// Which histories of the frame `shaders/temporal.swg` can read.
#[Swag.EnumFlags]
enum ScreenTemporalFlags: u32
{
    None         = 0
    HistoryValid = 1     // The previous image of the history holds the last frame's result.
    CutTested    = 2     // The cut flag of the frame is bound, and a cut drops the history.
}

// What the screen-space passes of a frame leave for the shading, as resources of its graph;
// invalid resources name what the frame does not compute.
struct ScreenLightingInputs
{
    depthPyramid:     GraphResource     // Complete opaque depth, when rays requested its reduction.
    previousLit:      GraphResource     // Previous lit scene for screen hits.
    occlusion:        GraphResource     // World bent normal and ambient visibility.
    reflections:      GraphResource     // Reflected light and the share of the lobe its hits cover.
    diffuse:          GraphResource     // Diffuse light and the share of the hemisphere its hits cover, or that the final gather replaces.
    gatherState:      GraphResource     // Temporal state of the final gather, when it supplies diffuse light.
    gatherMirrored:   GraphResource     // Light that the surfaces mirror in a wide lobe, from the final gather.
    contactShadows:   GraphResource     // Visibility for one selected scene directional light.
    contactLightSlot: u32               // Directional-light slot represented by `contactShadows`.
    tracedShadow:     bool              // Whether `contactShadows` is the traced shadow, which replaces the light's shadow map.
    sampler:          u32               // Clamped linear sampler that reads them, in the sampler table.
}

impl ScreenLightingInputs
{
    // Returns the `screenTextures` of the frame constants: the entries of the inputs in the
    // texture table, then the sampler, zero for what the frame does not compute.
    mtd const textures(graph: *const RenderGraph)->Shading.U32x4
    {
        var result: Shading.U32x4
        if not .occlusion.isValid() and
           not .reflections.isValid() and
           not .diffuse.isValid() and
           not .contactShadows.isValid()
        {
            return result
        }

        if .occlusion.isValid()
        {
            result.x = graph.textureDescriptor(.occlusion).index
        }

        if .reflections.isValid()
        {
            result.y = graph.textureDescriptor(.reflections).index
        }

        if .diffuse.isValid()
        {
            result.z = graph.textureDescriptor(.diffuse).index
        }

        result.w = .sampler
        return result
    }

    // Returns the contact-shadow texture descriptor, its directional-light slot, one when it is
    // the traced shadow, and the final gather's temporal state descriptor when present.
    mtd const contactTexture(graph: *const RenderGraph)->Shading.U32x4
    {
        var result: Shading.U32x4
        if .contactShadows.isValid()
        {
            result.x = graph.textureDescriptor(.contactShadows).index
            result.y = .contactLightSlot
            result.z = .tracedShadow ? 1 : 0
        }

        if .gatherState.isValid()
        {
            result.w = graph.textureDescriptor(.gatherState).index
        }

        return result
    }
}

// Settings the light of the reflections depends on besides the lights and the environment. Any
// change shortens their histories.
struct ReflectionInputs
{
    headlight:      f32     // Irradiance of the headlight that stands in for the lights, zero when a light shines.
    probeIntensity: f32     // Scale of the probes' light, negative without probes.
    reach:          f32     // Length of the rays traced through the scene, zero without them.
}

// The scene traced from a screen receiver for occlusion or diffuse lighting.
// Software traversal needs only the tables. Ray queries also read the top level.
struct ScreenTracing
{
    active: bool
    scene:  Shading.TraceScene
    top:    GraphResource
}

// The traced scene of a frame as the shadow of one directional light traces it, in place of its
// shadow map ([[Prism.TracedShadowSettings]]): its tables, its top level, invalid
// without ray queries, and the light's direction and size.
struct ScreenShadowTracing
{
    active:    bool
    scene:     Shading.TraceScene
    top:       GraphResource
    toward:    Vector3     // Unit direction from a surface toward the light.
    sinRadius: f32         // Sine of the angular radius of the light's disk.
}

// Only the active renderer owns these immutable pipelines. Logical views exchange
// their histories and descriptors without taking the pipelines with them.
struct ScreenSpacePipelines
{
    hzbPipeline:             PipelineHandle
    gtaoPipeline:            PipelineHandle
    temporalPipelines:       [4] PipelineHandle
    cutPipeline:             PipelineHandle
    opaqueCopyPipeline:      PipelineHandle
    guidePipeline:           PipelineHandle
    fogPipelines:            [8] PipelineHandle     // Column depths and the two fog paths selected by the slice budget.
    fogComposePipeline:      PipelineHandle         // Full-screen blend of the volumetric fog over the opaque scene.
    tracePipelines:          [2] PipelineHandle     // Reflections, then diffuse light.
    resolvePipelines:        [2] PipelineHandle
    debugPipeline:           PipelineHandle
    depthCopyPipeline:       PipelineHandle
    antiAliasingPipeline:    PipelineHandle
    gatherPipeline:          PipelineHandle     // Final gather of the last prepared frame.
    gathers:                 TraceVariants
    factorGathers:           TraceVariants
    emitterFactorGathers:    TraceVariants
    unlitGathers:            TraceVariants
    gatherPlacementPipeline: PipelineHandle
    gatherRefreshPipeline:   PipelineHandle     // Cell refresh of the last prepared frame.
    gatherRefreshes:         TraceVariants
    factorGatherRefreshes:   TraceVariants
    emitterFactorRefreshes: TraceVariants
    unlitGatherRefreshes:    TraceVariants
    gatherFilterPipeline:    PipelineHandle
    probeFilterPipeline:     PipelineHandle     // Shares the light of the probes of the gather.
    farSchedulePipeline:     PipelineHandle     // Chooses the far probes that a frame traces.
    farFilterPipeline:       PipelineHandle     // Shares their light.
    probeProjectPipeline:    PipelineHandle     // Projects it on the spherical harmonics.
    verifyPipeline:          PipelineHandle
    tracedOcclusionPipeline: PipelineHandle
    tracedShadowPipeline:    PipelineHandle     // Shadow of the last prepared frame, one of `tracedShadows`.
    tracedShadows:           TraceVariants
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
// - the hierarchical depth, up to four levels per compute pass, its first level also writing the linear
//   depth that the next frame's temporal passes compare against;
// - a guide of each signal resolution in use: the depth, normal and roughness of the pixel each
//   signal texel stands for, which every later pass compares texels with;
// - from the second frame, the test of a camera cut against the depth history, one workgroup,
//   whose flag drops every history of a frame that shows other surfaces than the previous one;
// - the ambient occlusion (GTAO, or rays through the traced scene where the settings ask for them
//   and the frame traces it), at half or full resolution, then a temporal accumulation into its
//   history at full resolution, whose edge-aware upsample also blurs it;
// - the reflections: rays drawn from the GGX distribution of visible normals and traced through
//   the hierarchical depth, a resolve at the resolution of the rays that reuses the rays of
//   neighbors with the ratio estimator and reads the light of the previous frame at the hits, then
//   a temporal accumulation that upsamples it, with clipping in YCoCg;
// - the diffuse light, when asked: the same tracer and resolve with cosine-distributed rays, then
//   the shared temporal pass, whose edge-aware upsample also blurs it. Adaptive gathering
//   traces the scene from surface probes instead and filters across compatible tiles.
//
// Only the temporal passes work at full resolution: everything before them runs at the
// resolution of its signal, and their upsample, weighted by depth and normal, restores the edges.
//
// After the transparent pass, the lit scene color is copied, with its mips, into the history the
// next frame's resolves read; a debug view can replace the displayed image after the output pass.
// Screen rays start on the second frame. Surface probes can trace on the first frame.
#[Swag.NoCopy]
struct ScreenSpaceLighting
{
    using pipelines:        ScreenSpacePipelines
    prepared:               bool
    fogDispatches:          [5] ScreenDispatch
    reflectionHash:         u64
    reflectionAge:          u32
    clearDepth:             f32          // Linear depth of the last clear sample.
    fogBounds:              Vector2      // Depth bounds of the last injected grid.
    fogFrame:               FogFrame     // The fog of the frame declared before its injection.
    fogCompose:             FogComposePass
    fogClock:               Time.Stopwatch      // Time since the previous fogged frame, which the wind moves the medium by.
    fogSeconds:             f32 = -1            // Elapsed fog simulation time. A negative value uses the clock.
    fogDrift:               Vector3             // Distance the wind has carried the medium's noise.
    fogLightRevision:       u64                 // Direct lights used for the last fogged frame.
    fogShadowDepth:         u64                 // Occluder revision of the last shadowed fog frame.
    fogLightResponse:       f32                 // Time to keep the faster light response after an edit.
    fogShadowResponse:      f32                 // Time to keep the faster local shadow response after an occluder edit.
    fogIrradiance:          TextureHandle       // Environment irradiance the fog reads its sky light from.
    fogIrradianceEntry:     Descriptor          // Its descriptor in the texture table.
    fogVolumeBuffer:        BufferHandle        // The fog volumes of the frame, FogVolumeTexels each.
    fogVolumeEntry:         Descriptor          // Its descriptor in the buffer table.
    fogVolumeCapacity:      u64                 // Bytes of the buffer.
    fogVolumeTexels:        Array!{Vector4}     // The fog volumes as uploaded.
    previousFogVolumes:     Array!{FogVolumeSnapshot} // Authored shapes whose old cells can still hold history.
    previousParticleFog:    Array!{Vector4}     // Selected particle spheres whose old cells can still hold history.
    nearestSampler:         SamplerHandle
    linearSampler:          SamplerHandle
    nearest:                Descriptor
    linear:                 Descriptor
    views:                  BufferHandle     // The view record of the frame.
    viewDescriptor:         Descriptor
    dispatches:             Array!{ScreenDispatch}     // Compute passes of the frame, in order, kept between frames.
    litCopy:                TransmissionCopyPass       // Copy of the lit scene into its history.
    debugPass:              ScreenDebugPass
    depthCopy:              ScreenDepthCopyPass     // Depth of the G-buffer into a single-sampled scene color.
    antiAliasing:           ScreenDispatch          // Temporal anti-aliasing of the lit scene color.
    opaqueCopy:             ScreenDispatch          // Copy of the scene color before the transparent pass, for the anti-aliasing.
    wroteMask:              bool     // Last native resolve wrote a reactive mask.
    opaque:                 GraphResource           // That copy; invalid when the frame has no transparent draw.
    gbuffer:                GraphResource           // G-buffer of the frame.
    cut:                    GraphResource           // Camera cut flag of the frame; invalid when the frame does not test it.
    lit:                    GraphResource           // Current image of the lit history.
    previousDepth:          GraphResource           // Previous frame's linear depth, for temporal rejection.
    previousDepthValid:     bool
    history:                struct {occlusion: GraphResource, reflections: GraphResource, diffuse: GraphResource}
    guides:                 [3] GraphResource     // Guides at full rate, half rate and the intermediate occlusion rate.
    probes:                 ScreenProbes          // Probe volume that lights diffuse ray hits, set each frame; none by default.
    occlusionTracing:       ScreenTracing         // The traced scene the ambient occlusion traces, set each frame; none by default.
    tracedOcclusionHistory: bool                  // Whether the previous occlusion used the traced estimator.
    gatherTracing:          ScreenTracing
    meter:                  BufferHandle     // Metered exposure of the previous frame, set each frame; none before the first one.
    meterEntry:             Descriptor
    surfaceCache:           BufferHandle     // Light at the surfaces the gather meets, by world cell, kept from frame to frame.
    surfaceEntry:           Descriptor
    farProbes:              BufferHandle     // Light that comes from far away, by place of the world, as `farprobes.swg` holds it.
    farEntry:               Descriptor
    farSlots:               u32
    farTexels:              u32     // Directions along each side of the map of a probe.
    surfaceFrame:           u32
    claimParity:            u32     // Changes only when a refresh clears the other queue.
    diagnostics:            GraphResource
    shadowToward:           Vector3     // Direction toward the light of the previous traced shadow, whose history a move of the light drops.
    shadowReach:            f32         // Maximum ray distance of the previous traced shadow.
    shadowSinRadius:        f32         // Sine of the previous traced light's angular radius.
}

const SwagScreenSpace = #run swagFile("screenspace.swg", #include("shaders/screenspace.swg"))

// Returns the text of a stage whose function `entry` uses what the screen-space passes share.
//
// Call it through `#run`, as [[shaderText]].
func screenShader(entry, name: string, source: [..] const u8, arguments: [..] const u64 = [])->StageSource
{
    return stageOf(entry, [SwagCommon, SwagScreenSpace, swagFile(name, source)], arguments)
}

// Only the screen resolve and hybrid screen trace need the previous radiance sampler.
const SwagHitHistory = #run swagFile("hithistory.swg", #include("shaders/hithistory.swg"))

private func screenResolveShader(diffuse: u64)->StageSource
{
    let resolve = swagFile("resolve.swg", #include("shaders/resolve.swg"))
    return stageOf("resolveScreenRays", [SwagCommon, SwagScreenSpace, SwagHitHistory, resolve], [diffuse])
}

impl ScreenSpaceLighting
{
    // Formats of the G-buffer: octahedral normal, roughness and metallicity, then motion, previous
    // view depth and the reactive mask of the surface.
    const NormalFormat      = TextureFormat.Rgb10A2
    const MotionFormat      = TextureFormat.Rgba16Float
    const ReflectanceFormat = TextureFormat.Rgba8Srgb

    // Cells of the gather a frame may refresh, as `gathersurface.swg` counts them.
    private const GatherClaims = Shading.GatherClaims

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

    private const DepthCopySwag = #run stageOf("copyDepth", [SwagCommon, SwagDepthCopy])
    private const DebugViewSwag = #run screenShader("showScreenSignal", "debugview.swg", #include("shaders/debugview.swg"))
    const CutShaders            = ShaderSources{compute: #run screenShader("detectCut", "cut.swg", #include("shaders/cut.swg")), name: "cut.comp"}
    const OpaqueCopyShaders     = ShaderSources{compute: #run screenShader("copyOpaque", "opaquecopy.swg", #include("shaders/opaquecopy.swg")), name: "opaquecopy.comp"}
    const TaaShaders            = ShaderSources{compute: #run screenShader("antiAlias", "taa.swg", #include("shaders/taa.swg")), name: "taa.comp"}
    const GuideShaders          = ShaderSources{compute: #run screenShader("writeGuide", "guide.swg", #include("shaders/guide.swg")), name: "guide.comp"}
    const GtaoShaders           = ShaderSources{compute: #run screenShader("traceAmbientOcclusion", "gtao.swg", #include("shaders/gtao.swg")), name: "gtao.comp"}
    const TraceShaders          = ShaderSources{compute: #run traceShader(isDiffuse: false), name: "trace.comp"}
    const ResolveShaders        = ShaderSources{compute: #run screenResolveShader(0), name: "resolve.comp"}
    const HzbShaders            = ShaderSources{compute: #run screenShader("reduceDepth", "hzb.swg", #include("../visibility/shaders/hzb.swg"), [0]), name: "hzb.comp"}

    // The variants of the trace and of the resolve for diffuse light.
    const DiffuseTraceShaders   = ShaderSources{compute: #run traceShader(isDiffuse: true), name: "trace.comp"}
    const DiffuseResolveShaders = ShaderSources{compute: #run screenResolveShader(1), name: "resolve.comp"}

    private const SwagGatherFilter = #run swagFile("gatherfilter.swg", #include("shaders/gatherfilter.swg"))
    const GatherFilterShaders      = ShaderSources{compute: #run stageOf("filterGather", [SwagCommon, SwagScreenSpace, SwagGatherProbe, SwagGatherFilter]), name: "gatherfilter.comp"}
    const ProbeFilterShaders       = ShaderSources{compute: #run stageOf("filterProbes", [SwagCommon, SwagScreenSpace, SwagGatherProbe, SwagGatherFilter]), name: "probefilter.comp"}
    const ProbeProjectShaders      = ShaderSources{compute: #run stageOf("projectProbes", [SwagCommon, SwagScreenSpace, SwagGatherProbe, SwagGatherFilter]), name: "probeproject.comp"}
    private const SwagGatherProbe = #run swagFile("gatherprobe.swg", #include("shaders/gatherprobe.swg"))

    private const SwagFarProbes = #run swagFile("farprobes.swg", #include("shaders/farprobes.swg"))
    private const SwagFarPasses = #run swagFile("farpasses.swg", #include("shaders/farpasses.swg"))
    const FarScheduleShaders    = ShaderSources{compute: #run stageOf("scheduleFarProbes", [SwagCommon, SwagScreenSpace, SwagProbes, SwagGatherProbe, SwagGatherPoint, SwagFarProbes, SwagFarPasses]), name: "farschedule.comp"}
    const FarFilterShaders      = ShaderSources{compute: #run stageOf("filterFarProbes", [SwagCommon, SwagScreenSpace, SwagProbes, SwagGatherProbe, SwagGatherPoint, SwagFarProbes, SwagFarPasses]), name: "farfilter.comp"}
    private const SwagGatherPoint = #run swagFile("gatherpoint.swg", #include("shaders/gatherpoint.swg"))
    const GatherPlaceShaders      = ShaderSources{compute: #run stageOf("placeGather", [SwagCommon, SwagScreenSpace, SwagProbes, SwagGatherProbe, SwagGatherPoint, SwagFarProbes, swagFile("gatherplace.swg", #include("shaders/gatherplace.swg"))]), name: "gatherplace.comp"}

    // The traced occlusion and the traced shadow, for a device without ray queries and for one that has them.
    private const TracedOcclusionSwag: [2] StageSource = [#run occlusionShader(.None), #run occlusionShader(.Top)]
    private const TracedShadowSwag:    [2] StageSource = [#run shadowShader(.None), #run shadowShader(.Top)]

    // The rays of the final gather and the refresh of its cells, then the check of the probes, in the same two variants.
    private const FinalGatherSwag:   [2] StageSource = [#run gatherShader("traceGather", .None), #run gatherShader("traceGather", .TopOnly)]
    private const GatherRefreshSwag: [2] StageSource = [#run gatherShader("refreshGather", .None), #run gatherShader("refreshGather", .TopOnly)]
    private const ProbeVerifySwag:   [2] StageSource = [#run gatherShader("verifyProbes", .None), #run gatherShader("verifyProbes", .Top)]

    private func gatherShader(entry: string, mode: Shading.TraceMode)->StageSource
    {
        let files = [SwagCommon, SwagScreenSpace, SwagProbes, SwagGatherProbe, SwagGatherPoint, SwagFarProbes, RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights,
                     swagFile("gathersurface.swg", #include("shaders/gathersurface.swg")),
                     swagFile("finalgather.swg", #include("shaders/finalgather.swg")),
                     swagFile("probeverify.swg", #include("shaders/probeverify.swg"))]
        return stageOf(entry, files, [cast(u64, mode | .Panes | .Shells)])
    }

    // Returns the final gather, or the refresh of its cells, for the materials of a scene.
    func gatherStage(refresh, hardware: bool, materials: TraceMaterials, factors = false, unlit = false, emitterFactors = false)->TraceStage
    {
        let factorMode = emitterFactors ? Shading.TraceMode.CoverageFactors | .FactorMeshEmitters : (factors ? .CoverageFactors : .None)
        let shading    = unlit ? Shading.TraceMode.UnlitScene : factorMode
        let mode       = (hardware ? Shading.TraceMode.TopOnly : .None) | shading
        var stage   = TraceStage.of(gatherShaders(false, refresh, hardware), mode, .Panes | .Shells, materials)
        if unlit
        {
            stage.name = refresh ? "gatherrefresh.unlit.comp" : "finalgather.unlit.comp"
        }
        else if emitterFactors
        {
            stage.name = refresh ? "gatherrefresh.emitters.factors.comp" : "finalgather.emitters.factors.comp"
        }

        return stage
    }

    // Returns the traced shadow for the materials of a scene.
    func tracedShadowStage(device: IDevice, materials: TraceMaterials)->TraceStage
    {
        return TraceStage.of(tracedShadowShaders(device), device.features().rayQuery ? .Top : .None, .Panes, materials)
    }

    // Returns the stage of a pass that traces for the final gather, for any material.
    func gatherShaders(diagnostics, refresh, hardware: bool)->ShaderSources
    {
        let variant = hardware ? 1_u32 : 0_u32
        if diagnostics
        {
            return {compute: ProbeVerifySwag[variant], name: "probeverify.comp"}
        }

        if refresh
        {
            return {compute: GatherRefreshSwag[variant], name: "gatherrefresh.comp"}
        }

        return {compute: FinalGatherSwag[variant], name: "finalgather.comp"}
    }

    private func occlusionShader(mode: Shading.TraceMode)->StageSource
    {
        let files = [SwagCommon, SwagScreenSpace, RayScene.SwagRays, swagFile("tracedocclusion.swg", #include("shaders/tracedocclusion.swg"))]
        return stageOf("traceOcclusion", files, [cast(u64, mode)])
    }

    private func shadowShader(mode: Shading.TraceMode)->StageSource
    {
        let files = [SwagCommon, SwagScreenSpace, RayScene.SwagRays, RayScene.SwagSurface, swagFile("tracedshadow.swg", #include("shaders/tracedshadow.swg"))]
        return stageOf("traceShadow", files, [cast(u64, mode | .Panes)])
    }

    // Returns the stage of the traced occlusion.
    func tracedOcclusionShaders(device: IDevice)->ShaderSources
    {
        return {compute: TracedOcclusionSwag[device.features().rayQuery ? 1 : 0], name: "tracedocclusion.comp"}
    }

    // Returns the stage of the traced shadow, for any material.
    func tracedShadowShaders(device: IDevice)->ShaderSources
    {
        return {compute: TracedShadowSwag[device.features().rayQuery ? 1 : 0], name: "tracedshadow.comp"}
    }

    // The variants of the temporal filter.
    private const SwagTemporal      = #include("shaders/temporal.swg")
    const OcclusionTemporalShaders  = ShaderSources{compute: #run screenShader("accumulateSignal", "temporal.swg", SwagTemporal, [cast(u64, Shading.TemporalSignal.Occlusion)]), name: "temporal.comp"}
    const ReflectionTemporalShaders = ShaderSources{compute: #run screenShader("accumulateSignal", "temporal.swg", SwagTemporal, [cast(u64, Shading.TemporalSignal.Reflections)]), name: "temporal.comp"}
    const DiffuseTemporalShaders    = ShaderSources{compute: #run screenShader("accumulateSignal", "temporal.swg", SwagTemporal, [cast(u64, Shading.TemporalSignal.Diffuse)]), name: "temporal.comp"}
    const GatherTemporalShaders     = ShaderSources{compute: #run screenShader("accumulateGather", "temporal.swg", SwagTemporal), name: "temporal.comp"}

    private func traceShader(isDiffuse: bool)->StageSource
    {
        let files = [SwagCommon, SwagScreenSpace, SwagProbes, swagFile("trace.swg", #include("shaders/trace.swg"))]
        return stageOf("traceScreenRays", files, [isDiffuse ? 1_u64 : 0])
    }

    private func compute(device: IDevice, shaders: ShaderSources)->PipelineHandle fail
    {
        return try device.createComputePipeline({shaders: shaders, pushConstantBytes: ScreenDispatch.PushConstantBytes})
    }

    // Returns the description of the pass that composes the volumetric fog over the scene.
    func fogComposeDesc()->PipelineDesc
    {
        return {shaders: {vertex: CoverScreenSwag, fragment: FogComposeSwag, name: "volumetricfog.compose"},
                cullMode: .None, depthTest: false, depthWrite: false, blend: .Alpha,
                attachments: {color: .Rgba16Float, samples: 1},
                pushConstantBytes: cast(u32, #sizeof(Shading.FogComposePush))}
    }

    // Returns the description of the pass that copies the depth of a single-sampled frame.
    func depthCopyDesc()->PipelineDesc
    {
        return {shaders: {vertex: CoverScreenSwag, fragment: DepthCopySwag, name: "depthcopy.frag"},
                cullMode: .None,
                depthCompare: .Always,
                colorWrite: false,
                attachments: {color: .Rgba16Float, samples: 1},
                pushConstantBytes: cast(u32, #sizeof(Shading.DepthCopyPush))}
    }

    // Returns the description of the pass that shows a result in place of the frame.
    func debugDesc()->PipelineDesc
    {
        return {shaders: {vertex: CoverScreenSwag, fragment: DebugViewSwag, name: "debugview.frag"},
                cullMode: .None,
                depthTest: false,
                pushConstantBytes: cast(u32, #sizeof(Shading.DebugViewPush))}
    }

    // Prepares the common pipelines. Diagnostic and scene tracing variants compile on demand.
    internal func preparePipelines(device: Gpu.IPipelinePreparation, features: DeviceFeatures)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        func prepare(device: Gpu.IPipelinePreparation, shaders: ShaderSources)
        {
            device.prepareCompute({shaders: shaders, pushConstantBytes: ScreenDispatch.PushConstantBytes})
        }

        prepare(device, HzbShaders)
        prepare(device, CutShaders)
        for variant in FogVariantCount
        {
            prepare(device, fogShaders(variant))
        }

        device.prepareGraphics(fogComposeDesc())
        device.prepareGraphics(depthCopyDesc())
        for shaders in [GuideShaders, TaaShaders, OpaqueCopyShaders, GtaoShaders, OcclusionTemporalShaders, ReflectionTemporalShaders, TraceShaders,
                        ResolveShaders, DiffuseTemporalShaders, DiffuseResolveShaders, DiffuseTraceShaders]
        {
            prepare(device, shaders)
        }

        // The adaptive final gather of `High` and `UltraHigh`: its placement, filter and history. Its traces wait for the
        // materials of a scene ([[prepareGather]]).
        if GlobalIllumination.supports(features)
        {
            prepare(device, GatherPlaceShaders)
            prepare(device, GatherFilterShaders)
            prepare(device, ProbeFilterShaders)
            prepare(device, ProbeProjectShaders)
            prepare(device, FarScheduleShaders)
            prepare(device, FarFilterShaders)
            prepare(device, GatherTemporalShaders)
        }
    }

    // Compiles the common pipelines and creates the samplers and the view buffer, once.
    mtd prepare(device: IDevice) fail
    {
        if .prepared
        {
            return
        }

        if not .hzbPipeline.id
        {
            .hzbPipeline = try compute(device, HzbShaders)
        }

        if not .cutPipeline.id
        {
            .cutPipeline = try compute(device, CutShaders)
        }

        .nearestSampler = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, magFilter: .Nearest, minFilter: .Nearest, mipFilter: .Nearest})
        .linearSampler  = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge})
        .nearest        = try device.createSamplerDescriptor(.nearestSampler)
        .linear         = try device.createSamplerDescriptor(.linearSampler)
        .views          = try device.createBuffer(BufferDesc{size: #sizeof(Shading.ScreenView), usage: .Storage}, [])
        .viewDescriptor = try device.createBufferDescriptor(.views, 0, #sizeof(Shading.ScreenView))
        .prepared       = true
    }

    // Fog is used only when every stage of the selected column layout is ready, but for the stage
    // that marks the pages of virtual shadow maps: without it, the injection marks them itself.
    mtd const fogReady(slices: u32)->bool
    {
        let sharesReach = slices >= FogSharedReachSlices
        for pipeline, i in .fogPipelines where i == FogTilePipeline or fogSharesReach(i) == sharesReach
        {
            if not pipeline.isValid() and i != FogMarkPipeline and i != FogCachedMarkPipeline
            {
                return false
            }
        }

        return .fogComposePipeline.isValid()
    }

    mtd const gatherReady(mode: FinalGatherMode)->bool
    {
        if mode == .Confidence or mode == .VisibilityError
        {
            return .verifyPipeline.isValid()
        }

        return .gatherPipeline.isValid() and
               .gatherPlacementPipeline.isValid() and
               .gatherFilterPipeline.isValid() and
               .probeFilterPipeline.isValid() and
               .probeProjectPipeline.isValid() and
               (not .farProbes.isValid() or .farSchedulePipeline.isValid() and .farFilterPipeline.isValid()) and
               .gatherRefreshPipeline.isValid() and
               .temporalPipelines[cast(u32, ScreenTemporalSignal.Gather)].isValid()
    }

    // Creates the trace of a pass for the materials of a scene, or asks for it, and returns the one to use now.
    private func tracePipeline(device: IDevice, adoption: maybe Gpu.IPipelineAdoption, variants: *TraceVariants, stage: func||()->TraceStage, materials: TraceMaterials, hardware: bool)->PipelineHandle fail
    {
        let pipeline = variants.slot(materials, hardware)
        if not pipeline.isValid()
        {
            let made = stage()
            deref pipeline = try requestComputePipeline(device, adoption, made.sources())
        }

        return variants.find(materials, hardware)
    }

    // A prepared general trace can serve an eligible scene while the material-specific trace builds.
    private func prepareGatherTrace(device: IDevice, adoption: maybe Gpu.IPipelineAdoption,
                                    variants, factorVariants, unlitVariants, emitterVariants: *TraceVariants,
                                    refresh, hardware: bool, materials: TraceMaterials, factors, unlit, emitterFactors: bool)->PipelineHandle fail
    {
        let selected = unlit ? unlitVariants : (emitterFactors ? emitterVariants : (factors ? factorVariants : variants))
        let pipeline = try tracePipeline(device, adoption, selected,
                                         func|refresh, hardware, materials, factors, unlit, emitterFactors|() =>
                                             gatherStage(refresh, hardware, materials, factors, unlit, emitterFactors),
                                         materials, hardware)
        return (factors or unlit or emitterFactors) and not pipeline.isValid() ? variants.find(materials, hardware) : pipeline
    }

    // Starts building the traces of the final gather that `materials` need. The software traversal of a device with ray queries
    // compiles on demand.
    internal func prepareGather(device: *VulkanDevice, materials: TraceMaterials, factors = false, unlit = false, emitterFactors = false)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        if not GlobalIllumination.supports(device.features())
        {
            return
        }

        for refresh in [true, false]
        {
            let stage = gatherStage(refresh, device.features().rayQuery, materials, factors, unlit, emitterFactors)
            device.prepareComputePipeline({shaders: stage.sources(), pushConstantBytes: ScreenDispatch.PushConstantBytes})
        }
    }

    mtd prepareTracedShadow(device: IDevice, materials: TraceMaterials, adoption: maybe Gpu.IPipelineAdoption)->bool fail
    {
        let hardware = device.features().rayQuery
        .tracedShadowPipeline = try tracePipeline(device, adoption, ref .tracedShadows, func|device, materials|() => tracedShadowStage(device, materials), materials, hardware)

        if not .guidePipeline.isValid()
        {
            .guidePipeline = try requestComputePipeline(device, adoption, GuideShaders)
        }

        // The traced shadow and ambient occlusion share the visibility denoiser.
        let temporal = ref .temporalPipelines[cast(u32, ScreenTemporalSignal.Occlusion)]
        if not temporal.isValid()
        {
            deref temporal = try requestComputePipeline(device, adoption, OcclusionTemporalShaders)
        }

        return .tracedShadowPipeline.isValid() and .guidePipeline.isValid() and temporal.isValid()
    }

    // Creates the far probes of the gather, for an image of `pixels`. A larger image, or maps of another size, take a new buffer.
    private mtd prepareFarProbes(device: IDevice, settings: IndirectDiffuseSettings, pixels: u64, adoption: maybe Gpu.IPipelineAdoption) fail
    {
        if settings.farTexels == 0
        {
            .releaseFarProbes(device)
            return
        }

        if not .farSchedulePipeline.isValid()
        {
            .farSchedulePipeline = try requestComputePipeline(device, adoption, FarScheduleShaders)
        }

        if not .farFilterPipeline.isValid()
        {
            .farFilterPipeline = try requestComputePipeline(device, adoption, FarFilterShaders)
        }

        // Neighboring probes of the screen share their far ones: one for two tiles leaves room for those that wait for their reuse.
        let spacing = Math.max(settings.probeSpacing & ~7_u32, 8)
        let texels  = Math.roundUpToPowerOf2(Math.max(settings.farTexels, 8))
        let slots   = Math.roundUpToPowerOf2(Math.max(cast(u32, pixels / (2_u64 * spacing * spacing)), 4096))
        if .farProbes.isValid() and .farTexels == texels and .farSlots >= slots
        {
            return
        }

        .releaseFarProbes(device)

        // The maps hold nothing until a probe has its light: only the counters, the table and the list start empty.
        let tables = (Shading.FarHeader + cast(u64, slots) * (Shading.FarEntryWords + 2)) * 4
        var zeros: Array!{u8}
        zeros.resize(tables)
        .farProbes = try device.createBuffer({size: tables + 12_u64 * slots * texels * texels, usage: .Storage}, zeros.toSlice())
        .farEntry  = try device.createBufferDescriptor(.farProbes, 0, 0)
        .farSlots  = slots
        .farTexels = texels
    }

    private mtd releaseFarProbes(device: IDevice)
    {
        device.destroyDescriptor(.farEntry)
        device.destroyBuffer(.farProbes)
        .farEntry  = {}
        .farProbes = {}
        .farSlots  = 0
        .farTexels = 0
    }

    mtd prepareTracedOcclusion(device: IDevice, adoption: maybe Gpu.IPipelineAdoption)->bool fail
    {
        if not .tracedOcclusionPipeline.isValid()
        {
            .tracedOcclusionPipeline = try requestComputePipeline(device, adoption, tracedOcclusionShaders(device))
        }

        return .tracedOcclusionPipeline.isValid()
    }

    // Cache each optional pipeline independently. Hardware reflections share the
    // temporal resolve even when screen-space rays are disabled. `hardware` selects the final gather
    // that traces the top level of the frame, and `materials` the one that its scene needs.
    // Use the factor-only gather when the scene can be shaded from material constants.
    mtd prepareEffects(device: IDevice, frame: *const RenderSettings, antiAliasing, reflects, opaqueCopy, hardware: bool, materials: TraceMaterials, adoption: maybe Gpu.IPipelineAdoption = null, gatherFactors = false, gatherUnlit = false, gatherEmitterFactors = false, pixels: u64 = 0) fail
    {
        func ensure(device: IDevice, pipeline: *PipelineHandle, shaders: ShaderSources) fail
        {
            if not pipeline.id
            {
                deref pipeline = try ScreenSpaceLighting.compute(device, shaders)
            }
        }

        let settings = ref frame.screenSpace
        if frame.volumetricFog.enabled
        {
            let sharesReach = frame.volumetricFog.slices >= FogSharedReachSlices
            for i in FogVariantCount
            {
                // The column-depth pipeline serves both paths.
                if i != FogTilePipeline and fogSharesReach(i) != sharesReach
                {
                    continue
                }

                if not .fogPipelines[i].isValid()
                {
                    .fogPipelines[i] = try requestComputePipeline(device, adoption, fogShaders(i))
                }
            }

            if not .fogComposePipeline.id
            {
                let desc = fogComposeDesc()
                .fogComposePipeline = adoption ? adoption.adoptGraphicsPipeline(desc) : try device.createPipeline(desc)
            }
        }

        let mode        = settings.diffuse.finalGather
        let diagnostics = mode == .Confidence or mode == .VisibilityError
        if settings.diffuse.enabled and mode != .Off and frame.globalIllumination.enabled
        {
            if not diagnostics
            {
                if not .gatherPlacementPipeline.id
                {
                    .gatherPlacementPipeline = try requestComputePipeline(device, adoption, GatherPlaceShaders)
                }

                if not .gatherFilterPipeline.id
                {
                    .gatherFilterPipeline = try requestComputePipeline(device, adoption, GatherFilterShaders)
                }

                if not .probeFilterPipeline.id
                {
                    .probeFilterPipeline = try requestComputePipeline(device, adoption, ProbeFilterShaders)
                }

                if not .probeProjectPipeline.id
                {
                    .probeProjectPipeline = try requestComputePipeline(device, adoption, ProbeProjectShaders)
                }

                try .prepareFarProbes(device, settings.diffuse, pixels, adoption)
                .gatherRefreshPipeline = try prepareGatherTrace(device, adoption, ref .gatherRefreshes, ref .factorGatherRefreshes,
                                                               ref .unlitGatherRefreshes, ref .emitterFactorRefreshes,
                                                               true, hardware, materials, gatherFactors, gatherUnlit, gatherEmitterFactors)

                // The table holds 131072 uvec4 entries, all free at first, then the counts of the
                // claims and two entries for each of 32768 claims, as `gathersurface.swg` counts them.
                if not .surfaceCache.isValid()
                {
                    const CacheBytes = (131072 + 1 + 2 * GatherClaims) * 16_u64
                    var zeros: Array!{u8}
                    zeros.resize(CacheBytes)
                    .surfaceCache = try device.createBuffer({size: CacheBytes, usage: .Storage}, zeros.toSlice())
                }

                if not .surfaceEntry.isValid()
                {
                    .surfaceEntry = try device.createBufferDescriptor(.surfaceCache, 0, 0)
                }

                let temporal = ref .temporalPipelines[cast(u32, ScreenTemporalSignal.Gather)]
                if not temporal.isValid()
                {
                    deref temporal = try requestComputePipeline(device, adoption, GatherTemporalShaders)
                }
            }

            if not diagnostics
            {
                .gatherPipeline = try prepareGatherTrace(device, adoption, ref .gathers, ref .factorGathers,
                                                         ref .unlitGathers, ref .emitterFactorGathers,
                                                         false, hardware, materials, gatherFactors, gatherUnlit, gatherEmitterFactors)
            }
            else if not .verifyPipeline.id
            {
                .verifyPipeline = try requestComputePipeline(device, adoption, gatherShaders(true, false, device.features().rayQuery))
            }
        }

        if (settings.debugView != .None or diagnostics) and not .debugPipeline.id
        {
            .debugPipeline = try device.createPipeline(debugDesc())
        }

        if frame.samples <= 1
        {
            try .prepareDepthCopy(device)
        }

        if reflects or
           settings.occlusion.enabled or
           settings.reflections.enabled or
           settings.diffuse.enabled
        {
            try ensure(device, ref .guidePipeline, GuideShaders)
        }

        if antiAliasing
        {
            try ensure(device, ref .antiAliasingPipeline, TaaShaders)
        }

        if opaqueCopy
        {
            try ensure(device, ref .opaqueCopyPipeline, OpaqueCopyShaders)
        }

        if settings.occlusion.enabled
        {
            try ensure(device, ref .gtaoPipeline, GtaoShaders)
            try ensure(device, ref .temporalPipelines[cast(u32, ScreenTemporalSignal.Occlusion)], OcclusionTemporalShaders)
        }

        if settings.reflections.enabled or reflects
        {
            try ensure(device, ref .temporalPipelines[cast(u32, ScreenTemporalSignal.Reflections)], ReflectionTemporalShaders)
        }

        if settings.reflections.enabled
        {
            try ensure(device, ref .tracePipelines[0], TraceShaders)
            try ensure(device, ref .resolvePipelines[0], ResolveShaders)
        }

        if settings.diffuse.enabled
        {
            try ensure(device, ref .temporalPipelines[cast(u32, ScreenTemporalSignal.Diffuse)], DiffuseTemporalShaders)
            try ensure(device, ref .resolvePipelines[1], DiffuseResolveShaders)
            if not .tracePipelines[1].id
            {
                .tracePipelines[1] = try compute(device, DiffuseTraceShaders)
            }
        }
    }

    // Releases common and optional pipelines.
    mtd release(device: IDevice)
    {
        func releaseOptional(device: IDevice, pipeline: *PipelineHandle)
        {
            if pipeline.id
            {
                device.destroyPipeline(deref pipeline)
                deref pipeline = {}
            }
        }

        releaseOptional(device, ref .hzbPipeline)
        releaseOptional(device, ref .cutPipeline)
        for ref pipeline in .fogPipelines
        {
            releaseOptional(device, pipeline)
        }

        .gathers.release(device)
        .gatherRefreshes.release(device)
        .factorGathers.release(device)
        .emitterFactorGathers.release(device)
        .factorGatherRefreshes.release(device)
        .emitterFactorRefreshes.release(device)
        .unlitGathers.release(device)
        .unlitGatherRefreshes.release(device)
        .tracedShadows.release(device)
        .gatherPipeline        = {}
        .gatherRefreshPipeline = {}
        releaseOptional(device, ref .fogComposePipeline)
        releaseOptional(device, ref .guidePipeline)
        releaseOptional(device, ref .gtaoPipeline)
        releaseOptional(device, ref .gatherPlacementPipeline)
        releaseOptional(device, ref .gatherFilterPipeline)
        releaseOptional(device, ref .probeFilterPipeline)
        releaseOptional(device, ref .probeProjectPipeline)
        releaseOptional(device, ref .farSchedulePipeline)
        releaseOptional(device, ref .farFilterPipeline)
        releaseOptional(device, ref .verifyPipeline)
        releaseOptional(device, ref .tracedOcclusionPipeline)
        .tracedShadowPipeline = {}
        releaseOptional(device, ref .opaqueCopyPipeline)
        releaseOptional(device, ref .antiAliasingPipeline)
        for ref pipeline in .temporalPipelines
        {
            releaseOptional(device, pipeline)
        }

        for i in 2
        {
            releaseOptional(device, ref .tracePipelines[i])
            releaseOptional(device, ref .resolvePipelines[i])
        }

        releaseOptional(device, ref .debugPipeline)
        releaseOptional(device, ref .depthCopyPipeline)

        // The default view may never have drawn, while a logical view built the pipelines.
        if not .prepared
        {
            return
        }

        device.destroyDescriptor(.nearest)
        device.destroyDescriptor(.linear)
        device.destroyDescriptor(.viewDescriptor)
        device.destroyDescriptor(.fogIrradianceEntry)
        .fogIrradiance      = {}
        .fogIrradianceEntry = {}
        device.destroyDescriptor(.fogVolumeEntry)
        device.destroyBuffer(.fogVolumeBuffer)
        .fogVolumeEntry    = {}
        .fogVolumeBuffer   = {}
        .fogVolumeCapacity = 0
        device.destroySampler(.nearestSampler)
        device.destroySampler(.linearSampler)
        .resetScene(device)
        device.destroyBuffer(.views)
        .prepared = false
    }

    // Drops scene data while keeping the pipelines and samplers available to the next scene.
    mtd resetScene(device: IDevice)
    {
        .fogBounds = {}
        .fogDrift  = {}
        .fogClock.reset()
        .fogLightRevision  = 0
        .fogShadowDepth    = 0
        .fogLightResponse  = 0
        .fogShadowResponse = 0
        .previousParticleFog.clear()
        .previousFogVolumes.clear()
        .reflectionAge  = 0
        .reflectionHash = 0

        device.destroyDescriptor(.surfaceEntry)
        device.destroyBuffer(.surfaceCache)
        .surfaceEntry = {}
        .surfaceCache = {}
        .surfaceFrame = 0
        .claimParity           = 0
        .releaseFarProbes(device)
    }

    // Returns the description of the G-buffer of a frame of `width` by `height` pixels.
    func gbufferDesc(width, height: u32, reflectance: bool, visibility: bool = false)->TargetDesc
    {
        var result = TargetDesc{width: width, height: height, samples: 1, format: NormalFormat, sampled: true, colorCount: reflectance ? 3 : 2, sampledDepth: true}
        result.extraFormats[0] = MotionFormat
        result.extraFormats[1] = ReflectanceFormat
        if visibility
        {
            result.colorCount      = 4
            result.extraFormats[2] = VisibilityPass.Format
        }

        return result
    }

    // Reflections can run without GI. Track the lights, the environment and the other inputs
    // of their light independently of the probe schedule and of camera motion.
    mtd updateReflectionAge(world: *const RenderWorld, environment: *const Shading.EnvironmentConstants, sun: RenderLight, inputs: ReflectionInputs)
    {
        let records = world.lights.records.toSlice()
        let lights  = Swag.makeSlice(cast([*] const u8, records.buffer), records.count * #sizeof(RenderLight))
        let sky     = Swag.makeSlice(cast([*] const u8, environment), #sizeof(Shading.EnvironmentConstants))
        let direct  = Swag.makeSlice(cast([*] const u8, ref sun), #sizeof(RenderLight))
        let others  = Swag.makeSlice(cast([*] const u8, ref inputs), #sizeof(ReflectionInputs))
        let hash    = Hash.xxHash64(lights, Hash.xxHash64(sky, Hash.xxHash64(direct, Hash.xxHash64(others))))
        .reflectionAge  = hash == .reflectionHash ? Math.min(.reflectionAge + 1, 65535) : 0
        .reflectionHash = hash
    }

    // Writes the view record of the frame: `viewProjection` is the jittered transform it draws
    // with, `view` and `projection` the camera's, unjittered.
    mtd writeView(device: IDevice, temporal: *const TemporalState, viewProjection, view, projection: Matrix4x4, eye: Vector3) fail
    {
        var record: Shading.ScreenView
        record.viewProjection         = columnsOf(viewProjection)
        record.inverseViewProjection  = columnsOf(viewProjection.inverted())
        record.view                   = columnsOf(view)
        record.inverseView            = columnsOf(view.inverted())
        record.previousViewProjection = columnsOf(temporal.previousViewProjection)
        record.projection             = [projection.m[0, 0], projection.m[1, 1], projection.m[2, 2], projection.m[3, 2]]
        record.viewport               = [cast(f32, temporal.width), cast(f32, temporal.height), 1 / cast(f32, temporal.width), 1 / cast(f32, temporal.height)]
        record.jitter                 = [temporal.jitter.x, temporal.jitter.y, temporal.previousJitter.x, temporal.previousJitter.y]
        record.camera                 = [eye.x, eye.y, eye.z, cast(f32, temporal.frameIndex % 65536)]
        record.exposure               = [temporal.exposure, temporal.previousExposure, temporal.exposure / Math.max(temporal.previousExposure, 1e-8), .clearDepth]
        record.samplers               = [.nearest.index, .linear.index, cast #bit (u32, .fogBounds.x), cast #bit (u32, .fogBounds.y)]
        record.lens                   = [temporal.lens.x, temporal.lens.y, temporal.previousLens.x, temporal.previousLens.y]
        record.shift                  = [temporal.shift.x, temporal.shift.y, temporal.previousShift.x, temporal.previousShift.y]
        try device.writeBuffer(.views, 0, Swag.makeSlice(cast([*] const u8, ref record), #sizeof(Shading.ScreenView)))
        .clearDepth = record.linearDepth(1)
    }

    // Returns the guide of the signals of `size`, adding its dispatch to `dispatches` the first
    // time this frame needs it.
    mtd guide(graph: *RenderGraph, size: struct {width: u32, height: u32, scale: u32}, dispatches: *Array!{ScreenDispatch})->GraphResource
        where ends dispatches
        where ends graph
    {
        let index = size.scale - 1
        if .guides[index].isValid()
        {
            return .guides[index]
        }

        let name      = size.scale == 1 ? "signal guide" :
                        (size.scale == 2 ? "half-resolution signal guide" : "ambient occlusion guide")
        let result    = graph.createTexture(name, {width: size.width, height: size.height, format: .Rgba32Float, mipmaps: false, storage: true})
        let constants = Shading.GuidePush{view: .viewDescriptor.index, scale: size.scale, size: [size.width, size.height]}
        var dispatch  = ScreenDispatch.of(.guidePipeline, constants, size.width, size.height)
        dispatch.bind(#offsetof(Shading.GuidePush.depth), .gbuffer, .Depth)
        dispatch.bind(#offsetof(Shading.GuidePush.normals), .gbuffer, .Color, 0)
        dispatch.bind(#offsetof(Shading.GuidePush.destination), result, .Storage)
        let pass = graph.addPass(name, .Compute)
        .readGBuffer(graph, pass)
        graph.write(pass, result)
        dispatches.add(dispatch)
        .guides[index] = result
        return result
    }

    // Declares the shared temporal denoiser for `signal`, at full resolution, and returns its
    // history image. A separate depth history rejects samples from a different surface.
    mtd declareTemporal(graph: *RenderGraph, settings: ScreenSpaceSettings, name, lengthName: string, signal, hitDistance: GraphResource, size: struct {width: u32, height: u32, scale: u32}, width, height: u32, kind: ScreenTemporalSignal, previousDepth: GraphResource, depthValid: bool, dispatches: *Array!{ScreenDispatch}, gatherState: struct {current: GraphResource, previous: GraphResource} = {{}, {}}, mirrored: GraphResource = {}, mirroredHistory: struct {current: GraphResource, previous: GraphResource} = {{}, {}})->GraphResource
        where ends dispatches
        where ends graph
    {
        let guide   = .guide(graph, size, dispatches)
        let desc    = TextureDesc{width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true}
        let history = graph.createReprojectedHistory(name, desc)
        var length  = gatherState
        if kind != .Gather
        {
            length = graph.createReprojectedHistory(lengthName, {width: width, height: height, format: .Rg32Float, mipmaps: false, storage: true})
        }

        let valid = depthValid and
                    graph.isHistoryValid(history.previous) and
                    graph.isHistoryValid(length.previous)
        Swag.assert(hitDistance.isValid() == (kind == .Reflections or kind == .Diffuse), "only screen traces carry ray hit distances")
        var temporalFlags = valid ? ScreenTemporalFlags.HistoryValid : ScreenTemporalFlags.None
        if valid and .cut.isValid()
        {
            temporalFlags |= .CutTested
        }

        let constants = Shading.TemporalPush{view: .viewDescriptor.index,
                                             scale: size.scale,
                                             signalSize: [size.width, size.height],
                                             flags: cast(u32, temporalFlags),
                                             blend: settings.temporal.blend,
                                             depthTolerance: settings.temporal.depthTolerance,
                                             clipGamma: settings.temporal.clipGamma,
                                             probeAge: .probes.age,
                                             editAge: kind == .Reflections ? .reflectionAge : (.probes.volume != 0 ? .probes.edited : Swag.U32.Max)}
        var dispatch = ScreenDispatch.of(.temporalPipelines[cast(u32, kind)], constants, width, height)
        if kind == .Gather
        {
            dispatch.groupsX = (width + 15) / 16
        }

        dispatch.bind(#offsetof(Shading.TemporalPush.depth), .gbuffer, .Depth)
        dispatch.bind(#offsetof(Shading.TemporalPush.normals), .gbuffer, .Color, 0)
        dispatch.bind(#offsetof(Shading.TemporalPush.motion), .gbuffer, .Color, 1)
        dispatch.bind(#offsetof(Shading.TemporalPush.current), signal, .Texture)
        dispatch.bind(#offsetof(Shading.TemporalPush.guide), guide, .Texture)
        if hitDistance.isValid()
        {
            dispatch.bind(#offsetof(Shading.TemporalPush.hitDistance), hitDistance, .Texture)
        }

        dispatch.bind(#offsetof(Shading.TemporalPush.destination), history.current, .Storage)
        dispatch.bind(#offsetof(Shading.TemporalPush.historyLengthOutput), length.current, .Storage)
        let pass = graph.addPass(name, .Compute)
        .readGBuffer(graph, pass)
        graph.read(pass, signal)
        graph.read(pass, guide)
        if hitDistance.isValid()
        {
            graph.read(pass, hitDistance)
        }

        if mirrored.isValid()
        {
            dispatch.bind(#offsetof(Shading.TemporalPush.mirrored), mirrored, .Texture)
            dispatch.bind(#offsetof(Shading.TemporalPush.mirroredOutput), mirroredHistory.current, .Storage)
            graph.read(pass, mirrored)
            graph.write(pass, mirroredHistory.current)
            if valid and graph.isHistoryValid(mirroredHistory.previous)
            {
                dispatch.bind(#offsetof(Shading.TemporalPush.previousMirrored), mirroredHistory.previous, .Texture)
                graph.read(pass, mirroredHistory.previous)
            }
        }

        if valid
        {
            dispatch.bind(#offsetof(Shading.TemporalPush.history), history.previous, .Texture)
            dispatch.bind(#offsetof(Shading.TemporalPush.previousDepth), previousDepth, .Texture)
            dispatch.bind(#offsetof(Shading.TemporalPush.previousLength), length.previous, .Texture)
            graph.read(pass, history.previous)
            graph.read(pass, previousDepth)
            graph.read(pass, length.previous)
            if .cut.isValid()
            {
                dispatch.bind(#offsetof(Shading.TemporalPush.cut), .cut, .Texture)
                graph.read(pass, .cut)
            }
        }

        graph.write(pass, history.current)
        graph.write(pass, length.current)
        dispatches.add(dispatch)
        return history.current
    }

    // Declares the screen-space passes of a frame into `graph`, after the pass that wrote
    // `gbuffer`, and returns what the shading reads. `historyValid` says whether the previous
    // frame was drawn the same way, so that the histories hold it.
    mtd declare(graph: *RenderGraph, settings: ScreenSpaceSettings, gbuffer: GraphResource, width, height: u32, historyValid, hybridReflections: bool, viewTextures: [..] const GraphResource = [])->ScreenLightingInputs
        where ends .dispatches
        where ends graph
    {
        // Advance even when the gather is disabled so that re-enabling it rejects stale hits.
        .surfaceFrame = .surfaceFrame == Swag.U32.Max ? 1 : .surfaceFrame + 1
        .dispatches.clear()
        .gbuffer = gbuffer
        .guides  = [{}, {}, {}]
        .cut     = {}
        .opaque  = {}
        let view   = .viewDescriptor.index
        var result = ScreenLightingInputs{sampler: .linear.index}

        // The histories of the previous frame: its linear depth, and its lit scene, which the
        // resolves read at the hits of the rays.
        let linearDepth = graph.createReprojectedHistory("linear depth", {width: width, height: height, format: .R32Float, mipmaps: false, storage: true})
        let depthValid  = historyValid and graph.isHistoryValid(linearDepth.previous)
        .previousDepth      = linearDepth.previous
        .previousDepthValid = depthValid

        // The hybrid reflection shader samples level zero. Screen-space resolves
        // need coarser levels, including when diffuse tracing runs alongside it.
        .lit = {}
        var previousLit: GraphResource
        .diagnostics = {}
        let gather            = .gatherTracing.active and .probes.volume != 0
        let screenReflections = settings.reflections.enabled and not hybridReflections
        let screenDiffuse     = settings.diffuse.enabled and not gather
        if settings.reflections.enabled or screenDiffuse
        {
            let lit = graph.createReprojectedHistory("lit scene", {width: width, height: height, format: .Rgba16Float,
                                                                  mipmaps: screenReflections or screenDiffuse, renderable: true})
            .lit = lit.current
            if depthValid and graph.isHistoryValid(lit.previous)
            {
                previousLit = lit.previous
            }
        }

        // Without rays the same shader writes only linear depth, covering the
        // viewport exactly instead of padding it to powers of two.
        var hzb: GraphResource
        var layout = HzbLayout{(width + 1) / 2, (height + 1) / 2, 0}
        if previousLit.isValid()
        {
            layout = HzbLayout.of(width, height)
            hzb    = graph.createTexture("hierarchical depth", {width: layout.width, height: layout.height, format: .Rg32Float, mipmaps: true, levels: layout.levels, storage: true})
        }

        var level = 0_u32
        for
        {
            let size      = layout.levelSize(level)
            let levels    = Math.min(layout.levels - level, 4)
            var constants = Shading.HzbPush{view: view, level: level, levels: levels, size: [size.width, size.height]}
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
            for i in levels
            {
                dispatch.bind(#offsetof(Shading.HzbPush.destination) + i * #sizeof(u32), hzb, .Storage, level + i)
            }

            let pass = graph.addPass(hzb.isValid() ? "hierarchical depth" : "linear depth", .Compute)
            if level == 0
            {
                dispatch.bind(#offsetof(Shading.HzbPush.depth), gbuffer, .Depth)
                dispatch.bind(#offsetof(Shading.HzbPush.linear), linearDepth.current, .Storage)
                graph.use(pass, gbuffer, .DepthRead)
                graph.write(pass, linearDepth.current)
            }
            else
            {
                dispatch.bind(#offsetof(Shading.HzbPush.source), hzb, .Storage, level - 1)
            }

            if hzb.isValid()
            {
                graph.write(pass, hzb)
            }

            .dispatches.add(dispatch)
            level += levels
            if level >= layout.levels
            {
                break
            }
        }

        result.depthPyramid = hzb
        result.previousLit  = previousLit

        // A camera cut, told from the depth history, drops every history of the frame.
        if depthValid
        {
            .declareCut(graph, settings, linearDepth.previous)
        }

        if settings.occlusion.enabled
        {
            result.occlusion = .declareOcclusion(graph, settings, width, height, linearDepth.previous, depthValid)
        }

        if previousLit.isValid() and screenReflections
        {
            let traced = settings.reflections
            let trace  = Shading.ScreenTracePush{view: view, iterations: traced.iterations, maxRoughness: traced.maxRoughness, thickness: traced.thickness, distance: traced.distance}
            result.reflections = .declareTraced(graph, settings, "reflections", "reflection history length", 0, trace, traced.resolution, traced.samples, hzb, layout.levels, width, height, previousLit, linearDepth.previous, false)
        }

        if gather
        {
            let gathered = .declareGather(graph, settings, width, height, viewTextures)
            result.diffuse     = gathered.radiance
            result.gatherState = gathered.state
            result.gatherMirrored = gathered.mirrored
        }
        else if previousLit.isValid() and screenDiffuse
        {
            let traced = settings.diffuse
            let trace  = Shading.ScreenTracePush{view: view, iterations: traced.iterations, maxRoughness: 1, thickness: traced.thickness, distance: traced.distance}
            result.diffuse = .declareTraced(graph, settings, "indirect diffuse", "indirect diffuse history length", 1, trace, traced.resolution, traced.samples, hzb, layout.levels, width, height, previousLit, linearDepth.previous, true)
        }

        .history = {result.occlusion, result.reflections, result.diffuse}
        return result
    }

    // Creates the pipeline that copies a depth image into a single-sampled scene color, once.
    mtd prepareDepthCopy(device: IDevice) fail
    {
        if not .depthCopyPipeline.id
        {
            .depthCopyPipeline = try device.createPipeline(depthCopyDesc())
        }
    }

    // Declares the copy of the depth of `gbuffer`, or of another single-sampled target drawn
    // with the same transform such as the visibility buffer, into `sceneColor`, a
    // single-sampled target, in place of a depth prepass; returns the recorder to add.
    mtd declareDepthCopy(graph: *RenderGraph, gbuffer, sceneColor: GraphResource)->*ScreenDepthCopyPass
        where ends graph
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
    // frame was drawn the same way; `jitterPhases` is the length of the jitter sequence, which a
    // thin-feature lock lasts.
    mtd declareAntiAliasing(graph: *RenderGraph, settings: ScreenSpaceSettings, sceneColor: GraphResource, width, height: u32, historyValid: bool, jitterPhases: u32)->GraphResource
        where ends graph
    {
        let desc    = TextureDesc{width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true}
        let history = graph.createReprojectedHistory("anti-aliased scene", desc)
        let samples = graph.createReprojectedHistory("anti-aliasing samples", desc)
        let valid   = historyValid and
                      .previousDepthValid and
                      graph.isHistoryValid(history.previous) and
                      graph.isHistoryValid(samples.previous)
        var flags = valid ? Shading.AntiAliasingFlags.HistoryValid : .None
        if .cut.isValid()
        {
            flags |= .CutTested
        }

        // The reactive mask of the transparent draws, kept for the next frame.
        let response = settings.antiAliasing.transparencyResponse
        let reactive = .opaque.isValid() and response > 0
        var mask: struct {current: GraphResource, previous: GraphResource}

        // The last transparent draw may have left the viewport. Read the
        // previous mask once more, without producing a new one or copying color.
        if reactive or (valid and response > 0 and .wroteMask)
        {
            mask = graph.createReprojectedHistory("anti-aliasing reactive mask", {width: width, height: height, format: .Rgba8, mipmaps: false, storage: true})
            if reactive
            {
                flags |= .Reactive
            }

            if valid and graph.isHistoryValid(mask.previous)
            {
                flags |= .PreviousReactive
            }
        }

        .wroteMask = reactive
        let constants = Shading.AntiAliasingPush{view: .viewDescriptor.index,
                                                 blend: Math.clamp(settings.antiAliasing.blend, 0.01, 1),
                                                 clipGamma: settings.antiAliasing.clipGamma,
                                                 depthTolerance: settings.temporal.depthTolerance,
                                                 flags: flags,
                                                 response: response,
                                                 lockDecay: 1.0 / cast(f32, Math.max(jitterPhases, 1))}
        .antiAliasing = ScreenDispatch.of(.antiAliasingPipeline, constants, width, height)
        .antiAliasing.bind(#offsetof(Shading.AntiAliasingPush.color), sceneColor, .Color, 0)
        .antiAliasing.bind(#offsetof(Shading.AntiAliasingPush.depth), .gbuffer, .Depth)
        .antiAliasing.bind(#offsetof(Shading.AntiAliasingPush.motion), .gbuffer, .Color, 1)
        .antiAliasing.bind(#offsetof(Shading.AntiAliasingPush.destination), history.current, .Storage)
        .antiAliasing.bind(#offsetof(Shading.AntiAliasingPush.samplesOut), samples.current, .Storage)
        let pass = graph.addPass("anti-aliasing", .Compute)
        .readGBuffer(graph, pass)
        graph.read(pass, sceneColor)
        graph.write(pass, samples.current)
        if valid
        {
            .antiAliasing.bind(#offsetof(Shading.AntiAliasingPush.history), history.previous, .Texture)
            .antiAliasing.bind(#offsetof(Shading.AntiAliasingPush.samples), samples.previous, .Texture)
            graph.read(pass, samples.previous)
            .antiAliasing.bind(#offsetof(Shading.AntiAliasingPush.previousDepth), .previousDepth, .Texture)
            graph.read(pass, history.previous)
            graph.read(pass, .previousDepth)
        }

        if .cut.isValid()
        {
            .antiAliasing.bind(#offsetof(Shading.AntiAliasingPush.cut), .cut, .Texture)
            graph.read(pass, .cut)
        }

        if reactive
        {
            .antiAliasing.bind(#offsetof(Shading.AntiAliasingPush.opaque), .opaque, .Texture)
            .antiAliasing.bind(#offsetof(Shading.AntiAliasingPush.reactiveOut), mask.current, .Storage)
            graph.read(pass, .opaque)
            graph.write(pass, mask.current)
        }

        if flags.has(.PreviousReactive)
        {
            .antiAliasing.bind(#offsetof(Shading.AntiAliasingPush.reactive), mask.previous, .Texture)
            graph.read(pass, mask.previous)
        }

        graph.write(pass, history.current)
        return history.current
    }

    // Declares the copy of `sceneColor`, a target declared with descriptors, that the
    // anti-aliasing compares with to tell the pixels the transparent draws change, before the
    // transparent pass; returns the recorder to add.
    mtd declareOpaqueCopy(graph: *RenderGraph, sceneColor: GraphResource, width, height: u32)->*ScreenDispatch
        where ends graph
    {
        .opaque     = graph.createTexture("opaque scene", {width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true})
        .opaqueCopy = ScreenDispatch.of(.opaqueCopyPipeline, Shading.OpaqueCopyPush{size: [width, height]}, width, height)
        .opaqueCopy.bind(#offsetof(Shading.OpaqueCopyPush.color), sceneColor, .Color, 0)
        .opaqueCopy.bind(#offsetof(Shading.OpaqueCopyPush.destination), .opaque, .Storage)
        let pass = graph.addPass("opaque scene copy", .Compute)
        graph.read(pass, sceneColor)
        graph.write(pass, .opaque)
        return ref .opaqueCopy
    }

    // Declares the copy of the lit scene color into the history the next frame's resolves read,
    // after every pass that draws the scene color; returns the recorder to add.
    mtd declareLitCopy(graph: *RenderGraph, pipeline: PipelineHandle, sceneColor: GraphResource)->*TransmissionCopyPass
        where ends graph
    {
        let lit = ref graph.resources[.lit.id - 1]
        .litCopy = TransmissionCopyPass{pipeline: pipeline, sceneColor: sceneColor, copy: .lit, gbuffer: .gbuffer,
                                        baseLevelOnly: not lit.textureDesc.mipmaps}
        let pass = graph.addPass("lit scene copy")
        graph.read(pass, sceneColor)
        graph.read(pass, .gbuffer)
        graph.write(pass, .lit)
        return ref .litCopy
    }

    // Declares the shadow of one directional light traced through the scene of `tracing`, after
    // `declare`, with the rays of `settings`, and returns its denoised history at `width` by
    // `height`: the linear depth of each pixel in R, and the share of the light its casters leave
    // in A.
    mtd declareTracedShadow(graph: *RenderGraph, screen: ScreenSpaceSettings, settings: TracedShadowSettings, tracing: ScreenShadowTracing, width, height: u32, viewTextures: [..] const GraphResource = [])->GraphResource
        where ends .dispatches
        where ends graph
    {
        let size      = signalSize(settings.resolution, width, height)
        let reach     = Math.max(settings.distance, 0)
        let raw       = graph.createTexture("traced shadow", {width: size.width, height: size.height, format: .Rgba16Float, mipmaps: false, storage: true})
        let constants = Shading.TracedShadowPush{scene: tracing.scene, view: .viewDescriptor.index,
                                                 size: size.width | (size.height << 16),
                                                 rays: Math.clamp(settings.rays, 1, 16) | (size.scale << 8),
                                                 reach: reach,
                                                 toward: [tracing.toward.x, tracing.toward.y, tracing.toward.z, tracing.sinRadius]}
        var dispatch = ScreenDispatch.of(.tracedShadowPipeline, constants, size.width, size.height)
        dispatch.bind(#offsetof(Shading.TracedShadowPush.depth), .gbuffer, .Depth)
        dispatch.bind(#offsetof(Shading.TracedShadowPush.normals), .gbuffer, .Color, 0)
        dispatch.bind(#offsetof(Shading.TracedShadowPush.destination), raw, .Storage)
        let pass = graph.addPass("traced shadow", .Compute)
        readViewTextures(graph, pass, viewTextures)
        .readGBuffer(graph, pass)
        if tracing.top.isValid()
        {
            graph.read(pass, tracing.top)
        }

        graph.write(pass, raw)
        .dispatches.add(dispatch)

        // A reach or radius edit changes visibility even when the light stands still.
        // For a direction change, keep the accumulation as long as the disks still overlap
        // within one radius, or within a milliradian for a point-like disk.
        let moved   = .shadowToward.dot(tracing.toward) < Math.cos(Math.max(Math.asin(Math.clamp(tracing.sinRadius, 0, 1)), 0.001))
        let changed = reach != .shadowReach or tracing.sinRadius != .shadowSinRadius
        .shadowToward    = tracing.toward
        .shadowReach     = reach
        .shadowSinRadius = tracing.sinRadius
        let valid = .previousDepthValid and not moved and not changed
        return .declareTemporal(graph, screen, "traced shadow history", "traced shadow history length", raw, {}, size, width, height, .Occlusion, .previousDepth, valid, ref .dispatches)
    }

    // Declares the pass that shows `settings.debugView` over `display`, after the output pass;
    // returns the recorder to add, or null when the view shows nothing the frame computed.
    mtd declareDebug(graph: *RenderGraph, settings: ScreenSpaceSettings, display: GraphResource, width, height: u32, exposure: f32, background: Vector4)->maybe *ScreenDebugPass
        where ends graph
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

        case .Normals, .Roughness, .Clusters:
            source = .gbuffer
            kind   = .Color

        default:
            break
        }

        if .diagnostics.isValid()
        {
            source = .diagnostics
            kind   = .Texture
        }

        if not source.isValid()
        {
            return null
        }

        .debugPass = ScreenDebugPass{pipeline: .debugPipeline, display: display, source: source, kind: kind, color: color, background: background}
        .debugPass.constants = Shading.DebugViewPush{mode: .diagnostics.isValid() ? 9 : cast(u32, settings.debugView) - 1,
                                                     nearest: .nearest.index,
                                                     exposure: exposure,
                                                     size: [cast(f32, width), cast(f32, height)],
                                                     range: settings.motionRange}
        let pass = graph.addPass("screen-space debug view")
        graph.read(pass, source)
        graph.use(pass, display, .ColorTarget, replaces: true)
        return ref .debugPass
    }
}

// Minimum samples across the shorter axis of a reduced lighting signal.
private const MinSignalEdge = 480_u32

// Half-rate signals alternate the four pixels of a block. Keep all pixels
// when that pattern would leave fewer samples than the minimum.
func signalSize(resolution: ScreenSpaceResolution, width, height: u32)->struct {width: u32, height: u32, scale: u32}
{
    if resolution == .Half and (Math.min(width, height) + 1) / 2 >= MinSignalEdge
    {
        return {(width + 1) / 2, (height + 1) / 2, 2}
    }

    return {width, height, 1}
}

// Cap each axis at the minimum between full and half rate. Shrinking either dimension can
// never increase the sample count, even when a window changes aspect ratio.
func occlusionSignalSize(resolution: ScreenSpaceResolution, width, height: u32)->struct {width: u32, height: u32, scale: u32}
{
    if resolution != .Half
    {
        return {width, height, 1}
    }

    let halfWidth  = (width + 1) / 2
    let halfHeight = (height + 1) / 2
    let columns    = Math.clamp(MinSignalEdge, halfWidth, width)
    let rows       = Math.clamp(MinSignalEdge, halfHeight, height)
    if columns == width and rows == height
    {
        return {columns, rows, 1}
    }

    let scale = columns == halfWidth and rows == halfHeight ? 2 : Shading.FractionalSignalScale
    return {columns, rows, scale}
}

// Reflection presets use their selected ray rate at every viewport size.
func reflectionSignalSize(resolution: ScreenSpaceResolution, width, height: u32)->struct {width: u32, height: u32, scale: u32}
{
    if resolution == .Half
    {
        return {(width + 1) / 2, (height + 1) / 2, 2}
    }

    return {width, height, 1}
}

// Glass and transparent visibility sample normalized coordinates. Their grid
// can stop between quarter and full rate without changing the sampling pattern.
func transparentSignalSize(resolution: ScreenSpaceResolution, width, height: u32)->struct {columns: u32, rows: u32}
{
    let step    = resolution == .Full ? 2_u32 : 4_u32
    let edge    = Math.min(width, height)
    let scale   = Math.max(1.0_f32 / step, Math.min(1.0_f32, cast(f32, MinSignalEdge) / Math.max(edge, 1)))
    let columns = Math.min(width, cast(u32, Math.round(width * scale)))
    let rows    = Math.min(height, cast(u32, Math.round(height * scale)))
    return {Math.min(columns, 960), Math.min(rows, 540)}
}

private impl ScreenSpaceLighting
{
    // Declares a pass that reads the G-buffer's color images and depth.
    mtd readGBuffer(graph: *RenderGraph, pass: GraphPass)
    {
        graph.read(pass, .gbuffer)
        graph.use(pass, .gbuffer, .DepthRead)
    }

    // Declares the test of a camera cut against the previous frame's linear depth, which writes
    // the cut flag of the frame (`.cut`) that the temporal passes and the anti-aliasing read.
    mtd declareCut(graph: *RenderGraph, settings: ScreenSpaceSettings, previousDepth: GraphResource)
    {
        .cut = graph.createTexture("camera cut", {width: 1, height: 1, format: .R32Float, mipmaps: false, storage: true})
        let constants = Shading.CutPush{view: .viewDescriptor.index, depthTolerance: settings.temporal.depthTolerance}
        var dispatch  = ScreenDispatch.of(.cutPipeline, constants, 1, 1)
        dispatch.bind(#offsetof(Shading.CutPush.depth), .gbuffer, .Depth)
        dispatch.bind(#offsetof(Shading.CutPush.motion), .gbuffer, .Color, 1)
        dispatch.bind(#offsetof(Shading.CutPush.previousDepth), previousDepth, .Texture)
        dispatch.bind(#offsetof(Shading.CutPush.destination), .cut, .Storage)
        let pass = graph.addPass("camera cut", .Compute)
        .readGBuffer(graph, pass)
        graph.read(pass, previousDepth)
        graph.write(pass, .cut)
        .dispatches.add(dispatch)
    }

    // Declares the ambient occlusion: horizon search or traced rays, then the accumulation, whose upsample
    // blurs it.
    mtd declareOcclusion(graph: *RenderGraph, settings: ScreenSpaceSettings, width, height: u32, previousDepth: GraphResource, depthValid: bool)->GraphResource
    {
        let size      = occlusionSignalSize(settings.occlusion.resolution, width, height)
        let raw       = graph.createTexture("ambient occlusion", {width: size.width, height: size.height, format: .Rgba16Float, mipmaps: false, storage: true})
        let occlusion = settings.occlusion
        let dispatch  = .occlusionTracing.active ? .tracedOcclusion(occlusion, raw, size) : .horizonOcclusion(occlusion, raw, size)
        let pass      = graph.addPass(.occlusionTracing.active ? "traced occlusion" : "ambient occlusion", .Compute)
        .readGBuffer(graph, pass)
        if .occlusionTracing.top.isValid()
        {
            graph.read(pass, .occlusionTracing.top)
        }

        graph.write(pass, raw)
        .dispatches.add(dispatch)

        // The two estimators encode different bent normals. Start a new accumulation on a switch.
        let historyValid = depthValid and .tracedOcclusionHistory == .occlusionTracing.active
        .tracedOcclusionHistory = .occlusionTracing.active
        return .declareTemporal(graph, settings, "ambient occlusion history", "ambient occlusion history length", raw, {}, size, width, height, .Occlusion, previousDepth, historyValid, ref .dispatches)
    }

    // Returns the dispatch that searches the horizons of the ambient occlusion `raw`, of `size`, in
    // the depth of the G-buffer.
    mtd horizonOcclusion(occlusion: AmbientOcclusionSettings, raw: GraphResource, size: struct {width: u32, height: u32, scale: u32})->ScreenDispatch
    {
        let constants = Shading.GtaoPush{view: .viewDescriptor.index,
                                         size: [size.width, size.height],
                                         scale: size.scale,
                                         slices: Math.max(occlusion.slices, 1),
                                         steps: Math.max(occlusion.steps, 1),
                                         radius: occlusion.radius,
                                         falloff: Math.clamp(occlusion.falloff, 0.01, 1),
                                         power: occlusion.power}
        var result = ScreenDispatch.of(.gtaoPipeline, constants, size.width, size.height)
        result.bind(#offsetof(Shading.GtaoPush.depth), .gbuffer, .Depth)
        result.bind(#offsetof(Shading.GtaoPush.normals), .gbuffer, .Color, 0)
        result.bind(#offsetof(Shading.GtaoPush.destination), raw, .Storage)
        return result
    }

    // Returns the dispatch that traces the ambient occlusion `raw`, of `size`, through the traced
    // scene, in the layout of `shaders/tracedocclusion.swg`.
    mtd tracedOcclusion(occlusion: AmbientOcclusionSettings, raw: GraphResource, size: struct {width: u32, height: u32, scale: u32})->ScreenDispatch
    {
        let constants = Shading.TracedOcclusionPush{scene: .occlusionTracing.scene, view: .viewDescriptor.index, radius: occlusion.radius,
                                                    size: size.width | (size.height << 16),
                                                    falloff: Math.clamp(occlusion.falloff, 0.01, 1),
                                                    rays: Math.clamp(occlusion.rays, 1, 255) | (size.scale << 8)}
        var result = ScreenDispatch.of(.tracedOcclusionPipeline, constants, size.width, size.height)
        result.bind(#offsetof(Shading.TracedOcclusionPush.depth), .gbuffer, .Depth)
        result.bind(#offsetof(Shading.TracedOcclusionPush.normals), .gbuffer, .Color, 0)
        result.bind(#offsetof(Shading.TracedOcclusionPush.destination), raw, .Storage)
        return result
    }

    // The diagnostic pass evaluates each receiver directly. The adaptive passes place the probes of the jittered tiles, including the
    // partial ones on both edges, trace their rays, share their light between neighbors, then light the pixels. See gatherprobe.swg.
    // The shading pass reads the filtered radiance and its temporal state together.
    mtd declareGather(graph: *RenderGraph, settings: ScreenSpaceSettings, width, height: u32, viewTextures: [..] const GraphResource)->struct {radiance: GraphResource, state: GraphResource, mirrored: GraphResource}
    {
        let mode      = settings.diffuse.finalGather
        let verify    = mode != .Adaptive
        let size      = signalSize(verify ? .Full : settings.diffuse.resolution, width, height)
        let name      = verify ? "probe visibility diagnostics" : "adaptive final gather"
        let raw       = graph.createTexture(name, {width: size.width, height: size.height, format: .Rgba16Float, mipmaps: false, storage: true})
        let scene     = .gatherTracing.scene
        let spacing   = Math.max(settings.diffuse.probeSpacing & ~7_u32, 8)
        let layout    = size.scale | (spacing << 8)
        var constants = Shading.GatherPush{scene: scene.geometry, world: scene.world, lights: scene.lights,
                                           pass: [.viewDescriptor.index, 0, 0, .probes.volume],
                                           params: verify ? cast(Shading.U32x4, [.probes.data, 0, cast(u32, mode), 0]) : [0, layout, .probes.data, 0]}
        // What the placement, the rays and the far probes share beyond it: the frame of the cells and the far probes.
        let hasFar = not verify and .farProbes.isValid()
        if hasFar
        {
            let tiles = .farTexels * .farTexels / 64
            constants.meter = [0, .farEntry.index, cast(u32, Math.trailingZeros(.farSlots)) | (.farTexels << 8),
                               Math.clamp(settings.diffuse.farBudget, 1, .farSlots / tiles)]
        }

        let pipeline = verify ? .verifyPipeline : .gatherPipeline
        var dispatch = ScreenDispatch.of(pipeline, constants, width, height)
        dispatch.bind(#offsetof(Shading.GatherPush.pass) + 4, .gbuffer, .Depth)
        dispatch.bind(#offsetof(Shading.GatherPush.pass) + 8, .gbuffer, .Color, 0)
        if verify
        {
            let pass = graph.addPass(name, .Compute)
            readViewTextures(graph, pass, viewTextures)
            .readGBuffer(graph, pass)
            if .gatherTracing.top.isValid()
            {
                graph.read(pass, .gatherTracing.top)
            }

            graph.read(pass, .probes.resources.irradiance)
            graph.read(pass, .probes.resources.visibility)
            graph.read(pass, .probes.resources.data)
            graph.write(pass, raw)
            dispatch.bind(#offsetof(Shading.GatherPush.params) + 4, raw, .Storage)
            .dispatches.add(dispatch)
            .diagnostics = raw
            return {{}, {}, {}}
        }

        let state = graph.createReprojectedHistory("gather history length", {width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true})
        let tilesX = (width + spacing - 1) / spacing + 1
        let tilesY = (height + spacing - 1) / spacing + 1
        const Extra        = #offsetof(Shading.GatherPush.extra)
        const History      = #offsetof(Shading.GatherPush.history)
        const ProbeColumns = cast(u32, Shading.GatherTileProbes)
        const MapTexels    = cast(u32, Shading.GatherProbeTexels)
        const Coefficients = cast(u32, Shading.GatherIrradianceTexels)
        let lightDesc  = TextureDesc{width: tilesX * 2 * MapTexels, height: tilesY * 2 * MapTexels, format: .Rgba16Float, mipmaps: false, storage: true}
        let recordDesc = TextureDesc{width: tilesX * ProbeColumns, height: tilesY * cast(u32, Shading.GatherRecordRows), format: .Rgba32Float, mipmaps: false, storage: true}
        let atlas      = graph.createReprojectedHistory("screen probe history", lightDesc)
        let records    = graph.createReprojectedHistory("screen probe records", recordDesc)

        let placement     = graph.addPass("screen probe placement", .Compute)
        var prepareProbes = ScreenDispatch.of(.gatherPlacementPipeline, constants, width, height)
        prepareProbes.groupsX = tilesX
        prepareProbes.groupsY = tilesY
        prepareProbes.bind(#offsetof(Shading.GatherPush.pass) + 4, .gbuffer, .Depth)
        prepareProbes.bind(#offsetof(Shading.GatherPush.pass) + 8, .gbuffer, .Color, 0)
        prepareProbes.bind(#offsetof(Shading.GatherPush.params), records.current, .Storage)
        prepareProbes.constants[Extra / 4 + 2] = .surfaceFrame
        .readGBuffer(graph, placement)
        graph.read(placement, .probes.resources.irradiance)
        graph.read(placement, .probes.resources.visibility)
        graph.read(placement, .probes.resources.data)
        graph.write(placement, records.current)
        let far: GraphResource = hasFar ? graph.importBuffer("far probes", .farProbes) : {}
        if hasFar
        {
            graph.write(placement, far)
        }

        .dispatches.add(prepareProbes)

        // The cells belong to the world: they outlive the histories of the screen, as when the view changes its size.
        .claimParity ^= 2
        let cellsKept = cast(u32, .previousDepthValid or .probes.age > 1)
        let cells     = graph.importBuffer("gather surface cache", .surfaceCache)
        dispatch.constants[Extra / 4 + 1] = .surfaceEntry.index
        dispatch.constants[Extra / 4 + 2] = .surfaceFrame
        dispatch.constants[Extra / 4 + 3] = .claimParity | cellsKept
        if hasFar
        {
            .declareFarProbes(graph, dispatch, far, cells, constants.meter.w, viewTextures)
        }

        dispatch.groupsX = tilesX * ProbeColumns
        dispatch.groupsY = tilesY
        let pass = graph.addPass(name, .Compute)
        if hasFar
        {
            graph.read(pass, far)
        }

        readViewTextures(graph, pass, viewTextures)
        .readGBuffer(graph, pass)
        if .gatherTracing.top.isValid()
        {
            graph.read(pass, .gatherTracing.top)
        }

        graph.read(pass, .probes.resources.irradiance)
        graph.read(pass, .probes.resources.visibility)
        graph.read(pass, .probes.resources.data)

        // Importing the persistent buffer orders storage reads and writes across dispatches, including frames in flight.
        if graph.resources[.gbuffer.id - 1].desc.colorCount >= 3
        {
            dispatch.bind(Extra, .gbuffer, .Color, 2)
        }

        graph.write(pass, cells)

        if .meter.isValid()
        {
            dispatch.constants[#offsetof(Shading.GatherPush.meter) / 4] = .meterEntry.index
            graph.read(pass, graph.importBuffer("exposure", .meter))
        }

        // The light of the previous probes aims the rays.
        if .previousDepthValid and
           graph.isHistoryValid(atlas.previous) and
           graph.isHistoryValid(records.previous)
        {
            dispatch.constants[History / 4 + 3] = Shading.GatherHistoryValid
            dispatch.bind(History, atlas.previous, .Texture)
            dispatch.bind(#offsetof(Shading.GatherPush.params) + 12, records.previous, .Texture)
            graph.read(pass, atlas.previous)
            graph.read(pass, records.previous)
            if .cut.isValid()
            {
                dispatch.constants[History / 4 + 3] |= Shading.GatherCutTested
                dispatch.bind(History + 8, .cut, .Texture)
                graph.read(pass, .cut)
            }
        }

        var light = graph.createTexture("screen probe light", lightDesc)
        dispatch.bind(History + 4, light, .Storage)
        graph.write(pass, light)
        dispatch.bind(#offsetof(Shading.GatherPush.params), records.current, .Texture)
        graph.read(pass, records.current)
        .dispatches.add(dispatch)

        // The cells the rays claimed are refreshed together, one claim a lane: a ray that lit a
        // cell on its way held back the other rays of its thread.
        for turn in Shading.GatherTurns
        {
            let refreshPass = graph.addPass("gather cell refresh", .Compute)
            readViewTextures(graph, refreshPass, viewTextures)
            if .gatherTracing.top.isValid()
            {
                graph.read(refreshPass, .gatherTracing.top)
            }

            graph.read(refreshPass, .probes.resources.irradiance)
            graph.read(refreshPass, .probes.resources.visibility)
            graph.read(refreshPass, .probes.resources.data)
            graph.write(refreshPass, cells)
            var refresh = ScreenDispatch.of(.gatherRefreshPipeline, constants, width, height)
            refresh.constants[Extra / 4 + 1] = .surfaceEntry.index
            refresh.constants[Extra / 4 + 2] = .surfaceFrame
            refresh.constants[Extra / 4 + 3] = .claimParity | (turn == 0 ? cellsKept : 1) | (turn << Shading.GatherTurnShift)
            refresh.groupsX                  = GatherClaims / 64
            refresh.groupsY                  = 1
            .dispatches.add(refresh)
        }

        // Share the light between neighbors. Each pass widens the reach of the one before, and the last one leaves the light that aims
        // the rays of the next frame.
        const FilterPasses = 3_u32
        let filterConstants: [9] u32 = [.viewDescriptor.index, 0, 0, 0, 0, 0, layout, 0, 0]
        for i in FilterPasses
        {
            let next       = i + 1 == FilterPasses ? atlas.current : graph.createTexture("screen probe filtered light", lightDesc)
            let filterPass = graph.addPass("screen probe filter", .Compute)
            graph.read(filterPass, records.current)
            graph.read(filterPass, light)
            graph.write(filterPass, next)
            var spread = ScreenDispatch.of(.probeFilterPipeline, filterConstants, width, height)
            spread.groupsX = tilesX * 2
            spread.groupsY = tilesY * 2
            spread.bind(#offsetof(Shading.GatherFilterPush.records), records.current, .Texture)
            spread.bind(#offsetof(Shading.GatherFilterPush.source), light, .Texture)
            spread.bind(#offsetof(Shading.GatherFilterPush.destination), next, .Storage)
            .dispatches.add(spread)
            light = next
        }

        let irradiance = graph.createTexture("screen probe irradiance", {width: tilesX * ProbeColumns * Coefficients, height: tilesY * Coefficients, format: .Rgba16Float, mipmaps: false, storage: true})
        let projection = graph.addPass("screen probe irradiance", .Compute)
        graph.read(projection, light)
        graph.write(projection, irradiance)
        var project = ScreenDispatch.of(.probeProjectPipeline, filterConstants, width, height)
        project.groupsX = tilesX * 2
        project.groupsY = tilesY * 2
        project.bind(#offsetof(Shading.GatherFilterPush.source), light, .Texture)
        project.bind(#offsetof(Shading.GatherFilterPush.destination), irradiance, .Storage)
        .dispatches.add(project)

        let resolvePass = graph.addPass("screen probe interpolation", .Compute)
        .readGBuffer(graph, resolvePass)
        graph.read(resolvePass, records.current)
        graph.read(resolvePass, irradiance)
        graph.read(resolvePass, light)
        graph.write(resolvePass, raw)
        let rawMirrored = graph.createTexture("screen probe mirrored light", {width: size.width, height: size.height, format: .Rgba16Float, mipmaps: false, storage: true})
        let mirrored    = graph.createReprojectedHistory("gather mirrored history", {width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true})
        graph.write(resolvePass, rawMirrored)
        var resolve = ScreenDispatch.of(.gatherFilterPipeline, filterConstants, width, height)
        resolve.groupsX = (size.width + 7) / 8
        resolve.groupsY = (size.height + 7) / 8
        resolve.bind(#offsetof(Shading.GatherFilterPush.depth), .gbuffer, .Depth)
        resolve.bind(#offsetof(Shading.GatherFilterPush.normals), .gbuffer, .Color, 0)
        resolve.bind(#offsetof(Shading.GatherFilterPush.records), records.current, .Texture)
        resolve.bind(#offsetof(Shading.GatherFilterPush.source), irradiance, .Texture)
        resolve.bind(#offsetof(Shading.GatherFilterPush.destination), raw, .Storage)
        resolve.bind(#offsetof(Shading.GatherFilterPush.mirrored), rawMirrored, .Storage)
        resolve.bind(#offsetof(Shading.GatherFilterPush.radiance), light, .Texture)
        .dispatches.add(resolve)

        // Keep the gathered radiance separate from the history of the screen-space bounce.
        let radiance = .declareTemporal(graph,
                                        settings,
                                        "gather history",
                                        "gather history length",
                                        raw,
                                        {},
                                        size,
                                        width,
                                        height,
                                        .Gather,
                                        .previousDepth,
                                        .previousDepthValid,
                                        ref .dispatches,
                                        state,
                                        rawMirrored,
                                        mirrored)
        return {radiance, state.current, mirrored.current}
    }

    // Declares the passes of the far probes, between the placement that asks for them and the rays that read them: the choice of those
    // to trace, their rays, then the light that they share. `trace` is the dispatch of the rays of the screen, whose shader they use.
    mtd declareFarProbes(graph: *RenderGraph, trace: ScreenDispatch, far, cells: GraphResource, budget: u32, viewTextures: [..] const GraphResource)
    {
        const Meter = #offsetof(Shading.GatherPush.meter) / 4
        let groups  = .farSlots + budget * (.farTexels * .farTexels / 64)
        var dispatch = trace
        dispatch.groupsX = .farSlots / 64
        dispatch.groupsY = 1
        dispatch.pipeline = .farSchedulePipeline
        let choice = graph.addPass("far probe schedule", .Compute)
        graph.read(choice, .probes.resources.data)
        graph.write(choice, far)
        .readGBuffer(graph, choice)
        .dispatches.add(dispatch)

        dispatch.groupsX  = Shading.FarGroups
        dispatch.groupsY  = (groups + Shading.FarGroups - 1) / Shading.FarGroups
        dispatch.pipeline = trace.pipeline
        dispatch.constants[Meter + 2] |= Shading.FarTracing
        let rays = graph.addPass("far probe rays", .Compute)
        readViewTextures(graph, rays, viewTextures)
        .readGBuffer(graph, rays)
        if .gatherTracing.top.isValid()
        {
            graph.read(rays, .gatherTracing.top)
        }

        graph.read(rays, .probes.resources.irradiance)
        graph.read(rays, .probes.resources.visibility)
        graph.read(rays, .probes.resources.data)
        graph.write(rays, far)
        graph.write(rays, cells)
        .dispatches.add(dispatch)

        dispatch.pipeline = .farFilterPipeline
        let filter = graph.addPass("far probe filter", .Compute)
        .readGBuffer(graph, filter)
        graph.write(filter, far)
        .dispatches.add(dispatch)
    }

    // Declares a traced signal: the rays, their resolve at the same resolution, then the accumulation,
    // which upsamples and, for diffuse light, blurs it. `variant` is zero for reflections, one for
    // diffuse light.
    mtd declareTraced(graph: *RenderGraph, settings: ScreenSpaceSettings, name, lengthName: string, variant: u32, trace: Shading.ScreenTracePush, resolution: ScreenSpaceResolution, samples: u32, hzb: GraphResource, levels, width, height: u32, lit, previousDepth: GraphResource, diffuse: bool)->GraphResource
    {
        let size = diffuse ? signalSize(resolution, width, height) : reflectionSignalSize(resolution, width, height)
        let rays = graph.createTexture(diffuse ? "diffuse rays" : "reflection rays", {width: size.width, height: size.height, format: .Rgba32Float, mipmaps: false, storage: true})
        var traceConstants = trace
        traceConstants.levels = levels
        traceConstants.scale  = size.scale
        traceConstants.size   = [size.width, size.height]
        var traced = ScreenDispatch.of(.tracePipelines[variant], traceConstants, size.width, size.height)
        traced.bind(#offsetof(Shading.ScreenTracePush.depth), .gbuffer, .Depth)
        traced.bind(#offsetof(Shading.ScreenTracePush.normals), .gbuffer, .Color, 0)
        traced.bind(#offsetof(Shading.ScreenTracePush.hzb), hzb, .Texture)
        traced.bind(#offsetof(Shading.ScreenTracePush.destination), rays, .Storage)
        let tracing = graph.addPass(diffuse ? "diffuse trace" : "reflection trace", .Compute)
        var hitLight: GraphResource
        if diffuse and .probes.volume != 0 and graph.resources[.gbuffer.id - 1].desc.colorCount >= 3
        {
            hitLight = graph.createTexture("diffuse ray lighting", {width: size.width, height: size.height, format: .Rgba16Float, mipmaps: false, storage: true})
            traced.constants[#offsetof(Shading.ScreenTracePush.probeVolume) / 4] = .probes.volume
            traced.constants[#offsetof(Shading.ScreenTracePush.probeData) / 4]   = .probes.data
            traced.bind(#offsetof(Shading.ScreenTracePush.hitLight), hitLight, .Storage)
            traced.bind(#offsetof(Shading.ScreenTracePush.reflectance), .gbuffer, .Color, 2)
            graph.read(tracing, .probes.resources.irradiance)
            graph.read(tracing, .probes.resources.visibility)
            graph.read(tracing, .probes.resources.data)
            graph.write(tracing, hitLight)
        }

        .readGBuffer(graph, tracing)
        graph.read(tracing, hzb)
        graph.write(tracing, rays)
        .dispatches.add(traced)

        let guide       = .guide(graph, size, ref .dispatches)
        let resolved    = graph.createTexture(diffuse ? "diffuse resolve" : "reflection resolve", {width: size.width, height: size.height, format: .Rgba16Float, mipmaps: false, storage: true})
        let hitDistance = graph.createTexture(diffuse ? "diffuse hit distance" : "reflection hit distance", {width: size.width, height: size.height, format: .R32Float, mipmaps: false, storage: true})
        let constants   = Shading.ScreenResolvePush{view: .viewDescriptor.index,
                                                    scale: size.scale,
                                                    raySize: [size.width, size.height],
                                                    samples: Math.clamp(samples, 1, 8),
                                                    spread: diffuse ? 2 : 1,
                                                    depthTolerance: settings.temporal.depthTolerance}
        var resolve = ScreenDispatch.of(.resolvePipelines[variant], constants, size.width, size.height)
        resolve.bind(#offsetof(Shading.ScreenResolvePush.guide), guide, .Texture)
        resolve.bind(#offsetof(Shading.ScreenResolvePush.motion), .gbuffer, .Color, 1)
        resolve.bind(#offsetof(Shading.ScreenResolvePush.rays), rays, .Texture)
        resolve.bind(#offsetof(Shading.ScreenResolvePush.lit), lit, .Texture)
        resolve.bind(#offsetof(Shading.ScreenResolvePush.previousDepth), previousDepth, .Texture)
        resolve.bind(#offsetof(Shading.ScreenResolvePush.cut), .cut, .Texture)
        resolve.bind(#offsetof(Shading.ScreenResolvePush.destination), resolved, .Storage)
        resolve.bind(#offsetof(Shading.ScreenResolvePush.hitDistance), hitDistance, .Storage)
        let resolving = graph.addPass(diffuse ? "diffuse resolve" : "reflection resolve", .Compute)
        if hitLight.isValid()
        {
            resolve.bind(#offsetof(Shading.ScreenResolvePush.hitLight), hitLight, .Texture)
            graph.read(resolving, hitLight)
        }

        graph.read(resolving, .gbuffer)
        graph.read(resolving, guide)
        graph.read(resolving, rays)
        graph.read(resolving, lit)
        graph.read(resolving, previousDepth)
        graph.read(resolving, .cut)
        graph.write(resolving, resolved)
        graph.write(resolving, hitDistance)
        .dispatches.add(resolve)

        // The shared temporal pass blurs diffuse light as it upsamples it, removing the separate
        // bilateral dispatch while keeping depth and normal edges.
        let kind = diffuse ? ScreenTemporalSignal.Diffuse : ScreenTemporalSignal.Reflections
        return .declareTemporal(graph, settings, name, lengthName, resolved, hitDistance, size, width, height, kind, previousDepth, true, ref .dispatches)
    }
}
