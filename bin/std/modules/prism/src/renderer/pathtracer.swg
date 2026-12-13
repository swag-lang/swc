#global internal

using Core, Core.Math

// Push constants of `shaders/pathresolve.frag`.
struct PathResolveConstants
{
    accumulation: u32     // Accumulation buffer entry.
    width:        u32     // Width of the frame, in pixels.
    exposure:     f32     // Exposure scale.
    unused:       u32
}

// The path traced mode of [[Prism.RenderMode]]: a progressive path tracer in compute, over the
// [[RayScene]] of the renderer, whose average the resolve pass writes into the scene color.
//
// The average restarts when the frame's signature changes: a hash of the camera, the transforms
// and lights of the world, the environment and the settings the paths depend on. Exposure, tone
// mapping and post-processing apply after the average, so changing them keeps it.
struct PathTracer
{
    tracePipeline:   PipelineHandle
    resolvePipeline: PipelineHandle
    accumulation:    BufferHandle
    entry:           Descriptor
    width:           u32
    height:          u32
    samples:         u32     // Paths per pixel in the average.
    signature:       u64     // Hash of what the average depends on.

    // Recorders of the current frame's passes.
    tracePass:   PathTracePass
    resolvePass: PathResolvePass
}

impl PathTracer
{
    const TraceShader    = #include("shaders/pathtrace.comp")
    const ResolveShader  = #include("shaders/pathresolve.frag")
    const RayTraceSource = #include("shaders/raytrace.glsl")
    const SunDiskSource  = #include("../lighting/shaders/sundisk.glsl")

    // Reports whether `create` made the passes.
    mtd const isCreated()->bool => .tracePipeline.isValid()

    // Returns the source of a traced compute pass: `main`, whose first line is its `#version`,
    // after the ray tracing library.
    func traceSource(main: string)->String
    {
        var start = 0_u64
        while start < main.count and main[start] != '\n'
        {
            start += 1
        }

        var result = String.from("#version 450\n")
        result += cast(string, RayTraceSource)
        result += cast(string, SunDiskSource)
        result += main[start until main.count]
        return result
    }

    // Compiles the passes on `device`.
    func create(device: IDevice)->PathTracer fail
    {
        var result: #returntype
        defer #fail result.release(device)
        result.tracePipeline = try device.createComputePipeline({shaders: {glslCompute: traceSource(cast(string, TraceShader))},
                                                                pushConstantBytes: cast(u32, #sizeof(TraceConstants))})
        result.resolvePipeline = try device.createPipeline({shaders: {cast(string, PostProcess.FullScreenShader), cast(string, ResolveShader)},
                                                            cullMode: .None,
                                                            depthTest: false,
                                                            pushConstantBytes: cast(u32, #sizeof(PathResolveConstants)),
                                                            attachments: {color: .Rgba16Float, samples: 1}})
        return result
    }

    mtd release(device: IDevice)
    {
        device.destroyPipeline(.tracePipeline)
        device.destroyPipeline(.resolvePipeline)
        device.destroyDescriptor(.entry)
        device.destroyBuffer(.accumulation)
        .tracePipeline   = {}
        .resolvePipeline = {}
        .entry           = {}
        .accumulation    = {}
        .width           = 0
        .height          = 0
        .samples         = 0
    }

    // Restarts the average, and has the next frame prepare the traced scene again.
    mtd restart()
    {
        .samples   = 0
        .signature = 0
    }

    // Makes the accumulation buffer match a frame of `width` by `height`, and restarts the
    // average when `signature` differs from the one it was taken under.
    mtd prepare(device: IDevice, width, height: u32, signature: u64) fail
    {
        if width != .width or height != .height
        {
            device.destroyDescriptor(.entry)
            device.destroyBuffer(.accumulation)
            let bytes = cast(u64, width) * height * #sizeof(Vector4)
            .accumulation = try device.createBuffer(BufferDesc{size: bytes, usage: .Storage | .CopySource}, [])
            .entry        = try device.createBufferDescriptor(.accumulation, 0, 0)
            .width        = width
            .height       = height
            .samples      = 0
        }

        if signature != .signature
        {
            .signature = signature
            .samples   = 0
        }
    }
}

// Adds paths to the average of every pixel.
struct PathTracePass
{
    pipeline:     PipelineHandle
    accumulation: GraphResource
    constants:    TraceConstants
    passes:       u32               // Paths per pixel this frame adds.
}

impl IRenderPass for PathTracePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.setPipeline(.pipeline)
        var constants = .constants
        for pass in .passes
        {
            constants.passTables[2] = .constants.passTables[2] + pass
            constants.passParams[2] = constants.passTables[2]
            commands.setPushConstants(constants)
            commands.dispatch((constants.passParams[0] + 7) / 8, (constants.passParams[1] + 7) / 8)

            var barrier = Barrier.ofBuffer(graph.buffer(.accumulation), .ShaderWrite, .ShaderWrite)
            barrier.beforeStages = .Compute
            barrier.afterStages  = .Compute
            commands.barrier(barrier)
        }
    }
}

// Writes the average into the scene color.
struct PathResolvePass
{
    pipeline:   PipelineHandle
    sceneColor: GraphResource
    constants:  PathResolveConstants
}

impl IRenderPass for PathResolvePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginPass(graph.target(.sceneColor), {})
        commands.setPipeline(.pipeline)
        commands.setPushConstants(.constants)
        commands.draw(3)
        commands.endPass()
    }
}

impl Renderer
{
    // Prepares the uploaded scene when a view switches to path tracing after a raster frame.
    internal mtd preparePathTracing(scene: *const Scene) fail
    {
        if not .rayScene.uploaded
        {
            try .rayScene.upload(.device, scene, me)
        }

        if RayTracingScene.isSupported(.device) and not .rayStructures.isBuilt()
        {
            try .rayStructures.build(.device, ref .rayScene)
        }
    }

    // Draws `world` with the path tracer: the frame of `render` in [[Prism.RenderMode.PathTraced]].
    internal mtd renderPathTraced(world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, background: Vector4) fail
    {
        let profiler = ref .frameProfiler
        defer #fail profiler.abandonFrame()
        let targetDesc = try .device.targetDesc(target)
        let width      = targetDesc.width
        let height     = targetDesc.height
        let aspect     = cast(f32, width) / height
        let eye        = camera.position()
        if not .pathTracer.isCreated()
        {
            .pathTracer = try PathTracer.create(.device)
        }

        var frame: TraceFrameData
        frame.viewProjection         = camera.viewMatrix().multiplied(camera.projectionMatrix(aspect))
        frame.inverseViewProjection  = frame.viewProjection.inverted()
        frame.previousViewProjection = frame.viewProjection
        frame.cameraPosition         = {eye.x, eye.y, eye.z, .settings.exposure.scale}

        // The headlight of a world without lights, as the raster frame places it.
        let forward = (camera.target - eye).normalized()
        let right   = forward.cross({0, 1, 0}).normalized()
        let up      = right.cross(forward)
        let toLight = (up * 0.7 - right * 0.4 - forward * 0.6).normalized()
        var headlight: TracedLight
        headlight.direction = -toLight
        headlight.kind      = cast(u32, LightKind.Directional)
        headlight.radiance  = {.settings.headlight, .settings.headlight, .settings.headlight}

        let environment = unwrap .frameEnvironment

        // What the average depends on.
        let showsEnvironment = .settings.background == .Environment
        func hashOf!{T}(values: [..] const T, seed: u64)->u64
        {
            let bytes = Swag.makeSlice(cast([*] const u8, cast([*] const void, values.buffer)), values.count * #sizeof(T))
            return Hash.xxHash64(bytes, seed)
        }

        // The streamed primitives that entered the traced scene restart the average.
        try .updateTracedScene()
        let frames: [1] TraceFrameData = [frame]
        var signature = hashOf(Swag.makeSlice(ref frames[0], 1), 0)
        signature = hashOf(world.transforms.toSlice(), signature)
        signature = hashOf(world.meshes.toSlice(), signature)
        signature = hashOf(world.lights.records.toSlice(), signature)
        signature = hashOf(Swag.makeSlice(ref environment.rotation, 1), signature)
        let inputs: [6] u64 = [cast(u64, environment.radiance.texture.id), cast(u64, cast #bit (u32, environment.intensity)),
                               cast(u64, .settings.pathTracing.bounces),
                               cast(u64, showsEnvironment), cast(u64, cast #bit (u32, .settings.headlight)), .environmentRevision]
        signature = hashOf(Swag.makeSlice(ref inputs[0], inputs.count), signature)
        signature = hashOf(Swag.makeSlice(ref .rayScene.revision, 1), signature)

        try .pathTracer.prepare(.device, width, height, signature)
        let tracer  = ref .pathTracer
        let limit   = .settings.pathTracing.maxSamples
        var passes  = Math.max(.settings.pathTracing.samplesPerFrame, 1)
        if limit
        {
            passes = tracer.samples >= limit ? 0 : Math.min(passes, limit - tracer.samples)
        }

        if passes and tracer.samples == 0
        {
            let preparing = profiler.beginJob("trace scene")
            try .rayScene.prepareFrame(.device, world, frame, environment, .environmentSampling(), .clampSampler, headlight, .frameSun())
            if .rayStructures.isBuilt()
            {
                try .rayStructures.prepareFrame(.device, ref .rayScene)
                try .rayScene.useStructures(.device, .rayStructures.frameTop())
            }

            profiler.endJob(preparing)
        }

        // The frame takes the slot of the oldest frame in flight, once the GPU has finished it.
        let waiting = profiler.beginWait("frame wait")
        let slot    = try .frames.begin(.device)
        profiler.endJob(waiting)
        profiler.beginFrame(.device, slot)

        var outputPass = ToneMapPass{pipeline: .toneMapPipeline}
        outputPass.uniforms.background = background
        outputPass.uniforms.toneMapper = cast(s32, .settings.toneMapper)

        tracer.tracePass = {pipeline: tracer.tracePipeline, constants: .rayScene.constants(), passes: passes}
        tracer.tracePass.constants.passTables = [tracer.entry.index, .settings.pathTracing.bounces, tracer.samples, showsEnvironment ? 1 : 0]
        tracer.tracePass.constants.passParams = [width, height, tracer.samples, 0]
        tracer.resolvePass = {pipeline: tracer.resolvePipeline, constants: {tracer.entry.index, width, .settings.exposure.scale, 0}}
        tracer.samples += passes

        .postProcessing = (.settings.bloom.intensity > 0 or .settings.autoExposure.enabled) and PostProcess.isSupported(.device)
        if .postProcessing
        {
            if not .post.isCreated()
            {
                .post = try PostProcess.create(.device)
            }

            try .post.prepare(.device, width, height, .settings.bloom, .settings.autoExposure)
        }

        var recorders: Array!{IRenderPass}
        with let graph = ref .graph
        {
            .begin()
            let sceneColor   = .createTarget("scene color", {width: width, height: height, samples: 1, format: .Rgba16Float, sampled: true})
            let display      = .importTarget("display", target)
            let accumulation = .importBuffer("path accumulation", tracer.accumulation)

            if passes
            {
                let top = me.rayStructures.declare(graph, ref recorders)
                let trace = .addPass("path trace", .Compute)
                if top.isValid()
                {
                    .read(trace, top)
                }

                tracer.tracePass.accumulation = accumulation
                .write(trace, accumulation)
                recorders.add(ref tracer.tracePass)
            }

            tracer.resolvePass.sceneColor = sceneColor
            let resolved = .addPass("path resolve")
            .read(resolved, accumulation)
            .write(resolved, sceneColor)
            recorders.add(ref tracer.resolvePass)

            if me.postProcessing
            {
                me.post.declare(graph, sceneColor, me.settings, ref outputPass, ref recorders)
            }

            outputPass.sceneColor = sceneColor
            outputPass.display    = display
            let output = .addPass("output")
            .read(output, sceneColor)
            if outputPass.bloom.isValid()
            {
                .read(output, outputPass.bloom)
            }

            if outputPass.exposure.isValid()
            {
                .read(output, outputPass.exposure)
            }

            if outputPass.localExposure.isValid()
            {
                .read(output, outputPass.localExposure)
            }

            .write(output, display)
            recorders.add(ref outputPass)
        }

        .graph.profiler = profiler
        try .graph.execute(.device, recorders.toSlice())
        if passes
        {
            .rayStructures.submitted()
        }

        for ticket in .graph.submissions()
        {
            .frames.track(ticket)
        }

        profiler.endFrame(.device, .graph.submissions())
    }
}
