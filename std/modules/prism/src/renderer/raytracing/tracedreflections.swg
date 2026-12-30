#global internal

using Core, Core.Math

// Returns the text of a pass of the traced reflections. Call it through `#run`.
func reflectionShader(entry, name: string, source: [..] const u8)->StageSource
{
    return stageOf(entry, [SwagCommon, SwagScreenSpace, SwagReflections, swagFile(name, source)])
}

// What the passes of the traced reflections share.
const SwagReflections = #run swagFile("tracedreflections.swg", #include("shaders/tracedreflections.swg"))

private func reflectionScreenShader()->StageSource
{
    let screen = swagFile("screen.swg", #include("shaders/tracedreflections.screen.swg"))
    return stageOf("traceScreenReflections", [SwagCommon, SwagScreenSpace, SwagReflections, SwagHitHistory, screen])
}

// Records the trace of the traced reflections, 
// whose descriptors of the graph's resources are filled when it records.
struct TracedReflectionTrace
{
    pipeline:  PipelineHandle
    constants: Shading.ReflectionTracePush
    gbuffer:   GraphResource
    misses:    GraphResource
    rays:      GraphResource
    radiance:  GraphResource
    cache:     GraphResource
}

impl IRenderPass for TracedReflectionTrace
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        constants.depth    = graph.depthDescriptor(.gbuffer).index
        constants.normals  = graph.colorDescriptor(.gbuffer, 0).index
        constants.rays     = graph.storageDescriptor(.rays).index
        constants.radiance = graph.storageDescriptor(.radiance).index
        constants.cache    = .cache.isValid() ? graph.bufferDescriptor(.cache).index : Shading.NoCache
        constants.misses   = graph.bufferDescriptor(.misses).index
        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.dispatchIndirect(graph.buffer(.misses), 0)
    }
}

enum ReflectionTraceKind: u32
{
    General
    VirtualBaseColor
    MaterialFactors
    EmitterFactors
    Unlit
}

// Glossy reflections traced through the scene (std.prism.023), for the rough lobes and for the
// rays the screen-space reflections miss ([[Prism.TracedReflectionSettings]]).
//
// Each GGX ray tests the depth hierarchy first. A compact list carries unresolved rays into
// one indirect dispatch through the scene. The spatial resolve and temporal denoiser reuse both
// kinds of hits in the same history, and the final pass masks unsupported receivers.
//
// It runs where the device runs the screen-space passes
// ([[TracedReflections.supports]]); the pipelines are compiled by the first frame that needs them.
#[Swag.NoCopy]
struct TracedReflections
{
    prepared:        bool
    materials:       TraceMaterials     // Of the scene that the last prepared frame traces.
    traces:          TraceVariants
    specializedTraces: [cast(u32, ReflectionTraceKind.Unlit)] TraceVariants
    traceKind:       ReflectionTraceKind
    clearPipeline:   PipelineHandle
    screenPipeline:  PipelineHandle
    resolvePipeline: PipelineHandle
    composePipeline: PipelineHandle
    parameters:      BufferHandle     // The parameters of the frame.
    parameterEntry:  Descriptor
    record:          Shading.ReflectionParameters
    clearMisses:     ScreenDispatch
    screenTrace:     ScreenDispatch
    finalizeMisses:  ScreenDispatch
    trace:           TracedReflectionTrace
    dispatches:      Array!{ScreenDispatch}     // The guide when the frame needs one, the resolve, shared denoiser and composition dispatches.
}

impl TracedReflections
{
    const ClearShaders   = ShaderSources{compute: #run reflectionShader("clearReflectionMisses", "clear.swg", #include("shaders/tracedreflections.clear.swg")), name: "tracedreflections.clear.comp"}
    const ScreenShaders  = ShaderSources{compute: #run reflectionScreenShader(), name: "tracedreflections.screen.comp"}
    const ResolveShaders = ShaderSources{compute: #run reflectionShader("resolveTracedReflections", "resolve.swg", #include("shaders/tracedreflections.resolve.swg")), name: "tracedreflections.resolve.comp"}
    const ComposeShaders = ShaderSources{compute: #run reflectionShader("composeReflections", "compose.swg", #include("shaders/tracedreflections.compose.swg")), name: "tracedreflections.compose.comp"}

    // The trace, through the software hierarchy, then through the acceleration structure.
    private const TraceSwag: [4] StageSource = [#run traceShader(.None), #run traceShader(.TopOnly),
                                                #run traceShader(.VirtualBaseColor), #run traceShader(.TopOnly | .VirtualBaseColor)]
    private const TraceNames: [4] string = ["tracedreflections.trace.comp", "tracedreflections.hardware.comp",
                                           "tracedreflections.virtual.comp", "tracedreflections.virtual.hardware.comp"]
    #assert(#sizeof(Shading.ReflectionTracePush) <= 128)

    // The reflections of the glass, on a device without ray queries, then with them.
    private const GlassSwag: [2] StageSource = [#run glassShader(.None), #run glassShader(.Top)]

    // The G-buffer and the software BVH both use the screen-space passes' compute features.
    func supports(features: DeviceFeatures)->bool => ScreenSpaceLighting.supports(features)

    // Returns the description of a trace. It borrows the text of the stage.
    private func traceDesc(stage: *const TraceStage)->ComputePipelineDesc
    {
        return {shaders: stage.sources(), pushConstantBytes: cast(u32, #sizeof(Shading.ReflectionTracePush))}
    }

    private func chooseTraceKind(virtualBaseColor, factors, unlit, emitterFactors: bool)->ReflectionTraceKind
    {
        if virtualBaseColor
        {
            return .VirtualBaseColor
        }

        if unlit
        {
            return .Unlit
        }

        if emitterFactors
        {
            return .EmitterFactors
        }

        return factors ? .MaterialFactors : .General
    }

    // Returns the trace for the materials of a scene.
    func traceStage(hardware: bool, materials: TraceMaterials, virtualBaseColor = false, factors = false, unlit = false, emitterFactors = false)->TraceStage
    {
        return traceStageFor(hardware, materials, chooseTraceKind(virtualBaseColor, factors, unlit, emitterFactors))
    }

    private func traceStageFor(hardware: bool, materials: TraceMaterials, kind: ReflectionTraceKind)->TraceStage
    {
        var mode = hardware ? Shading.TraceMode.TopOnly : Shading.TraceMode.None
        switch kind
        {
        case .General:          break
        case .VirtualBaseColor: mode |= .VirtualBaseColor
        case .MaterialFactors:  mode |= .CoverageFactors
        case .EmitterFactors:   mode |= .CoverageFactors | .FactorMeshEmitters
        case .Unlit:            mode |= .UnlitScene
        }

        var stage = TraceStage.of(traceShaders(hardware, kind == .VirtualBaseColor), mode, .Panes | .Shells, materials)
        switch kind
        {
        case .EmitterFactors:
            stage.name = hardware ? "tracedreflections.emitters.factors.hardware.comp" : "tracedreflections.emitters.factors.comp"
        case .Unlit:
            stage.name = hardware ? "tracedreflections.unlit.hardware.comp" : "tracedreflections.unlit.comp"
        default:
            break
        }

        return stage
    }

    // Returns the stage of the trace, for any material.
    func traceShaders(hardware: bool, virtualBaseColor = false)->ShaderSources
    {
        let index = cast(u32, hardware) | cast(u32, virtualBaseColor) << 1
        return {compute: TraceSwag[index], name: TraceNames[index]}
    }

    private func glassDesc(device: IDevice)->ComputePipelineDesc
    {
        return {shaders: glassShaders(device.features().rayQuery), pushConstantBytes: cast(u32, #sizeof(Shading.GlassTracePush))}
    }

    // Returns the stage of the reflections of the glass.
    func glassShaders(hasTop: bool)->ShaderSources
    {
        return {compute: GlassSwag[hasTop ? 1 : 0], name: "tracedreflections.glass.comp"}
    }

    // Returns the text of the reflections of the glass.
    private func glassShader(mode: Shading.TraceMode)->StageSource
    {
        let files = [SwagCommon, SwagScreenSpace, SwagProbes, SwagReflections, RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights,
                     swagFile("tracedlighting.swg", #include("shaders/tracedlighting.swg")), swagFile("glass.swg", #include("shaders/tracedreflections.glass.swg"))]
        return stageOf("traceGlassReflections", files, [cast(u64, mode | .Panes | .Films)])
    }

    // Returns the text of the trace.
    private func traceShader(mode: Shading.TraceMode)->StageSource
    {
        let virtualFiles = (mode & .VirtualBaseColor) != .None ? Streaming.SwagVirtualTextureSampling : []
        let files        = [SwagCommon, SwagScreenSpace, SwagProbes, SwagRadianceCache, SwagReflections, RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights,
                            virtualFiles, swagFile("tracedlighting.swg", #include("shaders/tracedlighting.swg")), swagFile("trace.swg", #include("shaders/tracedreflections.trace.swg"))]
        return stageOf("traceReflections", files, [cast(u64, mode | .Panes | .Shells)])
    }

    // Returns the pipeline of a pass.
    private func screenDesc(shaders: ShaderSources)->ComputePipelineDesc
    {
        return {shaders: shaders, pushConstantBytes: ScreenDispatch.PushConstantBytes}
    }

    // Starts building the reflection passes that every scene uses. The trace waits for the materials of a scene.
    internal func preparePipelines(device: Gpu.IPipelinePreparation)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        device.prepareCompute(screenDesc(ClearShaders))
        device.prepareCompute(screenDesc(ScreenShaders))
        device.prepareCompute(screenDesc(ResolveShaders))
        device.prepareCompute(screenDesc(ComposeShaders))
    }

    // Starts building the trace that `materials` need.
    internal func prepareTrace(device: *VulkanDevice, hardware: bool, materials: TraceMaterials, factors = false, unlit = false, emitterFactors = false)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        let stage = traceStage(hardware, materials, factors: factors, unlit: unlit, emitterFactors: emitterFactors)
        device.prepareComputePipeline(traceDesc(ref stage))
    }

    func adoptGlass(device: *VulkanDevice)->PipelineHandle
    {
        return device.adoptCompute(glassDesc(device))
    }

    // Prefers the requested traversal even while the factor variant compiles. The whole
    // software trace can stand in only while neither pipeline for ray queries is ready.
    mtd const traceFor(hardware: bool)->PipelineHandle
    {
        let variants = .traceKind == .General ? ref .traces : ref .specializedTraces[cast(u32, .traceKind) - 1]
        let pipeline = .traceOn(variants, hardware)
        return hardware and not pipeline.isValid() ? .traceOn(variants, false) : pipeline
    }

    private mtd const traceOn(variants: *const TraceVariants, hardware: bool)->PipelineHandle
    {
        let pipeline = variants.find(.materials, hardware)
        return .traceKind != .General and .traceKind != .VirtualBaseColor and not pipeline.isValid() ? .traces.find(.materials, hardware) : pipeline
    }

    mtd adoptPipelines(device: *VulkanDevice, hardware: bool, materials: TraceMaterials, virtualBaseColor = false, factors = false, unlit = false, emitterFactors = false)->bool
    {
        .materials = materials
        .traceKind = chooseTraceKind(virtualBaseColor, factors, unlit, emitterFactors)
        let variants = .traceKind == .General ? ref .traces : ref .specializedTraces[cast(u32, .traceKind) - 1]
        let trace = variants.slot(materials, hardware)
        if not trace.isValid()
        {
            let stage = traceStageFor(hardware, materials, .traceKind)
            deref trace = device.adoptCompute(traceDesc(ref stage))
        }

        if not .clearPipeline.isValid()
        {
            .clearPipeline = device.adoptCompute(screenDesc(ClearShaders))
        }

        if not .screenPipeline.isValid()
        {
            .screenPipeline = device.adoptCompute(screenDesc(ScreenShaders))
        }

        if not .resolvePipeline.isValid()
        {
            .resolvePipeline = device.adoptCompute(screenDesc(ResolveShaders))
        }

        if not .composePipeline.isValid()
        {
            .composePipeline = device.adoptCompute(screenDesc(ComposeShaders))
        }

        return .traceFor(hardware).isValid() and
               .clearPipeline.isValid() and
               .screenPipeline.isValid() and
               .resolvePipeline.isValid() and
               .composePipeline.isValid()
    }

    func createGlassPipeline(device: IDevice)->PipelineHandle fail
    {
        return try device.createComputePipeline(glassDesc(device))
    }

    private func missBufferBytes(width, height: u32)->u64
    {
        return #sizeof(Shading.ReflectionMissHeader) + cast(u64, width) * height * #sizeof(u32)
    }

    // Compiles the pipelines and creates the parameter buffer, once, then writes the parameters
    // of a frame of `width` by `height` pixels. With `adopted`, [[adoptPipelines]] supplies the
    // pipelines, and a trace still compiling keeps its stand-in.
    mtd prepare(device: IDevice, settings: TracedReflectionSettings, screen: ScreenSpaceSettings, width, height: u32, hardware, adopted: bool, materials = TraceMaterials.Panes, virtualBaseColor = false, factors = false, unlit = false, emitterFactors = false) fail
    {
        let size = reflectionSignalSize(settings.resolution, width, height)
        if cast(u64, size.width) * size.height > Swag.U32.Max or
           missBufferBytes(size.width, size.height) > device.features().maxStorageBufferBytes
        {
            fail Errors.BadParameterError{"traced reflection miss list exceeds the device's storage buffer range"}
        }

        // A scene drawn before its top level exists starts with the software trace. That trace must
        // not pass for the hardware one afterward: on an Arc GPU, it costs close to ten times as much.
        .materials = materials
        .traceKind = chooseTraceKind(virtualBaseColor, factors, unlit, emitterFactors)
        let variants = .traceKind == .General ? ref .traces : ref .specializedTraces[cast(u32, .traceKind) - 1]
        let trace = variants.slot(materials, hardware)
        if not trace.isValid() and not (adopted and .traceFor(hardware).isValid())
        {
            let stage = traceStageFor(hardware, materials, .traceKind)
            deref trace = try device.createComputePipeline(traceDesc(ref stage))
        }

        if not .prepared
        {
            defer #fail .release(device)

            if not .clearPipeline.isValid()
            {
                .clearPipeline = try device.createComputePipeline(screenDesc(ClearShaders))
            }

            if not .screenPipeline.isValid()
            {
                .screenPipeline = try device.createComputePipeline(screenDesc(ScreenShaders))
            }

            if not .resolvePipeline.isValid()
            {
                .resolvePipeline = try device.createComputePipeline(screenDesc(ResolveShaders))
            }

            if not .composePipeline.isValid()
            {
                .composePipeline = try device.createComputePipeline(screenDesc(ComposeShaders))
            }

            .parameters     = try device.createBuffer(BufferDesc{size: #sizeof(Shading.ReflectionParameters), usage: .Storage}, [])
            .parameterEntry = try device.createBufferDescriptor(.parameters, 0, #sizeof(Shading.ReflectionParameters))
            .prepared       = true
        }

        var record: Shading.ReflectionParameters
        record.scale           = size.scale
        record.raySize         = [size.width, size.height]
        record.samples         = Math.clamp(settings.samples, 1, 8)
        record.maxRoughness    = settings.maxRoughness
        record.screenRoughness = screen.reflections.enabled ? Math.min(settings.screenRoughness, screen.reflections.maxRoughness) : -1
        record.distance        = settings.distance
        record.screenDistance  = screen.reflections.distance
        record.screenThickness = screen.reflections.thickness
        record.roughnessFade   = Math.max(settings.roughnessFade, 0)
        record.iterations      = screen.reflections.iterations
        record.minWeight       = Math.max(settings.minWeight, 0)
        .record                = record
        try device.writeBuffer(.parameters, 0, Swag.makeSlice(cast([*] const u8, ref record), #sizeof(Shading.ReflectionParameters)))
    }

    // Releases what `prepare` created.
    mtd release(device: IDevice)
    {
        .traces.release(device)
        for ref variants in .specializedTraces
        {
            variants.release(device)
        }

        if .clearPipeline.isValid()
        {
            device.destroyPipeline(.clearPipeline)
        }

        if .screenPipeline.isValid()
        {
            device.destroyPipeline(.screenPipeline)
        }

        if .resolvePipeline.isValid()
        {
            device.destroyPipeline(.resolvePipeline)
        }

        if .composePipeline.isValid()
        {
            device.destroyPipeline(.composePipeline)
        }

        if .parameterEntry.isValid()
        {
            device.destroyDescriptor(.parameterEntry)
        }

        device.destroyBuffer(.parameters)
        .clearPipeline   = {}
        .screenPipeline  = {}
        .resolvePipeline = {}
        .composePipeline = {}
        .parameters      = {}
        .parameterEntry  = {}
        .prepared        = false
    }

    // Declares the screen trace, scene traversal and reconstruction into the view graph.
    mtd declare(graph: *RenderGraph, screen: *ScreenSpaceLighting, settings: ScreenSpaceSettings, hzb, lit: GraphResource, scene: Shading.TraceScene, top: GraphResource, probes: ProbeResources, probeVolume: u32, cache: GraphResource, width, height: u32, previousProxy, currentProxy: u64, viewTextures: [..] const GraphResource = [],
                feedback = GraphResource{}, feedbackIndex = 0_u32, imagePublications: Shading.U32x4 = [0, 0, 0, 0])->GraphResource
        where ends .dispatches
        where ends graph
    {
        .dispatches.clear()
        let gbuffer    = screen.gbuffer
        let view       = screen.viewDescriptor.index
        let parameters = .parameterEntry.index
        let raySize    = .record.raySize
        let scale      = .record.scale

        // The rays, with what each brings back.
        let rays     = graph.createTexture("traced reflection rays", {width: raySize.x, height: raySize.y, format: .Rgba32Float, mipmaps: false, storage: true})
        let radiance = graph.createTexture("traced reflection light", {width: raySize.x, height: raySize.y, format: .Rgba16Float, mipmaps: false, storage: true})

        // Three indirect arguments and a count, followed by one cell index per miss.
        let missBytes = missBufferBytes(raySize.x, raySize.y)
        let misses    = graph.createBuffer("reflection screen misses", {size: missBytes, usage: .Storage | .Indirect})
        .clearMisses = ScreenDispatch.of(.clearPipeline, Shading.ReflectionClearPush{}, 1, 1)
        .clearMisses.bind(#offsetof(Shading.ReflectionClearPush.misses), misses, .Buffer)
        let clear = graph.addPass("clear reflection misses", .Compute)
        graph.write(clear, misses)

        let finalize = cast(u64, raySize.x) * raySize.y > Shading.ReflectionSingleRowCapacity
        .screenTrace = ScreenDispatch.of(.screenPipeline, Shading.ReflectionScreenPush{view: view, parameters: parameters, finalize: cast(u32, finalize)}, raySize.x, raySize.y)
        .screenTrace.bind(#offsetof(Shading.ReflectionScreenPush.depth), gbuffer, .Depth)
        .screenTrace.bind(#offsetof(Shading.ReflectionScreenPush.normals), gbuffer, .Color, 0)
        .screenTrace.bind(#offsetof(Shading.ReflectionScreenPush.rays), rays, .Storage)
        .screenTrace.bind(#offsetof(Shading.ReflectionScreenPush.radiance), radiance, .Storage)
        .screenTrace.bind(#offsetof(Shading.ReflectionScreenPush.misses), misses, .Buffer)
        let candidates = graph.addPass("traced reflection screen", .Compute)
        graph.read(candidates, gbuffer)
        graph.use(candidates, gbuffer, .DepthRead)
        graph.read(candidates, misses)
        graph.write(candidates, misses)
        if lit.isValid() and .record.screenRoughness >= 0
        {
            .screenTrace.bind(#offsetof(Shading.ReflectionScreenPush.hzb), hzb, .Texture)
            .screenTrace.bind(#offsetof(Shading.ReflectionScreenPush.lit), lit, .Texture)
            .screenTrace.bind(#offsetof(Shading.ReflectionScreenPush.previousDepth), screen.previousDepth, .Texture)
            .screenTrace.bind(#offsetof(Shading.ReflectionScreenPush.motion), gbuffer, .Color, 1)
            .screenTrace.bind(#offsetof(Shading.ReflectionScreenPush.cut), screen.cut, .Texture)
            graph.read(candidates, hzb)
            graph.read(candidates, lit)
            graph.read(candidates, screen.previousDepth)
            graph.read(candidates, screen.cut)
        }

        graph.write(candidates, rays)
        graph.write(candidates, radiance)

        .finalizeMisses = {}
        if finalize
        {
            .finalizeMisses = ScreenDispatch.of(.clearPipeline, Shading.ReflectionClearPush{finalize: 1}, 1, 1)
            .finalizeMisses.bind(#offsetof(Shading.ReflectionClearPush.misses), misses, .Buffer)
            let shape = graph.addPass("size reflection miss dispatch", .Compute)
            graph.read(shape, misses)
            graph.write(shape, misses)
        }

        let previous  = proxyPublicationWords(previousProxy)
        let constants = Shading.ReflectionTracePush{scene: scene, view: view, parameters: parameters, probeVolume: probeVolume,
                                                     proxyEdits: cast(u32, currentProxy > previousProxy),
                                                     previousProxyLow: previous.x, previousProxyHigh: previous.y,
                                                     virtualTextureFeedback: feedbackIndex, imagePublications: imagePublications}
        .trace = TracedReflectionTrace{pipeline: .traceFor(top.isValid()), constants: constants,
                                        gbuffer: gbuffer, misses: misses, rays: rays, radiance: radiance, cache: cache}
        let traced = graph.addPass("traced reflection trace", .Compute)
        if feedback.isValid()
        {
            graph.use(traced, feedback, .StorageWrite)
        }

        readViewTextures(graph, traced, viewTextures)
        graph.read(traced, gbuffer)
        graph.use(traced, gbuffer, .DepthRead)
        graph.read(traced, misses)
        graph.use(traced, misses, .IndirectArgument)
        if top.isValid()
        {
            graph.read(traced, top)
        }

        if probes.irradiance.isValid()
        {
            graph.read(traced, probes.irradiance)
            graph.read(traced, probes.visibility)
            graph.read(traced, probes.data)
        }

        if cache.isValid()
        {
            graph.write(traced, cache)
        }

        graph.use(traced, rays, .StorageRead)
        graph.use(traced, radiance, .StorageRead)
        graph.write(traced, rays)
        graph.write(traced, radiance)

        // The guide of the rays' resolution, the screen-space passes' own when they declared it.
        let size  = {width: raySize.x, height: raySize.y, scale: scale}
        let guide = screen.guide(graph, size, ref .dispatches)

        // Their light at every ray texel.
        let resolved    = graph.createTexture("traced reflection resolve", {width: raySize.x, height: raySize.y, format: .Rgba16Float, mipmaps: false, storage: true})
        let hitDistance = graph.createTexture("traced reflection hit distance", {width: raySize.x, height: raySize.y, format: .R32Float, mipmaps: false, storage: true})
        var resolve     = ScreenDispatch.of(.resolvePipeline, Shading.TracedReflectionResolvePush{view: view, parameters: parameters}, raySize.x, raySize.y)
        resolve.bind(#offsetof(Shading.TracedReflectionResolvePush.guide), guide, .Texture)
        resolve.bind(#offsetof(Shading.TracedReflectionResolvePush.rays), rays, .Texture)
        resolve.bind(#offsetof(Shading.TracedReflectionResolvePush.radiance), radiance, .Texture)
        resolve.bind(#offsetof(Shading.TracedReflectionResolvePush.destination), resolved, .Storage)
        resolve.bind(#offsetof(Shading.TracedReflectionResolvePush.hitDistance), hitDistance, .Storage)
        let resolving = graph.addPass("traced reflection resolve", .Compute)
        graph.read(resolving, guide)
        graph.read(resolving, rays)
        graph.read(resolving, radiance)
        graph.write(resolving, resolved)
        graph.write(resolving, hitDistance)
        .dispatches.add(resolve)

        // Screen and scene hits share the temporal history. Mask unsupported receivers after upsampling.
        let denoised = screen.declareTemporal(graph,
                                              settings,
                                              "traced reflections",
                                              "traced reflections history length",
                                              resolved,
                                              hitDistance,
                                              size,
                                              width,
                                              height,
                                              .Reflections,
                                              screen.previousDepth,
                                              screen.previousDepthValid,
                                              ref .dispatches)
        let composed = graph.createTexture("composed reflections", {width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true})
        var compose  = ScreenDispatch.of(.composePipeline, Shading.ReflectionComposePush{view: view, parameters: parameters}, width, height)
        compose.bind(#offsetof(Shading.ReflectionComposePush.depth), gbuffer, .Depth)
        compose.bind(#offsetof(Shading.ReflectionComposePush.normals), gbuffer, .Color, 0)
        compose.bind(#offsetof(Shading.ReflectionComposePush.signal), denoised, .Texture)
        compose.bind(#offsetof(Shading.ReflectionComposePush.composed), composed, .Storage)
        let composing = graph.addPass("traced reflection composition", .Compute)
        graph.read(composing, gbuffer)
        graph.use(composing, gbuffer, .DepthRead)
        graph.read(composing, denoised)
        graph.write(composing, composed)
        .dispatches.add(compose)
        return composed
    }
}
