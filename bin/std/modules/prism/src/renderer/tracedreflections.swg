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
}

// Push constants of `shaders/tracedreflections.temporal.comp`.
struct TracedReflectionTemporalConstants
{
    view:           u32
    depth:          u32
    normals:        u32
    motion:         u32
    parameters:     u32
    current:        u32
    guide:          u32
    history:        u32
    destination:    u32
    screen:         u32
    composed:       u32
    blend:          f32
    depthTolerance: f32
    clipGamma:      f32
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
        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.dispatch(.groupsX, .groupsY)
    }
}

// Glossy reflections traced through the scene (std.prism.023), for the rough lobes and for the
// rays the screen-space reflections miss ([[Prism.TracedReflectionSettings]]).
//
// A frame declares three compute passes after the screen-space passes, which own the G-buffer and
// the view record they read, and the guide of the rays' resolution when they have none:
//
// - the trace: one ray per texel at half or full resolution, drawn from the GGX distribution of
//   visible normals and traced with the traced scene's ray queries; a hit is shaded with its
//   emission, the punctual lights and their traced shadows, and the probe volume; each ray also
//   records whether the screen-space reflections cover it;
// - the resolve, at the resolution of the rays: the ratio estimator over the rays of neighbors,
//   more of them for rough lobes, as the screen-space resolve, of the light of the rays the screen
//   does not cover, with the brightest ray bounded by the others;
// - the accumulation, which upsamples the resolve through the guide of the rays' resolution
//   (shared with the screen-space passes when they have one) into a history that keeps each
//   texel's depth, clipped in YCoCg, and composes the result with the screen-space reflections
//   into the reflection input of the shading, so that the probes and the environment no longer
//   light the lobes it traces.
//
// It runs where the device has ray queries and runs the screen-space passes
// ([[TracedReflections.supports]]); the pipelines are compiled by the first frame that needs them.
#[Swag.NoCopy]
struct TracedReflections
{
    prepared:         bool
    tracePipeline:    PipelineHandle
    resolvePipeline:  PipelineHandle
    temporalPipeline: PipelineHandle
    parameters:       BufferHandle     // The parameters of the frame.
    parameterEntry:   Descriptor
    record:           TracedReflectionParameters
    trace:            TracedReflectionTrace
    dispatches:       Array!{ScreenDispatch}     // The guide when the frame needs one, the resolve and the accumulation, kept between frames.
}

impl TracedReflections
{
    private const CommonSource   = #include("shaders/tracedreflections.glsl")
    private const TraceSource    = #include("shaders/tracedreflections.trace.comp")
    private const ResolveSource  = #include("shaders/tracedreflections.resolve.comp")
    private const TemporalSource = #include("shaders/tracedreflections.temporal.comp")
    private const ScreenSource   = #include("shaders/screenspace.glsl")
    private const ProbesSource   = #include("../lighting/shaders/probes.glsl")

    // Reports whether a device with `features` traces the reflections: ray queries, and the
    // screen-space passes whose G-buffer they read.
    func supports(features: DeviceFeatures)->bool => features.rayQuery and ScreenSpaceLighting.supports(features)

    // Compiles the pipelines and creates the parameter buffer, once, then writes the parameters
    // of a frame of `width` by `height` pixels.
    mtd prepare(device: IDevice, settings: TracedReflectionSettings, screen: ScreenSpaceSettings, width, height: u32) fail
    {
        if not .prepared
        {
            defer #fail .release(device)

            // The trace starts with the traced scene, whose push constants it shares, and reads
            // the probe volume; the other passes are screen-space passes.
            var trace = String.from("#version 450\n#define TRACED_REFLECTION_TRACE\n")
            trace += cast(string, PathTracer.RayTraceSource)
            trace += cast(string, ScreenSource)
            trace += cast(string, CommonSource)
            trace += cast(string, ProbesSource)
            trace += cast(string, TraceSource)
            .tracePipeline = try device.createComputePipeline({shaders: {glslCompute: trace}, pushConstantBytes: cast(u32, #sizeof(TraceConstants))})

            func compute(device: IDevice, body: string)->PipelineHandle fail
            {
                var text = String.from(cast(string, TracedReflections.CommonSource))
                text += body
                let source = ScreenSpaceLighting.source(text)
                return try device.createComputePipeline({shaders: {glslCompute: source}, pushConstantBytes: ScreenDispatch.PushConstantBytes})
            }

            .resolvePipeline  = try compute(device, cast(string, ResolveSource))
            .temporalPipeline = try compute(device, cast(string, TemporalSource))
            .parameters       = try device.createBuffer(BufferDesc{size: #sizeof(TracedReflectionParameters), usage: .Storage}, [])
            .parameterEntry   = try device.createBufferDescriptor(.parameters, 0, #sizeof(TracedReflectionParameters))
            .prepared         = true
        }

        let half = settings.resolution == .Half
        var record: TracedReflectionParameters
        record.scale           = half ? 2 : 1
        record.raySize         = half ? [Math.max((width + 1) / 2, 1), Math.max((height + 1) / 2, 1)] : [width, height]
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

        if .resolvePipeline.isValid()
        {
            device.destroyPipeline(.resolvePipeline)
        }

        if .temporalPipeline.isValid()
        {
            device.destroyPipeline(.temporalPipeline)
        }

        if .parameterEntry.isValid()
        {
            device.destroyDescriptor(.parameterEntry)
        }

        device.destroyBuffer(.parameters)
        .tracePipeline    = {}
        .resolvePipeline  = {}
        .temporalPipeline = {}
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
    // `historyValid` says whether the previous frame was drawn the same way, so that the history
    // holds it.
    mtd declare(graph: *RenderGraph, screen: *const ScreenSpaceLighting, settings: ScreenSpaceSettings, reflections: GraphResource, trace: TraceConstants, top: GraphResource, probes: ProbeResources, probeVolume, width, height: u32, historyValid: bool)->GraphResource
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
        .trace = TracedReflectionTrace{pipeline: .tracePipeline, constants: trace, gbuffer: gbuffer, rays: rays, radiance: radiance, groupsX: (raySize[0] + 7) / 8, groupsY: (raySize[1] + 7) / 8}
        .trace.constants.passTables = [view, 0, 0, parameters]
        .trace.constants.passParams = [0, 0, probeVolume, reflections.isValid() ? 1 : 0]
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

        graph.write(traced, rays)
        graph.write(traced, radiance)

        // The guide of the rays' resolution, the screen-space passes' own when they declared it.
        var guide = screen.guides[scale - 1]
        if not guide.isValid()
        {
            guide = graph.createTexture("traced reflection guide", {width: raySize[0], height: raySize[1], format: .Rgba32Float, mipmaps: false, storage: true})
            var guiding = ScreenDispatch.of(screen.guidePipeline, ScreenGuideConstants{view: view, scale: scale, size: raySize}, raySize[0], raySize[1])
            guiding.bind(#offsetof(ScreenGuideConstants.depth), gbuffer, .Depth)
            guiding.bind(#offsetof(ScreenGuideConstants.normals), gbuffer, .Color, 0)
            guiding.bind(#offsetof(ScreenGuideConstants.destination), guide, .Storage)
            let pass = graph.addPass("traced reflection guide", .Compute)
            graph.read(pass, gbuffer)
            graph.use(pass, gbuffer, .DepthRead)
            graph.write(pass, guide)
            .dispatches.add(guiding)
        }

        // Their light at every ray texel.
        let resolved = graph.createTexture("traced reflection resolve", {width: raySize[0], height: raySize[1], format: .Rgba16Float, mipmaps: false, storage: true})
        var resolve  = ScreenDispatch.of(.resolvePipeline, TracedReflectionResolveConstants{view: view, parameters: parameters}, raySize[0], raySize[1])
        resolve.bind(#offsetof(TracedReflectionResolveConstants.guide), guide, .Texture)
        resolve.bind(#offsetof(TracedReflectionResolveConstants.rays), rays, .Texture)
        resolve.bind(#offsetof(TracedReflectionResolveConstants.radiance), radiance, .Texture)
        resolve.bind(#offsetof(TracedReflectionResolveConstants.destination), resolved, .Storage)
        let resolving = graph.addPass("traced reflection resolve", .Compute)
        graph.read(resolving, guide)
        graph.read(resolving, rays)
        graph.read(resolving, radiance)
        graph.write(resolving, resolved)
        .dispatches.add(resolve)

        // Their accumulation, and the reflection input of the shading.
        let history   = graph.createHistory("traced reflections", {width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true})
        let composed  = graph.createTexture("composed reflections", {width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true})
        let constants = TracedReflectionTemporalConstants{view: view,
                                                          parameters: parameters,
                                                          blend: settings.temporal.blend,
                                                          depthTolerance: settings.temporal.depthTolerance,
                                                          clipGamma: settings.temporal.clipGamma}
        var temporal = ScreenDispatch.of(.temporalPipeline, constants, width, height)
        temporal.bind(#offsetof(TracedReflectionTemporalConstants.depth), gbuffer, .Depth)
        temporal.bind(#offsetof(TracedReflectionTemporalConstants.normals), gbuffer, .Color, 0)
        temporal.bind(#offsetof(TracedReflectionTemporalConstants.motion), gbuffer, .Color, 1)
        temporal.bind(#offsetof(TracedReflectionTemporalConstants.current), resolved, .Texture)
        temporal.bind(#offsetof(TracedReflectionTemporalConstants.guide), guide, .Texture)
        temporal.bind(#offsetof(TracedReflectionTemporalConstants.destination), history.current, .Storage)
        temporal.bind(#offsetof(TracedReflectionTemporalConstants.composed), composed, .Storage)
        let accumulating = graph.addPass("traced reflections", .Compute)
        graph.read(accumulating, gbuffer)
        graph.use(accumulating, gbuffer, .DepthRead)
        graph.read(accumulating, resolved)
        graph.read(accumulating, guide)
        if historyValid and graph.isHistoryValid(history.previous)
        {
            temporal.bind(#offsetof(TracedReflectionTemporalConstants.history), history.previous, .Texture)
            graph.read(accumulating, history.previous)
        }

        if reflections.isValid()
        {
            temporal.bind(#offsetof(TracedReflectionTemporalConstants.screen), reflections, .Texture)
            graph.read(accumulating, reflections)
        }

        graph.write(accumulating, history.current)
        graph.write(accumulating, composed)
        .dispatches.add(temporal)
        return composed
    }
}
