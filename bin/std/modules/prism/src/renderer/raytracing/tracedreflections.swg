#global internal

using Core, Core.Math

// Parameters of the traced reflection passes, one record of a storage buffer, in the std430
// layout of `TracedReflectionParameters` in `shaders/tracedreflections.glsl`.
struct TracedReflectionParameters
{
    raySize:         [2] u32
    scale:           u32
    samples:         u32
    maxRoughness:    f32
    screenRoughness: f32
    distance:        f32
    screenDistance:  f32
    screenThickness: f32
    spread:          f32
    unused:          [2] f32
}

// Push constants of `shaders/tracedreflections.resolve.comp`.
struct TracedReflectionResolveConstants
{
    view:        u32
    guide:       u32
    parameters:  u32
    rays:        u32
    radiance:    u32
    destination: u32
    hitDistance: u32
}

// Push constants of `shaders/tracedreflections.compose.comp`.
struct TracedReflectionComposeConstants
{
    view:       u32
    depth:      u32
    normals:    u32
    parameters: u32
    signal:     u32
    screen:     u32
    composed:   u32
    radiance:   u32
}

// Records the trace of the traced reflections, whose push constants are those of the traced
// scene; the descriptors of the graph's resources are filled when it records.
struct TracedReflectionTrace
{
    pipeline:  PipelineHandle
    constants: TraceConstants
    gbuffer:   GraphResource
    rays:      GraphResource
    radiance:  GraphResource
    cache:     GraphResource
    groupsX:   u32
    groupsY:   u32
}

impl IRenderPass for TracedReflectionTrace
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        constants.passTables[1] = graph.depthDescriptor(.gbuffer).index
        constants.passTables[2] = graph.colorDescriptor(.gbuffer, 0).index
        constants.passParams[0] = graph.storageDescriptor(.rays).index
        constants.passParams[1] = graph.storageDescriptor(.radiance).index
        constants.passParams[3] = .cache.isValid() ? graph.bufferDescriptor(.cache).index : Swag.U32.Max
        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.dispatch(.groupsX, .groupsY)
    }
}

// Glossy reflections traced through the scene (std.prism.023), for the rough lobes and for the
// rays the screen-space reflections miss ([[Prism.TracedReflectionSettings]]).
//
// A frame declares the trace after the screen-space passes, then the guide of the rays'
// resolution when the screen-space passes have none, the resolve, shared temporal denoiser and
// composition, which use the G-buffer and the view record they read:
//
// - the trace: one ray per texel at half or full resolution, drawn from the GGX distribution of
//   visible normals and traced through the scene; a hit is shaded with its
//   emission, the punctual lights and their traced shadows, and the probe volume; each ray also
//   records whether the screen-space reflections cover it;
// - the resolve, at the resolution of the rays: the ratio estimator over the rays of neighbors,
//   more of them for rough lobes, as the screen-space resolve, of the light of the rays the screen
//   does not cover, with the brightest ray bounded by the others, and the weighted mean distance
//   to their hits;
// - the shared temporal denoiser, which upsamples the resolve through the guide of the rays'
//   resolution (shared with the screen-space passes) and their hit distance, reprojects and clips
//   history in YCoCg,
//   followed by a composition pass that merges traced and screen-space reflection coverage for
//   shading.
//
// It runs where the device runs the screen-space passes
// ([[TracedReflections.supports]]); the pipelines are compiled by the first frame that needs them.
#[Swag.NoCopy]
struct TracedReflections
{
    prepared:        bool
    tracePipeline:    PipelineHandle
    hardwarePipeline: PipelineHandle
    resolvePipeline:  PipelineHandle
    composePipeline: PipelineHandle
    parameters:      BufferHandle     // The parameters of the frame.
    parameterEntry:  Descriptor
    record:          TracedReflectionParameters
    trace:           TracedReflectionTrace
    dispatches:      Array!{ScreenDispatch}     // The guide when the frame needs one, the resolve, shared denoiser and composition dispatches.
}

impl TracedReflections
{
    private const CommonSource   = #include("shaders/tracedreflections.glsl")
    private const TraceSource    = #include("shaders/tracedreflections.trace.comp")
    private const GlassSource    = #include("shaders/tracedreflections.glass.comp")
    private const LightingSource = #include("shaders/tracedreflectionlighting.glsl")
    private const ResolveSource  = #include("shaders/tracedreflections.resolve.comp")
    private const ComposeSource  = #include("shaders/tracedreflections.compose.comp")
    private const ScreenSource   = #include("../screenspace/shaders/screenspace.glsl")
    private const ProbesSource   = #include("../../lighting/shaders/probes.glsl")
    private const CacheSource    = #include("../../lighting/shaders/radiancecache.glsl")

    // The G-buffer and the software BVH both use the screen-space passes' compute features.
    func supports(features: DeviceFeatures)->bool => ScreenSpaceLighting.supports(features)

    private func rayShaderSource(thinGlass = false, glassReflection = false, hardware = false)->String
    {
        var source = String.from("#version 450\n#define TRACED_REFLECTION_TRACE\n")
        if hardware
        {
            source += "#define TRACE_HARDWARE_ONLY\n"
        }

        if thinGlass
        {
            source += "#define TRACE_THIN_GLASS\n"
        }

        if glassReflection
        {
            source += "#define TRACE_GLASS_REFLECTION\n"
        }

        source += cast(string, RayScene.ShaderSource)
        source += cast(string, ScreenSource)
        source += cast(string, CommonSource)
        source += cast(string, ProbesSource)
        source += "#define PRISM_IBL_REFLECTANCE_ONLY\n"
        source += Environment.glslSource()
        source += cast(string, LightingSource)
        return source
    }

    // Returns the compute stage of the glass reflection trace.
    private func glassSource()->String
    {
        var result = rayShaderSource(thinGlass: true, glassReflection: true)
        result += cast(string, #include("../shaders/depthguide.glsl"))
        result += cast(string, GlassSource)
        return result
    }

    // Returns the compute stage of the reflection trace, which reads the probe volume.
    private func traceSource(hardware: bool)->String
    {
        var result = rayShaderSource(thinGlass: true, hardware: hardware)
        result += cast(string, CacheSource)
        result += cast(string, TraceSource)
        return result
    }

    // Returns the compute stage of the screen-space pass `body`.
    private func screenSource(body: string)->String
    {
        var text = String.from(cast(string, TracedReflections.CommonSource))
        text += body
        return ScreenSpaceLighting.source(text)
    }

    private func traceDesc(source: string, hardware: bool)->ComputePipelineDesc
    {
        return {shaders: {glslCompute: source, name: hardware ? "tracedreflections.hardware.comp" : "tracedreflections.trace.comp"},
                pushConstantBytes: cast(u32, #sizeof(TraceConstants))}
    }

    // Starts building the common reflection passes. A scene that can build a top level
    // also prepares the variant that leaves the software BVH out of the hot trace shader.
    internal func preparePipelines(device: *VulkanDevice)
    {
        let trace   = traceSource(false)
        let resolve = screenSource(cast(string, ResolveSource))
        let compose = screenSource(cast(string, ComposeSource))
        device.prepareComputePipeline(traceDesc(trace, false))
        device.prepareComputePipeline({shaders: {glslCompute: resolve, name: "tracedreflections.resolve.comp"}, pushConstantBytes: ScreenDispatch.PushConstantBytes})
        device.prepareComputePipeline({shaders: {glslCompute: compose, name: "tracedreflections.compose.comp"}, pushConstantBytes: ScreenDispatch.PushConstantBytes})
    }

    internal func prepareHardwareTrace(device: *VulkanDevice)
    {
        let source = traceSource(true)
        device.prepareComputePipeline(traceDesc(source, true))
    }

    func adoptGlass(device: *VulkanDevice)->PipelineHandle
    {
        let source = glassSource()
        return device.adoptCompute({shaders: {glslCompute: source, name: "tracedreflections.glass.comp"},
                                    pushConstantBytes: cast(u32, #sizeof(GlassReflectionConstants))})
    }

    mtd const traceFor(hardware: bool)->PipelineHandle
    {
        return hardware and .hardwarePipeline.isValid() ? .hardwarePipeline : .tracePipeline
    }

    mtd adoptPipelines(device: *VulkanDevice, hardware: bool)->bool
    {
        if hardware and not .hardwarePipeline.isValid()
        {
            let source = traceSource(true)
            .hardwarePipeline = device.adoptCompute(traceDesc(source, true))
        }

        if not .traceFor(hardware).isValid()
        {
            let source = traceSource(false)
            .tracePipeline = device.adoptCompute(traceDesc(source, false))
        }

        if not .resolvePipeline.isValid()
        {
            let source = screenSource(cast(string, ResolveSource))
            .resolvePipeline = device.adoptCompute({shaders: {glslCompute: source, name: "tracedreflections.resolve.comp"},
                                                     pushConstantBytes: ScreenDispatch.PushConstantBytes})
        }

        if not .composePipeline.isValid()
        {
            let source = screenSource(cast(string, ComposeSource))
            .composePipeline = device.adoptCompute({shaders: {glslCompute: source, name: "tracedreflections.compose.comp"},
                                                     pushConstantBytes: ScreenDispatch.PushConstantBytes})
        }

        return .traceFor(hardware).isValid() and .resolvePipeline.isValid() and .composePipeline.isValid()
    }

    func createGlassPipeline(device: IDevice)->PipelineHandle fail
    {
        let source = glassSource()
        return try device.createComputePipeline({shaders: {glslCompute: source, name: "tracedreflections.glass.comp"},
                                                 pushConstantBytes: cast(u32, #sizeof(GlassReflectionConstants))})
    }

    // Compiles the pipelines and creates the parameter buffer, once, then writes the parameters
    // of a frame of `width` by `height` pixels.
    mtd prepare(device: IDevice, settings: TracedReflectionSettings, screen: ScreenSpaceSettings, width, height: u32, hardware: bool) fail
    {
        if not .traceFor(hardware).isValid()
        {
            let source   = traceSource(hardware)
            let pipeline = try device.createComputePipeline(traceDesc(source, hardware))
            if hardware
            {
                .hardwarePipeline = pipeline
            }
            else
            {
                .tracePipeline = pipeline
            }
        }

        if not .prepared
        {
            defer #fail .release(device)

            func compute(device: IDevice, name, body: string)->PipelineHandle fail
            {
                let source = TracedReflections.screenSource(body)
                return try device.createComputePipeline({shaders: {glslCompute: source, name: name}, pushConstantBytes: ScreenDispatch.PushConstantBytes})
            }

            if not .resolvePipeline.isValid()
            {
                .resolvePipeline = try compute(device, "tracedreflections.resolve.comp", cast(string, ResolveSource))
            }

            if not .composePipeline.isValid()
            {
                .composePipeline = try compute(device, "tracedreflections.compose.comp", cast(string, ComposeSource))
            }

            .parameters      = try device.createBuffer(BufferDesc{size: #sizeof(TracedReflectionParameters), usage: .Storage}, [])
            .parameterEntry  = try device.createBufferDescriptor(.parameters, 0, #sizeof(TracedReflectionParameters))
            .prepared        = true
        }

        let size = signalSize(settings.resolution, width, height)
        var record: TracedReflectionParameters
        record.scale           = size.scale
        record.raySize         = [size.width, size.height]
        record.samples         = Math.clamp(settings.samples, 1, 8)
        record.maxRoughness    = settings.maxRoughness
        record.screenRoughness = screen.reflections.enabled ? Math.min(settings.screenRoughness, screen.reflections.maxRoughness) : -1
        record.distance        = settings.distance
        record.screenDistance  = screen.reflections.distance
        record.screenThickness = screen.reflections.thickness
        record.spread          = 1
        .record                = record
        try device.writeBuffer(.parameters, 0, Swag.makeSlice(cast([*] const u8, ref record), #sizeof(TracedReflectionParameters)))
    }

    // Releases what `prepare` created.
    mtd release(device: IDevice)
    {
        if .tracePipeline.isValid()
        {
            device.destroyPipeline(.tracePipeline)
        }

        if .hardwarePipeline.isValid()
        {
            device.destroyPipeline(.hardwarePipeline)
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
        .tracePipeline    = {}
        .hardwarePipeline = {}
        .resolvePipeline  = {}
        .composePipeline  = {}
        .parameters       = {}
        .parameterEntry   = {}
        .prepared         = false
    }

    // Declares the passes of a frame of `width` by `height` pixels into `graph`, after the
    // screen-space passes of `screen`, and returns the reflection input of the shading: `reflections`,
    // the screen-space reflections or an invalid resource, composed with the traced light.
    //
    // The trace walks the traced scene of the tables `trace`, after the pass that builds `top`, its
    // top level, and reads the probe volume `probes` of constants `probeVolume`, zero for none.
    // The screen-space depth history validates the reprojection.
    mtd declare(graph: *RenderGraph, screen: *ScreenSpaceLighting, settings: ScreenSpaceSettings, reflections: GraphResource, trace: TraceConstants, top: GraphResource, probes: ProbeResources, probeVolume: u32, cache: GraphResource, width, height: u32)->GraphResource
    {
        .dispatches.clear()
        let gbuffer    = screen.gbuffer
        let view       = screen.viewDescriptor.index
        let parameters = .parameterEntry.index
        let raySize    = .record.raySize
        let scale      = .record.scale

        // The rays, with what each brings back.
        let rays     = graph.createTexture("traced reflection rays", {width: raySize[0], height: raySize[1], format: .Rgba32Float, mipmaps: false, storage: true})
        let radiance = graph.createTexture("traced reflection light", {width: raySize[0], height: raySize[1], format: .Rgba16Float, mipmaps: false, storage: true})
        .trace = TracedReflectionTrace{pipeline: .traceFor(top.isValid()), constants: trace, gbuffer: gbuffer, rays: rays, radiance: radiance, cache: cache, groupsX: (raySize[0] + 7) / 8, groupsY: (raySize[1] + 7) / 8}
        .trace.constants.passTables = [view, 0, 0, parameters]
        .trace.constants.passParams = [0, 0, probeVolume, 0]
        let traced = graph.addPass("traced reflection trace", .Compute)
        graph.read(traced, gbuffer)
        graph.use(traced, gbuffer, .DepthRead)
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

        graph.write(traced, rays)
        graph.write(traced, radiance)

        // The guide of the rays' resolution, the screen-space passes' own when they declared it.
        let size  = {width: raySize[0], height: raySize[1], scale: scale}
        let guide = screen.guide(graph, size, ref .dispatches)

        // Their light at every ray texel.
        let resolved    = graph.createTexture("traced reflection resolve", {width: raySize[0], height: raySize[1], format: .Rgba16Float, mipmaps: false, storage: true})
        let hitDistance = graph.createTexture("traced reflection hit distance", {width: raySize[0], height: raySize[1], format: .R32Float, mipmaps: false, storage: true})
        var resolve     = ScreenDispatch.of(.resolvePipeline, TracedReflectionResolveConstants{view: view, parameters: parameters}, raySize[0], raySize[1])
        resolve.bind(#offsetof(TracedReflectionResolveConstants.guide), guide, .Texture)
        resolve.bind(#offsetof(TracedReflectionResolveConstants.rays), rays, .Texture)
        resolve.bind(#offsetof(TracedReflectionResolveConstants.radiance), radiance, .Texture)
        resolve.bind(#offsetof(TracedReflectionResolveConstants.destination), resolved, .Storage)
        resolve.bind(#offsetof(TracedReflectionResolveConstants.hitDistance), hitDistance, .Storage)
        let resolving = graph.addPass("traced reflection resolve", .Compute)
        graph.read(resolving, guide)
        graph.read(resolving, rays)
        graph.read(resolving, radiance)
        graph.write(resolving, resolved)
        graph.write(resolving, hitDistance)
        .dispatches.add(resolve)

        // The shared temporal pass upsamples and denoises the traced reflections; composition stays
        // specific to this signal because it combines traced and screen-space reflection coverage.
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
        var compose  = ScreenDispatch.of(.composePipeline, TracedReflectionComposeConstants{view: view, parameters: parameters}, width, height)
        compose.bind(#offsetof(TracedReflectionComposeConstants.depth), gbuffer, .Depth)
        compose.bind(#offsetof(TracedReflectionComposeConstants.normals), gbuffer, .Color, 0)
        compose.bind(#offsetof(TracedReflectionComposeConstants.signal), denoised, .Texture)
        compose.bind(#offsetof(TracedReflectionComposeConstants.composed), composed, .Storage)
        let composing = graph.addPass("traced reflection composition", .Compute)
        graph.read(composing, gbuffer)
        graph.use(composing, gbuffer, .DepthRead)
        graph.read(composing, denoised)
        if reflections.isValid()
        {
            compose.bind(#offsetof(TracedReflectionComposeConstants.screen), reflections, .Texture)
            graph.read(composing, reflections)
            compose.bind(#offsetof(TracedReflectionComposeConstants.radiance), radiance, .Texture)
            graph.read(composing, radiance)
        }

        graph.write(composing, composed)
        .dispatches.add(compose)
        return composed
    }
}
