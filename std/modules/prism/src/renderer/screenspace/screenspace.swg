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
    samplers:               [4] u32       // Nearest and linear clamped samplers, then the previous fog bounds as bits.
    lens:                   Vector4       // Near plane and depth range of an orthographic view, then those of the previous one; zero ranges in perspective.
}

const TemporalHistoryLimit = 32_f32

// Returns the accumulated samples of a history after a depth-valid reprojection, or a fresh
// sample. A history the current neighborhood clipped by `clipUnits` deviations, with the
// strength `clipWeight`, keeps only that share of its samples: its confidence persists into the
// next frames, which follow the new signal until they agree with it again.
func temporalHistoryLength(previous: f32, accepted: bool, clipUnits: f32 = 1, clipWeight: f32 = 1)->f32
{
    if not accepted
    {
        return 1
    }

    let persistence = clipUnits > 1 ? 1 + (1 / clipUnits - 1) * clipWeight : 1
    return Math.min(previous * persistence + 1, TemporalHistoryLimit)
}

// Returns the current-frame weight, which falls as valid samples accumulate but never below the
// configured steady-state weight.
func temporalHistoryBlend(blend: f32, length: f32, confidence: f32)->f32
{
    let samples = Math.max(length, 1) * Math.clamp(confidence, 0.1, 1)
    return Math.clamp(Math.max(blend, 1 / samples), 0, 1)
}

// Returns radiance support between hits. A missing distance does not restrict its neighbor.
func temporalHitDistanceSupport(center, other: f32)->f32
{
    if center <= 0 or other <= 0
    {
        return 1
    }

    let scale = Math.max(Math.min(center, other) * 0.1, 0.05)
    return Math.exp(-Math.abs(center - other) / scale)
}

// The signal of a temporal pass determines its filter and storage inputs at compilation.
enum ScreenTemporalSignal
{
    Occlusion
    Reflections
    Diffuse
    Gather
}

// Which histories of the frame `shaders/temporal.comp` can read.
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
    contactShadows:   GraphResource     // Visibility for one selected scene directional light.
    contactLightSlot: u32               // Directional-light slot represented by `contactShadows`.
    tracedShadow:     bool              // Whether `contactShadows` is the traced shadow, which replaces the light's shadow map.
    sampler:          u32               // Clamped linear sampler that reads them, in the sampler table.
}

impl ScreenLightingInputs
{
    // Returns the `screenTextures` of the frame constants: the entries of the inputs in the
    // texture table, then the sampler, zero for what the frame does not compute.
    mtd const textures(graph: *const RenderGraph)->[4] u32
    {
        var result: [4] u32
        if not .occlusion.isValid() and
           not .reflections.isValid() and
           not .diffuse.isValid() and
           not .contactShadows.isValid()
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

    // Returns the contact-shadow texture descriptor, its directional-light slot, one when it is
    // the traced shadow, and the final gather's temporal state descriptor when present.
    mtd const contactTexture(graph: *const RenderGraph)->[4] u32
    {
        var result: [4] u32
        if .contactShadows.isValid()
        {
            result[0] = graph.textureDescriptor(.contactShadows).index
            result[1] = .contactLightSlot
            result[2] = .tracedShadow ? 1 : 0
        }

        if .gatherState.isValid()
        {
            result[3] = graph.textureDescriptor(.gatherState).index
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
    active:    bool
    constants: TraceConstants
    top:       GraphResource
}

// The traced scene of a frame as the shadow of one directional light traces it, in place of its
// shadow map ([[Prism.TracedShadowSettings]]): the constants of its tables, its top level, invalid
// without ray queries, and the light's direction and size.
struct ScreenShadowTracing
{
    active:    bool
    constants: TraceConstants
    top:       GraphResource
    toward:    Vector3     // Unit direction from a surface toward the light.
    sinRadius: f32         // Sine of the angular radius of the light's disk.
}

// Push constants of `shaders/tracedshadow.comp`: those of the traced scene, then the direction
// toward the light and the sine of its angular radius, as bits.
struct TracedShadowConstants
{
    trace: TraceConstants
    extra: [4] u32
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
    gatherPipeline:          PipelineHandle         // Final gather of the last prepared frame, one of `gatherPipelines`.
    gatherPipelines:         [2] PipelineHandle     // Final gather through the software hierarchy, then through ray queries.
    gatherPlacementPipeline: PipelineHandle
    gatherRefreshPipeline:   PipelineHandle         // Cell refresh of the last prepared frame, one of `gatherRefreshPipelines`.
    gatherRefreshPipelines:  [2] PipelineHandle     // Cell refresh through the software hierarchy, then through ray queries.
    gatherFilterPipeline:    PipelineHandle
    worldGatherPipeline:     PipelineHandle
    verifyPipeline:          PipelineHandle
    tracedOcclusionPipeline: PipelineHandle
    tracedShadowPipeline:    PipelineHandle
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
    fixedFrame:             f32                 // Seconds every frame lasts in place of the clock's, or zero.
    fogDrift:               Vector3             // Distance the wind has carried the medium's noise.
    fogIrradiance:          TextureHandle       // Environment irradiance the fog reads its sky light from.
    fogIrradianceEntry:     Descriptor          // Its descriptor in the texture table.
    fogVolumeBuffer:        BufferHandle        // The fog volumes of the frame, FogVolumeTexels each.
    fogVolumeEntry:         Descriptor          // Its descriptor in the buffer table.
    fogVolumeCapacity:      u64                 // Bytes of the buffer.
    fogVolumeTexels:        Array!{Vector4}     // The fog volumes as uploaded.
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
    history:                {occlusion: GraphResource, reflections: GraphResource, diffuse: GraphResource}
    guides:                 [2] GraphResource     // Guide of each signal scale of the frame, full then half; invalid until a pass needs it.
    probes:                 ScreenProbes          // Probe volume that lights diffuse ray hits, set each frame; none by default.
    occlusionTracing:       ScreenTracing         // The traced scene the ambient occlusion traces, set each frame; none by default.
    tracedOcclusionHistory: bool                  // Whether the previous occlusion used the traced estimator.
    gatherTracing:          ScreenTracing
    worldGatherCache:       BufferHandle
    worldGatherDescriptor:  Descriptor
    surfaceCache:           BufferHandle     // Light at the surfaces the gather meets, by world cell, kept from frame to frame.
    surfaceEntry:           Descriptor
    surfaceFrame:           u32
    claimParity:            u32     // Changes only when a refresh clears the other queue.
    diagnostics:            GraphResource
    shadowToward:           Vector3     // Direction toward the light of the previous traced shadow, whose history a move of the light drops.
    shadowReach:            f32         // Maximum ray distance of the previous traced shadow.
    shadowSinRadius:        f32         // Sine of the previous traced light's angular radius.
}

#assert(#sizeof(ScreenView) == #sizeof(Shading.ScreenView))

const SwagScreenSpace = #run swagFile("screenspace.swg", #include("shaders/screenspace.swg"))

// Returns the text of a stage whose function `entry` uses what the screen-space passes share.
//
// Call it through `#run`, as [[shaderText]].
func screenShader(entry, name: string, source: [..] const u8, arguments: [..] const u64 = [])->string
{
    return kept(swagStage(entry, [SwagCommon, SwagScreenSpace, swagFile(name, source)], arguments))
}

impl ScreenSpaceLighting
{
    // Formats of the G-buffer: octahedral normal, roughness and metallicity, then motion, previous
    // view depth and the reactive mask of the surface.
    const NormalFormat      = TextureFormat.Rgb10A2
    const MotionFormat      = TextureFormat.Rgba16Float
    const ReflectanceFormat = TextureFormat.Rgba8Srgb

    private const CommonSource        = #run shaderText(#include("shaders/screenspace.glsl"))
    const TemporalSource              = #run shaderText(#include("shaders/temporal.comp"))
    private const GatherSurfaceSource = #run shaderText(#include("shaders/gathersurface.glsl"))
    private const GatherTraceSource   = #run shaderText(#include("shaders/gathertrace.glsl"))
    private const GatherProbeSource   = #run shaderText(#include("shaders/gatherprobe.glsl"))
    private const GatherFilterSource  = #run shaderText(#include("shaders/gatherfilter.comp"))
    private const GatherSource        = #run shaderText(#include("shaders/finalgather.comp"))

    // All world-space levels share one table. Each WorldGatherEntry holds
    // three header vectors followed by eight directional radiance vectors.
    const WorldGatherCapacity = 32768
    const WorldGatherBytes    = WorldGatherCapacity * 11 * 16_u64

    // Cells of the gather a frame may refresh, as `gathersurface.glsl` counts them.
    private const GatherClaims         = 32768
    private const VerifySource         = #run shaderText(#include("shaders/probeverify.comp"))
    private const OcclusionTraceSource = #run shaderText(#include("shaders/tracedocclusion.comp"))
    private const ShadowTraceSource    = #run shaderText(#include("shaders/tracedshadow.comp"))
    const TraceSource                  = #run shaderText(#include("shaders/trace.comp"))
    const ResolveSource                = #run shaderText(#include("shaders/resolve.comp"))
    private const ProbeGlueSource      = #run shaderText(#include("shaders/screenprobes.glsl"))
    private const ProbesSource         = #run shaderText(#include("../../lighting/shaders/probes.glsl"))
    const DebugSource                  = #run shaderText(#include("shaders/debugview.frag"))
    const DepthCopySource              = #run shaderText(#include("shaders/depthcopy.frag"))

    // GLSL of the passes that also have a text in Swag.
    const TaaSource    = #run shaderText(#include("shaders/taa.comp"))
    const HzbSource    = #run shaderText(#include("../visibility/shaders/hzb.comp"))
    const GtaoSource   = #run shaderText(#include("shaders/gtao.comp"))
    const CutSource    = #run shaderText(#include("shaders/cut.comp"))
    const OpaqueSource = #run shaderText(#include("shaders/opaquecopy.comp"))
    const GuideSource  = #run shaderText(#include("shaders/guide.comp"))

    // Definitions of the variants of the temporal filter, the resolve and the trace.
    const OcclusionTemporal  = "#define TEMPORAL_COLORS false\n#define TEMPORAL_FILTER true\n"
    const ReflectionTemporal = "#define REFLECTIONS\n#define TEMPORAL_COLORS true\n#define TEMPORAL_FILTER false\n"
    const DiffuseTemporal    = "#define INDIRECT_DIFFUSE\n#define TEMPORAL_COLORS true\n#define TEMPORAL_FILTER true\n"
    const GatherTemporal     = "#define SURFACE_GATHER\n#define INDIRECT_DIFFUSE\n#define TEMPORAL_COLORS true\n#define TEMPORAL_FILTER true\n"
    const WorldGatherUpdate  = "#define WORLD_GATHER_UPDATE\n"
    const DiffuseResolve     = "#define INDIRECT_DIFFUSE\n"
    const DiffuseTrace       = "#define INDIRECT_DIFFUSE\n#define SCREEN_PROBES\n"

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
        result += CommonSource
        result += body
        return result
    }

    private const DepthCopySwag  = #run kept(swagStage("copyDepth", [SwagCommon, SwagDepthCopy]))
    private const DebugViewSwag  = #run screenShader("showScreenSignal", "debugview.swg", #include("shaders/debugview.swg"))
    private const CutSwag        = #run screenShader("detectCut", "cut.swg", #include("shaders/cut.swg"))
    private const OpaqueCopySwag = #run screenShader("copyOpaque", "opaquecopy.swg", #include("shaders/opaquecopy.swg"))
    private const TaaSwag        = #run screenShader("antiAlias", "taa.swg", #include("shaders/taa.swg"))
    private const GuideSwag      = #run screenShader("writeGuide", "guide.swg", #include("shaders/guide.swg"))
    private const GtaoSwag       = #run screenShader("traceAmbientOcclusion", "gtao.swg", #include("shaders/gtao.swg"))
    private const TraceSwag      = #run traceShader(isDiffuse: false)
    private const ResolveSwag    = #run screenShader("resolveScreenRays", "resolve.swg", #include("shaders/resolve.swg"), [0])
    private const HzbSwag        = #run screenShader("reduceDepth", "hzb.swg", #include("../visibility/shaders/hzb.swg"), [0])

    // The variants of the trace and of the resolve for diffuse light.
    private const DiffuseTraceSwag   = #run traceShader(isDiffuse: true)
    private const DiffuseResolveSwag = #run screenShader("resolveScreenRays", "resolve.swg", #include("shaders/resolve.swg"), [1])

    private const GatherFilterSwag = #run kept(swagStage("filterGather", [SwagCommon, SwagScreenSpace, SwagGatherProbe, swagFile("gatherfilter.swg", #include("shaders/gatherfilter.swg"))]))
    private const SwagGatherProbe  = #run swagFile("gatherprobe.swg", #include("shaders/gatherprobe.swg"))

    private const SwagGatherPoint = #run swagFile("gatherpoint.swg", #include("shaders/gatherpoint.swg"))
    private const SwagWorldGather = #run swagFile("worldgather.swg", #include("shaders/worldgather.swg"))
    private const WorldGatherSwag = #run kept(swagStage("publishGather", [SwagCommon, SwagScreenSpace, SwagProbes, SwagGatherProbe, SwagWorldGather]))
    private const GatherPlaceSwag = #run kept(swagStage("placeGather", [SwagCommon, SwagScreenSpace, SwagProbes, SwagGatherProbe, SwagGatherPoint, SwagWorldGather, swagFile("gatherplace.swg", #include("shaders/gatherplace.swg"))]))

    // The traced occlusion and the traced shadow, for a device without ray queries and for one that has them.
    private const TracedOcclusionSwag: [2] string = [#run occlusionShader(.None), #run occlusionShader(.Top)]
    private const TracedShadowSwag:    [2] string = [#run shadowShader(.None), #run shadowShader(.Top)]

    // The rays of the final gather and the refresh of its cells, then the check of the probes, in the same two variants.
    private const FinalGatherSwag:   [2] string = [#run gatherShader("traceGather", .None), #run gatherShader("traceGather", .TopOnly)]
    private const GatherRefreshSwag: [2] string = [#run gatherShader("refreshGather", .None), #run gatherShader("refreshGather", .TopOnly)]
    private const ProbeVerifySwag:   [2] string = [#run gatherShader("verifyProbes", .None), #run gatherShader("verifyProbes", .Top)]

    private func gatherShader(entry: string, mode: Shading.TraceMode)->string
    {
        let files = [SwagCommon, SwagScreenSpace, SwagProbes, SwagGatherProbe, SwagGatherPoint, RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights,
                     swagFile("gathersurface.swg", #include("shaders/gathersurface.swg")),
                     swagFile("finalgather.swg", #include("shaders/finalgather.swg")),
                     swagFile("probeverify.swg", #include("shaders/probeverify.swg"))]
        return kept(swagStage(entry, files, [cast(u64, mode | .Panes | .Shells)]))
    }

    // Returns the two texts of a pass that traces for the final gather, whose GLSL is that of [[gatherSource]].
    func gatherShaders(glsl: string, diagnostics, refresh, hardware: bool)->ShaderSources
    {
        let variant = hardware ? 1_u32 : 0_u32
        if diagnostics
        {
            return {glslCompute: glsl, swagCompute: ProbeVerifySwag[variant], name: "probeverify.comp"}
        }

        if refresh
        {
            return {glslCompute: glsl, swagCompute: GatherRefreshSwag[variant], name: "gatherrefresh.comp"}
        }

        return {glslCompute: glsl, swagCompute: FinalGatherSwag[variant], name: "finalgather.comp"}
    }

    private func occlusionShader(mode: Shading.TraceMode)->string
    {
        let files = [SwagCommon, SwagScreenSpace, RayScene.SwagRays, swagFile("tracedocclusion.swg", #include("shaders/tracedocclusion.swg"))]
        return kept(swagStage("traceOcclusion", files, [cast(u64, mode)]))
    }

    private func shadowShader(mode: Shading.TraceMode)->string
    {
        let files = [SwagCommon, SwagScreenSpace, RayScene.SwagRays, RayScene.SwagSurface, swagFile("tracedshadow.swg", #include("shaders/tracedshadow.swg"))]
        return kept(swagStage("traceShadow", files, [cast(u64, mode | .Panes)]))
    }

    // Returns the two texts of the traced occlusion, whose GLSL is that of [[tracedOcclusionSource]].
    func tracedOcclusionShaders(device: IDevice, glsl: string)->ShaderSources
    {
        return {glslCompute: glsl, swagCompute: TracedOcclusionSwag[device.features().rayQuery ? 1 : 0], name: "tracedocclusion.comp"}
    }

    // Returns the two texts of the traced shadow, whose GLSL is that of [[tracedShadowSource]].
    func tracedShadowShaders(device: IDevice, glsl: string)->ShaderSources
    {
        return {glslCompute: glsl, swagCompute: TracedShadowSwag[device.features().rayQuery ? 1 : 0], name: "tracedshadow.comp"}
    }

    // The variants of the temporal filter.
    private const SwagTemporal           = #include("shaders/temporal.swg")
    private const OcclusionTemporalSwag  = #run screenShader("accumulateSignal", "temporal.swg", SwagTemporal, [cast(u64, Shading.TemporalSignal.Occlusion)])
    private const ReflectionTemporalSwag = #run screenShader("accumulateSignal", "temporal.swg", SwagTemporal, [cast(u64, Shading.TemporalSignal.Reflections)])
    private const DiffuseTemporalSwag    = #run screenShader("accumulateSignal", "temporal.swg", SwagTemporal, [cast(u64, Shading.TemporalSignal.Diffuse)])
    private const GatherTemporalSwag     = #run screenShader("accumulateGather", "temporal.swg", SwagTemporal)

    private func temporalSwag(defines: string)->string
    {
        switch defines
        {
        case OcclusionTemporal:  return OcclusionTemporalSwag
        case ReflectionTemporal: return ReflectionTemporalSwag
        case DiffuseTemporal:    return DiffuseTemporalSwag
        case GatherTemporal:     return GatherTemporalSwag
        default: return ""
        }
    }

    private func traceShader(isDiffuse: bool)->string
    {
        let files = [SwagCommon, SwagScreenSpace, SwagProbes, swagFile("trace.swg", #include("shaders/trace.swg"))]
        return kept(swagStage("traceScreenRays", files, [isDiffuse ? 1_u64 : 0]))
    }

    // Returns the Swag text of a pass that has one, for the definitions that its GLSL starts with.
    func swagOf(name: string, defines: string = "")->string
    {
        switch name
        {
        case "cut.comp":          return CutSwag
        case "gtao.comp":         return GtaoSwag
        case "guide.comp":        return GuideSwag
        case "gatherfilter.comp": return GatherFilterSwag
        case "gatherplace.comp":  return GatherPlaceSwag
        case "hzb.comp":          return HzbSwag
        case "opaquecopy.comp":   return OpaqueCopySwag
        case "taa.comp":          return TaaSwag
        case "temporal.comp":     return temporalSwag(defines)
        case "trace.comp":        return defines == DiffuseTrace ? DiffuseTraceSwag : TraceSwag
        case "resolve.comp":      return defines == DiffuseResolve ? DiffuseResolveSwag : ResolveSwag
        case "worldgather.comp":  return WorldGatherSwag
        default:                  return ""
        }
    }

    private func compute(device: IDevice, name, body: string, defines: string = "")->PipelineHandle fail
    {
        let text = ScreenSpaceLighting.source(body, defines)
        return try device.createComputePipeline({shaders: {glslCompute: text, swagCompute: swagOf(name, defines), name: name}, pushConstantBytes: ScreenDispatch.PushConstantBytes})
    }

    // Returns the body of the volumetric fog variant `variant` of [[Prism.FogVariants]]: the
    // injections read the probe volume, as the diffuse trace does, and the pages of the virtual
    // shadow maps, which they mark, through the light data they declare after them.
    private func fogBody(variant: u64)->String
    {
        let injection = variant == FogInjectPipeline or
                        variant == FogCachedInjectPipeline or
                        variant == FogMarkPipeline or
                        variant == FogCachedMarkPipeline
        var result = String.from(injection ? ProbeGlueSource : "")
        if injection
        {
            result += ProbesSource
            result += "#define PRISM_VIRTUAL_MARKS\nuvec4 lightTexel(uint index);\n"
            result += LightGrid.virtualPagesSource()
        }

        result += LightGrid.heightIntegralSource()
        if variant == Swag.U64.Max
        {
            result += #run shaderText(#include("../postprocess/shaders/fogtail.glsl"))
        }

        result += VolumetricFogSource
        return result
    }

    // Returns the GLSL of a compute variant of the volumetric fog.
    func fogSource(variant: u64)->String => source(cast(string, fogBody(variant)), FogVariants[variant])

    // Returns the GLSL text of the fragment stage that composes the fog over the scene.
    func fogComposeSource()->String => source(cast(string, fogBody(Swag.U64.Max)), FogComposeDefine)

    // Returns the compute stage of the traced occlusion: the traced scene, whose push constants it
    // shares, then the shared declarations and its body.
    func tracedOcclusionSource()->String
    {
        var result = String.from("#version 450\n")
        result += RayScene.ShaderSource
        result += CommonSource
        result += OcclusionTraceSource
        return result
    }

    // Returns the compute stage of the traced shadow: the traced scene with its extra push
    // constants and thin panes, then the shared declarations and its body.
    func tracedShadowSource()->String
    {
        var result = String.from("#version 450\n#define TRACE_PASS_EXTRA\n#define TRACE_THIN_GLASS\n")
        result += RayScene.ShaderSource
        result += CommonSource
        result += #run shaderText(#include("../shaders/depthguide.glsl"))
        result += ShadowTraceSource
        return result
    }

    // Both passes compare the distance atlas with rays through the same scene as the volume.
    // `hardware` selects the traversal of the rays of the gather and of its refresh.
    func gatherSource(diagnostics: bool, placement: bool = false, refresh: bool = false, hardware: bool = false)->String
    {
        var result = String.from("#version 450\n")
        if not diagnostics and not placement
        {
            result += RayScene.traversalDefine(hardware)
        }

        result += "#define PRISM_PROBE_VERIFY\n#define TRACE_PASS_EXTRA\n#define TRACE_DIFFUSE_TRANSMISSION\n#define TRACE_THIN_GLASS\n#define TRACE_GLASS_SHELLS\n"
        if not diagnostics
        {
            result += "#define TRACE_PROBE_HISTORY\n"
        }

        if refresh
        {
            result += "#define GATHER_REFRESH\n"
        }

        result += RayScene.ShaderSource
        result += CommonSource
        result += ProbeGlueSource
        result += ProbesSource
        if not diagnostics
        {
            result += GatherProbeSource
            result += #run shaderText(#include("shaders/gatherpoint.glsl"))
            if placement
            {
                result += #run shaderText(#include("shaders/worldgather.glsl"))
                result += #run shaderText(#include("shaders/gatherplace.comp"))
                return result
            }

            result += GatherSurfaceSource
            result += GatherTraceSource
        }

        result += diagnostics ? VerifySource : GatherSource
        return result
    }

    // Returns the body of the diffuse trace, which reads the probe volume.
    func diffuseTraceBody()->String
    {
        var result = String.from(ProbeGlueSource)
        result += ProbesSource
        result += TraceSource
        return result
    }

    // Returns the description of the pass that composes the volumetric fog over the scene.
    func fogComposeDesc(fullScreenVertex, fragment: string)->PipelineDesc
    {
        return {shaders: {fullScreenVertex, fragment, swagVertex: CoverScreenSwag, swagFragment: FogComposeSwag, name: "volumetricfog.compose"},
                cullMode: .None, depthTest: false, depthWrite: false, blend: .Alpha,
                attachments: {color: .Rgba16Float},
                pushConstantBytes: cast(u32, #sizeof(FogComposeConstants))}
    }

    // Returns the description of the pass that copies the depth of a single-sampled frame.
    func depthCopyDesc(fullScreenVertex, fragment: string)->PipelineDesc
    {
        return {shaders: {fullScreenVertex, fragment, swagVertex: CoverScreenSwag, swagFragment: DepthCopySwag, name: "depthcopy.frag"},
                cullMode: .None,
                depthCompare: .Always,
                colorWrite: false,
                attachments: {color: .Rgba16Float, samples: 1},
                pushConstantBytes: cast(u32, #sizeof(Shading.DepthCopyPush))}
    }

    // Returns the description of the pass that shows a result in place of the frame.
    func debugDesc(fullScreenVertex, fragment: string)->PipelineDesc
    {
        return {shaders: {fullScreenVertex, fragment, swagVertex: CoverScreenSwag, swagFragment: DebugViewSwag, name: "debugview.frag"},
                cullMode: .None,
                depthTest: false,
                pushConstantBytes: cast(u32, #sizeof(Shading.DebugViewPush))}
    }

    // Prepares the common pipelines. Diagnostic and scene tracing variants compile on demand.
    internal func preparePipelines(device: *VulkanDevice, fullScreenVertex: string)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        func prepare(device: *VulkanDevice, name, body: string, defines: string = "")
        {
            let text = ScreenSpaceLighting.source(body, defines)
            device.prepareComputePipeline({shaders: {glslCompute: text, swagCompute: swagOf(name, defines), name: name}})
        }

        func gather(device: *VulkanDevice, name, text: string)
        {
            device.prepareComputePipeline({shaders: {glslCompute: text, swagCompute: swagOf(name), name: name}, pushConstantBytes: ScreenDispatch.PushConstantBytes})
        }

        prepare(device, "hzb.comp", HzbSource)
        prepare(device, "cut.comp", CutSource)
        for variant in FogVariants.count
        {
            let text = fogSource(variant)
            device.prepareComputePipeline({shaders: fogShaders(cast(string, text), variant)})
        }

        let composeText   = fogComposeSource()
        let depthCopyText = source(DepthCopySource)
        device.preparePipeline(fogComposeDesc(fullScreenVertex, composeText))
        device.preparePipeline(depthCopyDesc(fullScreenVertex, depthCopyText))
        prepare(device, "guide.comp", GuideSource)
        prepare(device, "taa.comp", TaaSource)
        prepare(device, "opaquecopy.comp", OpaqueSource)
        prepare(device, "gtao.comp", GtaoSource)
        prepare(device, "temporal.comp", TemporalSource, OcclusionTemporal)
        prepare(device, "temporal.comp", TemporalSource, ReflectionTemporal)
        prepare(device, "trace.comp", TraceSource)
        prepare(device, "resolve.comp", ResolveSource)
        prepare(device, "temporal.comp", TemporalSource, DiffuseTemporal)
        prepare(device, "resolve.comp", ResolveSource, DiffuseResolve)
        prepare(device, "trace.comp", cast(string, diffuseTraceBody()), DiffuseTrace)

        // The adaptive final gather of `High` and `UltraHigh`: its placement, cell refresh, trace,
        // filter and history. Its diagnostic variant compiles on demand, and so does the software
        // traversal of a device with ray queries.
        if GlobalIllumination.supports(device.caps)
        {
            gather(device, "gatherplace.comp", cast(string, gatherSource(false, true)))
            let hardware = device.caps.rayQuery
            for refresh in [true, false]
            {
                let text = gatherSource(false, false, refresh, hardware)
                device.prepareComputePipeline({shaders: gatherShaders(text, false, refresh, hardware), pushConstantBytes: ScreenDispatch.PushConstantBytes})
            }

            prepare(device, "gatherfilter.comp", cast(string, gatherFilterBody()))
            prepare(device, "worldgather.comp", cast(string, worldGatherBody()), WorldGatherUpdate)
            prepare(device, "temporal.comp", TemporalSource, GatherTemporal)
        }
    }

    // Returns the body of the pass that filters the gathered light, before its prelude.
    func gatherFilterBody()->String
    {
        var result = String.from(GatherProbeSource)
        result += GatherFilterSource
        return result
    }

    // Returns the body of the pass that publishes the gathered light into the world cache.
    func worldGatherBody()->String
    {
        var result = String.from(GatherProbeSource)
        result += #run shaderText(#include("shaders/worldgather.comp"))
        result += #run shaderText(#include("shaders/worldgather.glsl"))
        return result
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
            .hzbPipeline = try compute(device, "hzb.comp", HzbSource)
        }

        if not .cutPipeline.id
        {
            .cutPipeline = try compute(device, "cut.comp", CutSource)
        }

        .nearestSampler = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, magFilter: .Nearest, minFilter: .Nearest, mipFilter: .Nearest})
        .linearSampler  = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge})
        .nearest        = try device.createSamplerDescriptor(.nearestSampler)
        .linear         = try device.createSamplerDescriptor(.linearSampler)
        .views          = try device.createBuffer(BufferDesc{size: #sizeof(ScreenView), usage: .Storage}, [])
        .viewDescriptor = try device.createBufferDescriptor(.views, 0, #sizeof(ScreenView))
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
               .worldGatherPipeline.isValid() and
               .gatherRefreshPipeline.isValid() and
               .temporalPipelines[cast(u32, ScreenTemporalSignal.Gather)].isValid()
    }

    private func effectPipeline(device: IDevice, interactive: maybe *VulkanDevice, name, text: string, defines: string = "")->PipelineHandle fail
    {
        return try effectOf(device, interactive, {glslCompute: text, swagCompute: swagOf(name, defines), name: name})
    }

    private func effectOf(device: IDevice, interactive: maybe *VulkanDevice, shaders: ShaderSources)->PipelineHandle fail
    {
        let desc = ComputePipelineDesc{shaders: shaders, pushConstantBytes: ScreenDispatch.PushConstantBytes}
        return interactive ? interactive.adoptCompute(desc) : try device.createComputePipeline(desc)
    }

    mtd prepareTracedShadow(device: IDevice, interactive: maybe *VulkanDevice)->bool fail
    {
        if not .tracedShadowPipeline.isValid()
        {
            let text = tracedShadowSource()
            .tracedShadowPipeline = try effectOf(device, interactive, tracedShadowShaders(device, text))
        }

        if not .guidePipeline.isValid()
        {
            let text = source(GuideSource)
            .guidePipeline = try effectPipeline(device, interactive, "guide.comp", text)
        }

        // The traced shadow and ambient occlusion share the visibility denoiser.
        let temporal = ref .temporalPipelines[cast(u32, ScreenTemporalSignal.Occlusion)]
        if not temporal.isValid()
        {
            let text = source(TemporalSource, OcclusionTemporal)
            deref temporal = try effectPipeline(device, interactive, "temporal.comp", text, OcclusionTemporal)
        }

        return .tracedShadowPipeline.isValid() and .guidePipeline.isValid() and temporal.isValid()
    }

    mtd prepareTracedOcclusion(device: IDevice, interactive: maybe *VulkanDevice)->bool fail
    {
        if not .tracedOcclusionPipeline.isValid()
        {
            let text = tracedOcclusionSource()
            .tracedOcclusionPipeline = try effectOf(device, interactive, tracedOcclusionShaders(device, text))
        }

        return .tracedOcclusionPipeline.isValid()
    }

    // Cache each optional pipeline independently. Hardware reflections share the
    // temporal resolve even when screen-space rays are disabled. `hardware` selects the final gather
    // that traces the top level of the frame.
    mtd prepareEffects(device: IDevice, fullScreenVertex: string, frame: *const RenderSettings, antiAliasing, reflects, opaqueCopy, hardware: bool, interactive: maybe *VulkanDevice = null) fail
    {
        func ensure(device: IDevice, pipeline: *PipelineHandle, name, body: string, defines: string = "") fail
        {
            if not pipeline.id
            {
                deref pipeline = try ScreenSpaceLighting.compute(device, name, body, defines)
            }
        }

        let settings = ref frame.screenSpace
        if frame.volumetricFog.enabled
        {
            let sharesReach = frame.volumetricFog.slices >= FogSharedReachSlices
            for i in FogVariants.count
            {
                // The column-depth pipeline serves both paths.
                if i != FogTilePipeline and fogSharesReach(i) != sharesReach
                {
                    continue
                }

                if not .fogPipelines[i].isValid()
                {
                    let text = fogSource(i)
                    let desc = ComputePipelineDesc{shaders: fogShaders(cast(string, text), i), pushConstantBytes: ScreenDispatch.PushConstantBytes}
                    .fogPipelines[i] = interactive ? interactive.adoptCompute(desc) : try device.createComputePipeline(desc)
                }
            }

            if not .fogComposePipeline.id
            {
                let composeText = fogComposeSource()
                let desc        = fogComposeDesc(fullScreenVertex, composeText)
                .fogComposePipeline = interactive ? interactive.adoptGraphics(desc) : try device.createPipeline(desc)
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
                    let text = gatherSource(false, true)
                    .gatherPlacementPipeline = try effectPipeline(device, interactive, "gatherplace.comp", text)
                }

                if not .gatherFilterPipeline.id
                {
                    let text = source(cast(string, gatherFilterBody()))
                    .gatherFilterPipeline = try effectPipeline(device, interactive, "gatherfilter.comp", text)
                }

                if not .worldGatherPipeline.id
                {
                    let text = source(cast(string, worldGatherBody()), WorldGatherUpdate)
                    .worldGatherPipeline = try effectPipeline(device, interactive, "worldgather.comp", text)
                }

                if not .worldGatherCache.isValid()
                {
                    var zeros: Array!{u8}
                    zeros.resize(WorldGatherBytes)
                    .worldGatherCache = try device.createBuffer({size: WorldGatherBytes, usage: .Storage}, zeros.toSlice())
                }

                if .worldGatherDescriptor.index == 0
                {
                    .worldGatherDescriptor = try device.createBufferDescriptor(.worldGatherCache, 0, 0)
                }

                let refresh = ref .gatherRefreshPipelines[cast(u32, hardware)]
                if not refresh.id
                {
                    let text = gatherSource(false, false, true, hardware)
                    deref refresh = try effectOf(device, interactive, gatherShaders(text, false, true, hardware))
                }

                .gatherRefreshPipeline = deref refresh

                // The table holds 131072 uvec4 entries, all free at first, then the counts of the
                // claims and two entries for each of 32768 claims, as `gathersurface.glsl` counts them.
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
                    let text = source(TemporalSource, GatherTemporal)
                    deref temporal = try effectPipeline(device, interactive, "temporal.comp", text, GatherTemporal)
                }
            }

            let pipeline = diagnostics ? ref .verifyPipeline : ref .gatherPipelines[cast(u32, hardware)]
            if not pipeline.id
            {
                let text = gatherSource(diagnostics, hardware: hardware)
                deref pipeline = try effectOf(device, interactive, gatherShaders(text, diagnostics, false, diagnostics ? device.features().rayQuery : hardware))
            }

            if not diagnostics
            {
                .gatherPipeline = deref pipeline
            }
        }

        if (settings.debugView != .None or diagnostics) and not .debugPipeline.id
        {
            .debugPipeline = try device.createPipeline(debugDesc(fullScreenVertex, source(DebugSource)))
        }

        if frame.samples <= 1
        {
            try .prepareDepthCopy(device, fullScreenVertex)
        }

        if reflects or
           settings.occlusion.enabled or
           settings.reflections.enabled or
           settings.diffuse.enabled
        {
            try ensure(device, ref .guidePipeline, "guide.comp", GuideSource)
        }

        if antiAliasing
        {
            try ensure(device, ref .antiAliasingPipeline, "taa.comp", TaaSource)
        }

        if opaqueCopy
        {
            try ensure(device, ref .opaqueCopyPipeline, "opaquecopy.comp", OpaqueSource)
        }

        if settings.occlusion.enabled
        {
            try ensure(device, ref .gtaoPipeline, "gtao.comp", GtaoSource)
            try ensure(device, ref .temporalPipelines[cast(u32, ScreenTemporalSignal.Occlusion)], "temporal.comp", TemporalSource, OcclusionTemporal)
        }

        if settings.reflections.enabled or reflects
        {
            try ensure(device, ref .temporalPipelines[cast(u32, ScreenTemporalSignal.Reflections)], "temporal.comp", TemporalSource, ReflectionTemporal)
        }

        if settings.reflections.enabled
        {
            try ensure(device, ref .tracePipelines[0], "trace.comp", TraceSource)
            try ensure(device, ref .resolvePipelines[0], "resolve.comp", ResolveSource)
        }

        if settings.diffuse.enabled
        {
            try ensure(device, ref .temporalPipelines[cast(u32, ScreenTemporalSignal.Diffuse)], "temporal.comp", TemporalSource, DiffuseTemporal)
            try ensure(device, ref .resolvePipelines[1], "resolve.comp", ResolveSource, DiffuseResolve)
            if not .tracePipelines[1].id
            {
                .tracePipelines[1] = try compute(device, "trace.comp", cast(string, diffuseTraceBody()), DiffuseTrace)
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

        for ref pipeline in .gatherPipelines
        {
            releaseOptional(device, pipeline)
        }

        for ref pipeline in .gatherRefreshPipelines
        {
            releaseOptional(device, pipeline)
        }

        .gatherPipeline        = {}
        .gatherRefreshPipeline = {}
        releaseOptional(device, ref .fogComposePipeline)
        releaseOptional(device, ref .guidePipeline)
        releaseOptional(device, ref .gtaoPipeline)
        releaseOptional(device, ref .gatherPlacementPipeline)
        releaseOptional(device, ref .gatherFilterPipeline)
        releaseOptional(device, ref .worldGatherPipeline)
        releaseOptional(device, ref .verifyPipeline)
        releaseOptional(device, ref .tracedOcclusionPipeline)
        releaseOptional(device, ref .tracedShadowPipeline)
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
        .previousParticleFog.clear()
        device.destroySampler(.nearestSampler)
        device.destroySampler(.linearSampler)
        device.destroyDescriptor(.surfaceEntry)
        if .worldGatherDescriptor.index != 0
        {
            device.destroyDescriptor(.worldGatherDescriptor)
        }

        device.destroyBuffer(.worldGatherCache)
        .worldGatherCache      = {}
        .worldGatherDescriptor = {}

        device.destroyBuffer(.surfaceCache)
        .surfaceEntry = {}
        .surfaceCache = {}
        .surfaceFrame = 0
        .claimParity  = 0
        device.destroyBuffer(.views)
        .prepared = false
    }

    // Drops the light the gather keeps at world cells, which another scene cannot reuse. The next
    // gather starts from an empty table.
    mtd forgetSurfaces(device: IDevice)
    {
        if not .surfaceCache.isValid()
        {
            return
        }

        device.destroyDescriptor(.surfaceEntry)
        device.destroyBuffer(.surfaceCache)
        .surfaceEntry = {}
        .surfaceCache = {}
        .surfaceFrame = 0
        .claimParity  = 0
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
    mtd updateReflectionAge(world: *const RenderWorld, environment: *const EnvironmentRecord, sun: RenderLight, inputs: ReflectionInputs)
    {
        let records = world.lights.records.toSlice()
        let lights  = Swag.makeSlice(cast([*] const u8, records.buffer), records.count * #sizeof(RenderLight))
        let sky     = Swag.makeSlice(cast([*] const u8, environment), #sizeof(EnvironmentRecord))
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
        record.exposure               = {temporal.exposure, temporal.previousExposure, temporal.exposure / Math.max(temporal.previousExposure, 1e-8), .clearDepth}
        record.samplers               = [.nearest.index, .linear.index, cast #bit (u32, .fogBounds.x), cast #bit (u32, .fogBounds.y)]
        record.lens                   = {temporal.lens.x, temporal.lens.y, temporal.previousLens.x, temporal.previousLens.y}
        try device.writeBuffer(.views, 0, Swag.makeSlice(cast([*] const u8, ref record), #sizeof(ScreenView)))
        .clearDepth = temporal.lens.y != 0 ? temporal.lens.x + temporal.lens.y : record.projection.w / (1 + record.projection.z)
    }

    // Returns the guide of the signals of `size`, adding its dispatch to `dispatches` the first
    // time this frame needs it.
    mtd guide(graph: *RenderGraph, size: {width: u32, height: u32, scale: u32}, dispatches: *Array!{ScreenDispatch})->GraphResource
        where ends dispatches
        where ends graph
    {
        let index = size.scale - 1
        if .guides[index].isValid()
        {
            return .guides[index]
        }

        let name      = size.scale == 1 ? "signal guide" : "half-resolution signal guide"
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
    mtd declareTemporal(graph: *RenderGraph, settings: ScreenSpaceSettings, name, lengthName: string, signal, hitDistance: GraphResource, size: {width: u32, height: u32, scale: u32}, width, height: u32, kind: ScreenTemporalSignal, previousDepth: GraphResource, depthValid: bool, dispatches: *Array!{ScreenDispatch}, gatherState: {current: GraphResource, previous: GraphResource} = {{}, {}})->GraphResource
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
    mtd declare(graph: *RenderGraph, settings: ScreenSpaceSettings, gbuffer: GraphResource, width, height: u32, historyValid, hybridReflections: bool)->ScreenLightingInputs
        where ends .dispatches
        where ends graph
    {
        // Advance even when the gather is disabled so that re-enabling it rejects stale hits.
        .surfaceFrame = .surfaceFrame == Swag.U32.Max ? 1 : .surfaceFrame + 1
        .dispatches.clear()
        .gbuffer = gbuffer
        .guides  = [{}, {}]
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

        // Only ray hits use the mipmapped lit scene. After a gap, capture the
        // new frame before tracing against it.
        .lit = {}
        var previousLit: GraphResource
        .diagnostics = {}
        let gather = .gatherTracing.active and .probes.volume != 0
        if settings.reflections.enabled or (settings.diffuse.enabled and not gather)
        {
            let lit = graph.createReprojectedHistory("lit scene", {width: width, height: height, format: .Rgba16Float, mipmaps: true, renderable: true})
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
        while true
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

        if previousLit.isValid() and settings.reflections.enabled and not hybridReflections
        {
            let traced = settings.reflections
            let trace  = Shading.ScreenTracePush{view: view, iterations: traced.iterations, maxRoughness: traced.maxRoughness, thickness: traced.thickness, distance: traced.distance}
            result.reflections = .declareTraced(graph, settings, "reflections", "reflection history length", 0, trace, traced.resolution, traced.samples, hzb, layout.levels, width, height, previousLit, linearDepth.previous, false)
        }

        if gather
        {
            let gathered = .declareGather(graph, settings, width, height)
            result.diffuse     = gathered.radiance
            result.gatherState = gathered.state
        }
        else if previousLit.isValid() and settings.diffuse.enabled
        {
            let traced = settings.diffuse
            let trace  = Shading.ScreenTracePush{view: view, iterations: traced.iterations, maxRoughness: 1, thickness: traced.thickness, distance: traced.distance}
            result.diffuse = .declareTraced(graph, settings, "indirect diffuse", "indirect diffuse history length", 1, trace, traced.resolution, traced.samples, hzb, layout.levels, width, height, previousLit, linearDepth.previous, true)
        }

        .history = {result.occlusion, result.reflections, result.diffuse}
        return result
    }

    // Creates the pipeline that copies a depth image into a single-sampled scene color, once.
    mtd prepareDepthCopy(device: IDevice, fullScreenVertex: string) fail
    {
        if not .depthCopyPipeline.id
        {
            let depthCopyText = source(DepthCopySource)
            .depthCopyPipeline = try device.createPipeline(depthCopyDesc(fullScreenVertex, depthCopyText))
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
        var mask: {current: GraphResource, previous: GraphResource}

        // The last transparent draw may have left the viewport. Read the
        // previous mask once more, without producing a new one or copying color.
        if reactive or (valid and response > 0 and .wroteMask)
        {
            mask = graph.createReprojectedHistory("anti-aliasing reactive mask", {width: width, height: height, format: .R32Float, mipmaps: false, storage: true})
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
        .litCopy = TransmissionCopyPass{pipeline: pipeline, sceneColor: sceneColor, copy: .lit, gbuffer: .gbuffer}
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
    mtd declareTracedShadow(graph: *RenderGraph, screen: ScreenSpaceSettings, settings: TracedShadowSettings, tracing: ScreenShadowTracing, width, height: u32)->GraphResource
        where ends .dispatches
        where ends graph
    {
        let size      = signalSize(settings.resolution, width, height)
        let reach     = Math.max(settings.distance, 0)
        let raw       = graph.createTexture("traced shadow", {width: size.width, height: size.height, format: .Rgba16Float, mipmaps: false, storage: true})
        var constants = TracedShadowConstants{trace: tracing.constants}
        constants.trace.passTables = [.viewDescriptor.index, 0, 0, 0]
        constants.trace.passParams = [size.width | (size.height << 16), Math.clamp(settings.rays, 1, 16) | (size.scale << 8), cast #bit (u32, reach), 0]
        constants.extra = [cast #bit (u32, tracing.toward.x), cast #bit (u32, tracing.toward.y), cast #bit (u32, tracing.toward.z), cast #bit (u32, tracing.sinRadius)]

        let tables   = #offsetof(TracedShadowConstants.trace) + #offsetof(TraceConstants.passTables)
        var dispatch = ScreenDispatch.of(.tracedShadowPipeline, constants, size.width, size.height)
        dispatch.bind(tables + 4, .gbuffer, .Depth)
        dispatch.bind(tables + 8, .gbuffer, .Color, 0)
        dispatch.bind(tables + 12, raw, .Storage)
        let pass = graph.addPass("traced shadow", .Compute)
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
    mtd declareDebug(graph: *RenderGraph, settings: ScreenSpaceSettings, display: GraphResource, width, height: u32, exposure: f32)->maybe *ScreenDebugPass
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

        case .Normals, .Roughness:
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

        .debugPass = ScreenDebugPass{pipeline: .debugPipeline, display: display, source: source, kind: kind, color: color}
        .debugPass.constants = Shading.DebugViewPush{mode: .diagnostics.isValid() ? 8 : cast(u32, settings.debugView) - 1,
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

// Minimum samples across the shorter axis of a reduced lighting signal.
private const MinSignalEdge = 480_u32

// Half-rate signals alternate the four pixels of a block. Keep all pixels
// when that pattern would leave fewer samples than the minimum.
func signalSize(resolution: ScreenSpaceResolution, width, height: u32)->{width: u32, height: u32, scale: u32}
{
    if resolution == .Half and (Math.min(width, height) + 1) / 2 >= MinSignalEdge
    {
        return {(width + 1) / 2, (height + 1) / 2, 2}
    }

    return {width, height, 1}
}

// Reflection presets use their selected ray rate at every viewport size.
func reflectionSignalSize(resolution: ScreenSpaceResolution, width, height: u32)->{width: u32, height: u32, scale: u32}
{
    if resolution == .Half
    {
        return {(width + 1) / 2, (height + 1) / 2, 2}
    }

    return {width, height, 1}
}

// Glass and transparent visibility sample normalized coordinates. Their grid
// can stop between quarter and full rate without changing the sampling pattern.
func transparentSignalSize(resolution: ScreenSpaceResolution, width, height: u32)->{columns: u32, rows: u32}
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
        let size      = signalSize(settings.occlusion.resolution, width, height)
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
    mtd horizonOcclusion(occlusion: AmbientOcclusionSettings, raw: GraphResource, size: {width: u32, height: u32, scale: u32})->ScreenDispatch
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
    // scene, in the layout of `shaders/tracedocclusion.comp`.
    mtd tracedOcclusion(occlusion: AmbientOcclusionSettings, raw: GraphResource, size: {width: u32, height: u32, scale: u32})->ScreenDispatch
    {
        var constants = .occlusionTracing.constants
        constants.passTables = [.viewDescriptor.index, 0, 0, cast #bit (u32, occlusion.radius)]
        constants.passParams = [0, size.width | (size.height << 16), cast #bit (u32, Math.clamp(occlusion.falloff, 0.01, 1)), Math.clamp(occlusion.rays, 1, 255) | (size.scale << 8)]
        var result = ScreenDispatch.of(.tracedOcclusionPipeline, constants, size.width, size.height)
        result.bind(#offsetof(TraceConstants.passTables) + 4, .gbuffer, .Depth)
        result.bind(#offsetof(TraceConstants.passTables) + 8, .gbuffer, .Color, 0)
        result.bind(#offsetof(TraceConstants.passParams), raw, .Storage)
        return result
    }

    // The diagnostic pass evaluates each receiver directly. The adaptive pass shares one
    // workgroup across a jittered 16 by 16 tile, including the partial tiles on both edges.
    // The shading pass reads the filtered radiance and its temporal state together.
    mtd declareGather(graph: *RenderGraph, settings: ScreenSpaceSettings, width, height: u32)->{radiance: GraphResource, state: GraphResource}
    {
        let mode      = settings.diffuse.finalGather
        let verify    = mode != .Adaptive
        let size      = signalSize(verify ? .Full : settings.diffuse.resolution, width, height)
        let name      = verify ? "probe visibility diagnostics" : "adaptive final gather"
        let raw       = graph.createTexture(name, {width: size.width, height: size.height, format: .Rgba16Float, mipmaps: false, storage: true})
        var constants = .gatherTracing.constants
        constants.passTables = [.viewDescriptor.index, 0, 0, .probes.volume]
        constants.passParams = verify ? [.probes.data, 0, cast(u32, mode), 0] : [0, size.scale, .probes.data, 0]
        let pipeline = verify ? .verifyPipeline : .gatherPipeline
        var dispatch = ScreenDispatch.of(pipeline, constants, width, height)
        dispatch.bind(#offsetof(TraceConstants.passTables) + 4, .gbuffer, .Depth)
        dispatch.bind(#offsetof(TraceConstants.passTables) + 8, .gbuffer, .Color, 0)
        if verify
        {
            let pass = graph.addPass(name, .Compute)
            .readGBuffer(graph, pass)
            if .gatherTracing.top.isValid()
            {
                graph.read(pass, .gatherTracing.top)
            }

            graph.read(pass, .probes.resources.irradiance)
            graph.read(pass, .probes.resources.visibility)
            graph.read(pass, .probes.resources.data)
            graph.write(pass, raw)
            dispatch.bind(#offsetof(TraceConstants.passParams) + 4, raw, .Storage)
            .dispatches.add(dispatch)
            .diagnostics = raw
            return {{}, {}}
        }

        let state = graph.createReprojectedHistory("gather history length", {width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true})
        dispatch.groupsX = (width + 15) / 16 + 1
        dispatch.groupsY = (height + 15) / 16 + 1

        // Four adaptive probes per tile. See atlasCell in gatherprobe.glsl.
        const Extra   = #sizeof(TraceConstants)
        const History = Extra + 16
        let atlas     = graph.createReprojectedHistory("screen probe history", {width: dispatch.groupsX * 4, height: dispatch.groupsY * 13, format: .Rgba32Float, mipmaps: false, storage: true})
        let proposals = graph.createTexture("screen probe proposals", {width: dispatch.groupsX * 4, height: dispatch.groupsY * 10, format: .Rgba32Float, mipmaps: false, storage: true})

        // Placement selects one previous receiver for all eight rays.
        // Trace and placement must agree on the atlas and camera cut.
        let placement     = graph.addPass("screen probe placement", .Compute)
        var prepareProbes = ScreenDispatch.of(.gatherPlacementPipeline, constants, width, height)
        prepareProbes.groupsX = dispatch.groupsX
        prepareProbes.groupsY = dispatch.groupsY
        prepareProbes.bind(#offsetof(TraceConstants.passTables) + 4, .gbuffer, .Depth)
        prepareProbes.bind(#offsetof(TraceConstants.passTables) + 8, .gbuffer, .Color, 0)
        prepareProbes.bind(#offsetof(TraceConstants.passParams), proposals, .Storage)
        .readGBuffer(graph, placement)
        graph.read(placement, .probes.resources.irradiance)
        graph.read(placement, .probes.resources.visibility)
        graph.read(placement, .probes.resources.data)
        if .previousDepthValid and
           graph.isHistoryValid(atlas.previous) and
           graph.isHistoryValid(state.previous)
        {
            prepareProbes.constants[History / 4 + 3] = 1 | (Math.min(.probes.age, 32) << 2)
            prepareProbes.bind(History, atlas.previous, .Texture)
            prepareProbes.bind(#offsetof(TraceConstants.passParams) + 12, state.previous, .Texture)
            graph.read(placement, atlas.previous)
            graph.read(placement, state.previous)
            if .cut.isValid()
            {
                prepareProbes.constants[History / 4 + 3] |= 2
                prepareProbes.bind(History + 8, .cut, .Texture)
                graph.read(placement, .cut)
            }
        }

        var worldCache: GraphResource
        if .worldGatherCache.isValid() and .probes.edited != Swag.U32.Max
        {
            worldCache = graph.importBuffer("world directional radiance", .worldGatherCache)
            graph.read(placement, worldCache)
            prepareProbes.constants[Extra / 4]     = .worldGatherDescriptor.index
            prepareProbes.constants[Extra / 4 + 1] = .probes.gather
            prepareProbes.constants[Extra / 4 + 2] = .probes.edited
        }

        if .previousDepthValid
        {
            prepareProbes.bind(History + 4, .previousDepth, .Texture)
            graph.read(placement, .previousDepth)
            prepareProbes.constants[Extra / 4 + 3] = cast #bit (u32, Math.min(settings.temporal.depthTolerance, 0.02))
        }

        graph.write(placement, proposals)
        .dispatches.add(prepareProbes)

        let pass = graph.addPass(name, .Compute)
        .readGBuffer(graph, pass)
        if .gatherTracing.top.isValid()
        {
            graph.read(pass, .gatherTracing.top)
        }

        graph.read(pass, .probes.resources.irradiance)
        graph.read(pass, .probes.resources.visibility)
        graph.read(pass, .probes.resources.data)
        if .previousDepthValid and graph.isHistoryValid(state.previous)
        {
            dispatch.bind(#offsetof(TraceConstants.passParams) + 12, state.previous, .Texture)
            graph.read(pass, state.previous)
        }

        // passExtra in raytrace.glsl follows TraceConstants. Importing the persistent buffer
        // orders storage reads and writes across dispatches, including frames in flight.
        if graph.resources[.gbuffer.id - 1].desc.colorCount >= 3
        {
            dispatch.bind(Extra, .gbuffer, .Color, 2)
        }

        dispatch.constants[Extra / 4 + 1] = .surfaceEntry.index
        dispatch.constants[Extra / 4 + 2] = .surfaceFrame
        .claimParity ^= 2
        dispatch.constants[Extra / 4 + 3] = .claimParity | cast(u32, .previousDepthValid)
        let cells = graph.importBuffer("gather surface cache", .surfaceCache)
        graph.write(pass, cells)

        dispatch.bind(History + 4, atlas.current, .Storage)
        graph.write(pass, atlas.current)
        if prepareProbes.constants[History / 4 + 3] != 0
        {
            dispatch.bind(History, atlas.previous, .Texture)
            graph.read(pass, atlas.previous)
        }

        dispatch.bind(#offsetof(TraceConstants.passParams), proposals, .Texture)
        graph.read(pass, proposals)
        .dispatches.add(dispatch)

        // The cells the rays claimed are refreshed together, one claim a lane: a ray that lit a
        // cell on its way held back the other rays of its thread.
        let refreshPass = graph.addPass("gather cell refresh", .Compute)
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
        refresh.constants[Extra / 4 + 3] = .claimParity | cast(u32, .previousDepthValid)
        refresh.groupsX                  = GatherClaims / 64
        refresh.groupsY                  = 1
        .dispatches.add(refresh)

        // All tiles must have published their sectors before adjacent
        // probes can be filtered. The atlas itself stays temporally filtered.
        let filterPass = graph.addPass("screen probe spatial filter", .Compute)
        .readGBuffer(graph, filterPass)
        graph.read(filterPass, atlas.current)
        graph.write(filterPass, raw)
        let filterConstants: [6] u32 = [.viewDescriptor.index, 0, 0, 0, 0, size.scale]
        var spatial = ScreenDispatch.of(.gatherFilterPipeline, filterConstants, width, height)
        spatial.groupsX = dispatch.groupsX
        spatial.groupsY = dispatch.groupsY
        spatial.bind(4, .gbuffer, .Depth)
        spatial.bind(8, .gbuffer, .Color, 0)
        spatial.bind(12, atlas.current, .Texture)
        spatial.bind(16, raw, .Storage)
        .dispatches.add(spatial)

        if worldCache.isValid()
        {
            let update = graph.addPass("world gather update", .Compute)
            graph.read(update, atlas.current)
            graph.write(update, worldCache)
            let publishConstants: [4] u32 = [0, .worldGatherDescriptor.index, .probes.gather, .probes.edited]
            var publish = ScreenDispatch.of(.worldGatherPipeline, publishConstants, width, height)
            publish.groupsX = dispatch.groupsX
            publish.groupsY = dispatch.groupsY
            publish.bind(0, atlas.current, .Texture)
            .dispatches.add(publish)
        }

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
                                        state)
        return {radiance, state.current}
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
