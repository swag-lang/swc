#global internal

using Core, Core.Math

// Push constants of the opaque scene traversal. Glass uses its own layout.
struct TracedReflectionTraceConstants
{
    trace: TraceConstants
    extra: [4] u32
}

// Returns the text of a pass of the traced reflections written in Swag. Call it through `#run`.
func reflectionShader(entry, name: string, source: [..] const u8)->string
{
    return kept(swagStage(entry, [SwagCommon, SwagScreenSpace, SwagReflections, swagFile(name, source)]))
}

// What the passes of the traced reflections written in Swag share.
const SwagReflections = #run swagFile("tracedreflections.swg", #include("shaders/tracedreflections.swg"))

// Records the trace of the traced reflections, whose push constants are those of the traced
// scene; the descriptors of the graph's resources are filled when it records.
struct TracedReflectionTrace
{
    pipeline:  PipelineHandle
    constants: TraceConstants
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
        constants.passTables[1] = graph.depthDescriptor(.gbuffer).index
        constants.passTables[2] = graph.colorDescriptor(.gbuffer, 0).index
        constants.passParams[0] = graph.storageDescriptor(.rays).index
        constants.passParams[1] = graph.storageDescriptor(.radiance).index
        constants.passParams[3] = .cache.isValid() ? graph.bufferDescriptor(.cache).index : Swag.U32.Max
        commands.setPipeline(.pipeline)
        let misses = graph.bufferDescriptor(.misses).index
        commands.setPushConstants(TracedReflectionTraceConstants{trace: constants, extra: [misses, 0, 0, 0]})
        commands.dispatchIndirect(graph.buffer(.misses), 0)
    }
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
    prepared:         bool
    tracePipeline:    PipelineHandle
    hardwarePipeline: PipelineHandle
    clearPipeline:    PipelineHandle
    screenPipeline:   PipelineHandle
    resolvePipeline:  PipelineHandle
    composePipeline:  PipelineHandle
    parameters:       BufferHandle     // The parameters of the frame.
    parameterEntry:   Descriptor
    record:           Shading.ReflectionParameters
    clearMisses:      ScreenDispatch
    screenTrace:      ScreenDispatch
    trace:            TracedReflectionTrace
    dispatches:       Array!{ScreenDispatch}     // The guide when the frame needs one, the resolve, shared denoiser and composition dispatches.
}

impl TracedReflections
{
    // The passes that also have a text in Swag, in the two languages.
    const ClearShaders   = ShaderSources{glslCompute: #run shaderText(#include("shaders/tracedreflections.clear.comp")), swagCompute: #run reflectionShader("clearReflectionMisses", "clear.swg", #include("shaders/tracedreflections.clear.swg")), name: "tracedreflections.clear.comp"}
    const ScreenShaders  = ShaderSources{glslCompute: #run shaderText(#include("shaders/tracedreflections.screen.comp")), swagCompute: #run reflectionShader("traceScreenReflections", "screen.swg", #include("shaders/tracedreflections.screen.swg")), name: "tracedreflections.screen.comp"}
    const ResolveShaders = ShaderSources{glslCompute: #run shaderText(#include("shaders/tracedreflections.resolve.comp")), swagCompute: #run reflectionShader("resolveTracedReflections", "resolve.swg", #include("shaders/tracedreflections.resolve.swg")), name: "tracedreflections.resolve.comp"}
    const ComposeShaders = ShaderSources{glslCompute: #run shaderText(#include("shaders/tracedreflections.compose.comp")), swagCompute: #run reflectionShader("composeReflections", "compose.swg", #include("shaders/tracedreflections.compose.swg")), name: "tracedreflections.compose.comp"}

    // The trace in Swag, through the software hierarchy, then through the acceleration structure.
    private const TraceSwag: [2] string = [#run traceShader(.None), #run traceShader(.TopOnly)]

    // The reflections of the glass, on a device without ray queries, then with them.
    private const GlassSwag: [2] string = [#run glassShader(.None), #run glassShader(.Top)]

    private const CommonSource   = #run shaderText(#include("shaders/tracedreflections.glsl"))
    private const TraceSource    = #run shaderText(#include("shaders/tracedreflections.trace.comp"))
    private const GlassSource    = #run shaderText(#include("shaders/tracedreflections.glass.comp"))
    private const LightingSource = #run shaderText(#include("shaders/tracedreflectionlighting.glsl"))
    private const ScreenSource   = #run shaderText(#include("../screenspace/shaders/screenspace.glsl"))
    private const ProbesSource   = #run shaderText(#include("../../lighting/shaders/probes.glsl"))
    private const CacheSource    = #run shaderText(#include("../../lighting/shaders/radiancecache.glsl"))

    // The G-buffer and the software BVH both use the screen-space passes' compute features.
    func supports(features: DeviceFeatures)->bool => ScreenSpaceLighting.supports(features)

    private func rayShaderSource(thinGlass = false, glassReflection = false, hardware = false)->String
    {
        var source = String.from("#version 450\n#define TRACED_REFLECTION_TRACE\n")

        // The glass trace selects its traversal in the shader.
        if not glassReflection
        {
            source += RayScene.traversalDefine(hardware)
        }

        if not glassReflection
        {
            source += "#define TRACE_PASS_EXTRA\n"
        }

        if thinGlass
        {
            source += "#define TRACE_THIN_GLASS\n"
        }

        if glassReflection
        {
            source += "#define TRACE_GLASS_REFLECTION\n"
        }

        source += RayScene.ShaderSource
        source += ScreenSource
        source += CommonSource
        source += ProbesSource
        source += "#define PRISM_IBL_REFLECTANCE_ONLY\n"
        source += Environment.glslSource()
        source += LightingSource
        return source
    }

    // Returns the compute stage of the glass reflection trace.
    func glassSource()->String
    {
        var result = rayShaderSource(thinGlass: true, glassReflection: true)
        result += #run shaderText(#include("../shaders/depthguide.glsl"))
        result += GlassSource
        return result
    }

    // Returns the compute stage of the reflection trace, which reads the probe volume.
    func traceSource(hardware: bool)->String
    {
        var result = rayShaderSource(thinGlass: true, hardware: hardware)
        result += CacheSource
        result += TraceSource
        return result
    }

    // Returns the compute stage of the screen-space pass `body`.
    func screenSource(body: string)->String
    {
        var text = String.from(TracedReflections.CommonSource)
        text += body
        return ScreenSpaceLighting.source(text)
    }

    private func traceDesc(source: string, hardware: bool)->ComputePipelineDesc
    {
        return {shaders: traceShaders(source, hardware), pushConstantBytes: cast(u32, #sizeof(TracedReflectionTraceConstants))}
    }

    // Returns the trace of which `source` is the whole GLSL, in the two languages.
    func traceShaders(source: string, hardware: bool)->ShaderSources
    {
        return {glslCompute: source, swagCompute: TraceSwag[hardware ? 1 : 0], name: hardware ? "tracedreflections.hardware.comp" : "tracedreflections.trace.comp"}
    }

    private func glassDesc(device: IDevice, source: string)->ComputePipelineDesc
    {
        return {shaders: glassShaders(source, device.features().rayQuery), pushConstantBytes: cast(u32, #sizeof(GlassReflectionConstants))}
    }

    // Returns the reflections of the glass of which `source` is the whole GLSL, in the two languages.
    func glassShaders(source: string, hasTop: bool)->ShaderSources
    {
        return {glslCompute: source, swagCompute: GlassSwag[hasTop ? 1 : 0], name: "tracedreflections.glass.comp"}
    }

    // Returns the text of the reflections of the glass written in Swag.
    private func glassShader(mode: Shading.TraceMode)->string
    {
        let files = [SwagCommon, SwagScreenSpace, SwagProbes, SwagReflections, RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights,
                     swagFile("tracedlighting.swg", #include("shaders/tracedlighting.swg")), swagFile("glass.swg", #include("shaders/tracedreflections.glass.swg"))]
        return kept(swagStage("traceGlassReflections", files, [cast(u64, mode | .Panes | .Films)]))
    }

    // Returns the text of the trace written in Swag.
    private func traceShader(mode: Shading.TraceMode)->string
    {
        let files = [SwagCommon, SwagScreenSpace, SwagProbes, SwagRadianceCache, SwagReflections, RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights,
                     swagFile("tracedlighting.swg", #include("shaders/tracedlighting.swg")), swagFile("trace.swg", #include("shaders/tracedreflections.trace.swg"))]
        return kept(swagStage("traceReflections", files, [cast(u64, mode | .Panes)]))
    }

    // Returns the pipeline of a pass, of which `source` is the whole GLSL.
    private func screenDesc(shaders: ShaderSources, source: string)->ComputePipelineDesc
    {
        var full = shaders
        full.glslCompute = source
        return {shaders: full, pushConstantBytes: ScreenDispatch.PushConstantBytes}
    }

    // Starts building the reflection passes that every scene uses. The trace through the software
    // BVH, which is slow to compile, waits for a scene without a top level on a device with ray queries.
    internal func preparePipelines(device: *VulkanDevice)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        if not device.caps.rayQuery
        {
            let trace = traceSource(false)
            device.prepareComputePipeline(traceDesc(trace, false))
        }

        device.prepareComputePipeline(screenDesc(ClearShaders, screenSource(ClearShaders.glslCompute)))
        device.prepareComputePipeline(screenDesc(ScreenShaders, screenSource(ScreenShaders.glslCompute)))
        device.prepareComputePipeline(screenDesc(ResolveShaders, screenSource(ResolveShaders.glslCompute)))
        device.prepareComputePipeline(screenDesc(ComposeShaders, screenSource(ComposeShaders.glslCompute)))
    }

    internal func prepareHardwareTrace(device: *VulkanDevice)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        let source = traceSource(true)
        device.prepareComputePipeline(traceDesc(source, true))
    }

    func adoptGlass(device: *VulkanDevice)->PipelineHandle
    {
        let source = glassSource()
        return device.adoptCompute(glassDesc(device, source))
    }

    // The trace of a frame. The software one stands in while the hardware one compiles in the
    // background ([[adoptPipelines]]).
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

        if not hardware and not .tracePipeline.isValid()
        {
            let source = traceSource(false)
            .tracePipeline = device.adoptCompute(traceDesc(source, false))
        }

        if not .clearPipeline.isValid()
        {
            .clearPipeline = device.adoptCompute(screenDesc(ClearShaders, screenSource(ClearShaders.glslCompute)))
        }

        if not .screenPipeline.isValid()
        {
            .screenPipeline = device.adoptCompute(screenDesc(ScreenShaders, screenSource(ScreenShaders.glslCompute)))
        }

        if not .resolvePipeline.isValid()
        {
            .resolvePipeline = device.adoptCompute(screenDesc(ResolveShaders, screenSource(ResolveShaders.glslCompute)))
        }

        if not .composePipeline.isValid()
        {
            .composePipeline = device.adoptCompute(screenDesc(ComposeShaders, screenSource(ComposeShaders.glslCompute)))
        }

        return .traceFor(hardware).isValid() and
               .clearPipeline.isValid() and
               .screenPipeline.isValid() and
               .resolvePipeline.isValid() and
               .composePipeline.isValid()
    }

    func createGlassPipeline(device: IDevice)->PipelineHandle fail
    {
        let source = glassSource()
        return try device.createComputePipeline(glassDesc(device, source))
    }

    // Compiles the pipelines and creates the parameter buffer, once, then writes the parameters
    // of a frame of `width` by `height` pixels. With `adopted`, [[adoptPipelines]] supplies the
    // pipelines, and a trace still compiling keeps its stand-in.
    mtd prepare(device: IDevice, settings: TracedReflectionSettings, screen: ScreenSpaceSettings, width, height: u32, hardware, adopted: bool) fail
    {
        // A scene drawn before its top level exists starts with the software trace. That trace must
        // not pass for the hardware one afterward: on an Arc GPU, it costs close to ten times as much.
        let current = hardware and not adopted ? .hardwarePipeline : .traceFor(hardware)
        if not current.isValid()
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

            if not .clearPipeline.isValid()
            {
                .clearPipeline = try device.createComputePipeline(screenDesc(ClearShaders, screenSource(ClearShaders.glslCompute)))
            }

            if not .screenPipeline.isValid()
            {
                .screenPipeline = try device.createComputePipeline(screenDesc(ScreenShaders, screenSource(ScreenShaders.glslCompute)))
            }

            if not .resolvePipeline.isValid()
            {
                .resolvePipeline = try device.createComputePipeline(screenDesc(ResolveShaders, screenSource(ResolveShaders.glslCompute)))
            }

            if not .composePipeline.isValid()
            {
                .composePipeline = try device.createComputePipeline(screenDesc(ComposeShaders, screenSource(ComposeShaders.glslCompute)))
            }

            .parameters     = try device.createBuffer(BufferDesc{size: #sizeof(Shading.ReflectionParameters), usage: .Storage}, [])
            .parameterEntry = try device.createBufferDescriptor(.parameters, 0, #sizeof(Shading.ReflectionParameters))
            .prepared       = true
        }

        let size = reflectionSignalSize(settings.resolution, width, height)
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
        if .tracePipeline.isValid()
        {
            device.destroyPipeline(.tracePipeline)
        }

        if .hardwarePipeline.isValid()
        {
            device.destroyPipeline(.hardwarePipeline)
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
        .tracePipeline    = {}
        .hardwarePipeline = {}
        .clearPipeline    = {}
        .screenPipeline   = {}
        .resolvePipeline  = {}
        .composePipeline  = {}
        .parameters       = {}
        .parameterEntry   = {}
        .prepared         = false
    }

    // Declares the screen trace, scene traversal and reconstruction into the view graph.
    mtd declare(graph: *RenderGraph, screen: *ScreenSpaceLighting, settings: ScreenSpaceSettings, hzb, lit: GraphResource, trace: TraceConstants, top: GraphResource, probes: ProbeResources, probeVolume: u32, cache: GraphResource, width, height: u32)->GraphResource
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

        // Three indirect arguments and a count, followed by one direction and index per miss.
        let missBytes = (1 + cast(u64, raySize.x) * raySize.y) * 16
        let misses    = graph.createBuffer("reflection screen misses", {size: missBytes, usage: .Storage | .Indirect})
        .clearMisses = ScreenDispatch.of(.clearPipeline, Shading.ReflectionClearPush{}, 1, 1)
        .clearMisses.bind(#offsetof(Shading.ReflectionClearPush.misses), misses, .Buffer)
        let clear = graph.addPass("clear reflection misses", .Compute)
        graph.write(clear, misses)

        .screenTrace = ScreenDispatch.of(.screenPipeline, Shading.ReflectionScreenPush{view: view, parameters: parameters}, raySize.x, raySize.y)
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

        .trace = TracedReflectionTrace{pipeline: .traceFor(top.isValid()), constants: trace, gbuffer: gbuffer, misses: misses, rays: rays, radiance: radiance, cache: cache}
        .trace.constants.passTables = [view, 0, 0, parameters]
        .trace.constants.passParams = [0, 0, probeVolume, 0]
        let traced = graph.addPass("traced reflection trace", .Compute)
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
