#global internal

using Core, Core.Math

// The GPU side of the probe volume of a renderer: the atlases of the probes' maps, their data,
// the constants the shaders read, the results of the rays of each update, and the compute
// pipelines that trace and blend them.
//
// [[GlobalIllumination.prepare]] creates them for the layout of the settings, again when it
// changes, every probe fresh. [[GlobalIllumination.beginFrame]] then centers the cascades on the
// eye and chooses the probes the frame updates; [[GlobalIllumination.setScene]] names what the
// rays see, and [[GlobalIllumination.writeConstants]] sends the constants. With a scene to trace,
// [[GlobalIllumination.declare]] adds four compute passes to the frame graph: the trace of the
// rays, the relocation and classification of the probes, and the blends into the irradiance and
// distance maps. Shading passes read the volume through [[GlobalIllumination.probeVolumeIndex]]
// and [[GlobalIllumination.probeDataIndex]], which `shaders/probesforward.glsl` reaches from the
// push constants of the light grid.
#[Swag.NoCopy]
struct GlobalIllumination
{
    volume:          ProbeVolume
    constants:       GpuProbeVolume
    irradiance:      TextureHandle     // Irradiance maps of every probe, Rgba16Float.
    visibility:      TextureHandle     // Mean and mean square distance maps of every probe, Rg16Float.
    irradianceEntry: Descriptor
    visibilityEntry: Descriptor
    sampler:         SamplerHandle     // Bilinear, clamped, without mips.
    samplerEntry:    Descriptor
    data:            BufferHandle      // Two texels per probe: offset and state, grid coordinate and updates.
    dataEntry:       Descriptor
    constantBuffer:  BufferHandle      // The GpuProbeVolume of the frame.
    constantEntry:   Descriptor
    rays:            BufferHandle      // One texel per ray of an update.
    raysEntry:       Descriptor
    irradianceStore: Descriptor        // The irradiance atlas as a storage image.
    visibilityStore: Descriptor        // The distance atlas as a storage image.
    environment:     TextureHandle     // Cube the misses read, whose entry is `environmentEntry`.
    environmentEntry: Descriptor
    clampEntry:      Descriptor        // Trilinear clamped sampler of the cube and the material maps.
    pipelines:       [4] PipelineHandle     // By ProbeStage.
    passes:          [4] ProbePass
    active:          bool              // Whether the shading of the frame reads the probes.
    first:           u32               // First probe the frame updates.
}

// The compute passes of an update of the probes, in order.
enum ProbeStage
{
    Trace          // Traces the rays of the probes of the update.
    Relocate       // Moves the probes out of walls, and sleeps those far from any surface.
    Irradiance     // Blends the radiance of the rays into the irradiance maps.
    Visibility     // Blends the distances of the rays into the distance maps.
}

// Push constants of the probe passes: see `shaders/probecommon.glsl`.
struct ProbePushConstants
{
    volume: u32
    rays:   u32
    data:   u32
    target: u32
}

// Records one stage of the update of the probes.
struct ProbePass
{
    probes: maybe *GlobalIllumination     // Set by GlobalIllumination.prepare.
    stage:  ProbeStage
}

impl IRenderPass for ProbePass
{
    mtd impl record(_: *const RenderGraph, commands: *CommandList)
    {
        let probes = unwrap .probes
        let volume = ref probes.volume
        var push   = ProbePushConstants{probes.constantEntry.index, probes.raysEntry.index, probes.dataEntry.index, 0}
        commands.setPipeline(probes.pipelines[cast(u32, .stage)])
        switch .stage
        {
        case .Trace:
            commands.setPushConstants(push)
            commands.dispatch((volume.raysPerProbe + 31) / 32, volume.probesPerFrame)
        case .Relocate:
            commands.setPushConstants(push)
            commands.dispatch((volume.probesPerFrame + 31) / 32)
        case .Irradiance:
            push.target = probes.irradianceStore.index
            commands.setPushConstants(push)
            commands.dispatch(volume.probesPerFrame)
        case .Visibility:
            push.target = probes.visibilityStore.index
            commands.setPushConstants(push)
            commands.dispatch(volume.probesPerFrame)
        }
    }
}

// The resources of the probe volume in a frame graph, for the passes that shade with it.
struct ProbeResources
{
    irradiance: GraphResource
    visibility: GraphResource
    data:       GraphResource
}

impl GlobalIllumination
{
    private const ProbeCommonSource = #include("shaders/probecommon.glsl")
    private const ProbesSource      = #include("shaders/probes.glsl")
    private const RayTracingSource  = #include("shaders/raytracing.glsl")
    private const TraceSource       = #include("shaders/probetrace.comp")
    private const RelocateSource    = #include("shaders/proberelocate.comp")
    private const UpdateSource      = #include("shaders/probeupdate.comp")

    // Level of the environment cube a miss reads, and of the material maps a hit reads: blurred,
    // as a diffuse bounce averages them, and cheaper to fetch.
    const MissLevel     = 1_f32
    const MaterialLevel = 4_f32

    mtd opDrop()
    {
        Swag.assert(not .data.isValid(), "release the global illumination before dropping it")
    }

    // Destroys every GPU resource; the volume starts again at the next preparation.
    mtd release(device: IDevice)
    {
        func destroy(device: IDevice, entry: Descriptor)
        {
            if entry.isValid()
            {
                device.destroyDescriptor(entry)
            }
        }

        destroy(device, .irradianceEntry)
        destroy(device, .visibilityEntry)
        destroy(device, .samplerEntry)
        destroy(device, .dataEntry)
        destroy(device, .constantEntry)
        destroy(device, .raysEntry)
        destroy(device, .irradianceStore)
        destroy(device, .visibilityStore)
        destroy(device, .environmentEntry)
        destroy(device, .clampEntry)
        for pipeline in .pipelines
        {
            if pipeline.isValid()
            {
                device.destroyPipeline(pipeline)
            }
        }

        device.destroyTexture(.irradiance)
        device.destroyTexture(.visibility)
        device.destroySampler(.sampler)
        device.destroyBuffer(.data)
        device.destroyBuffer(.constantBuffer)
        device.destroyBuffer(.rays)
        .irradiance      = {}
        .visibility      = {}
        .sampler         = {}
        .data            = {}
        .constantBuffer  = {}
        .rays            = {}
        .irradianceEntry = {}
        .visibilityEntry = {}
        .samplerEntry    = {}
        .dataEntry       = {}
        .constantEntry   = {}
        .raysEntry       = {}
        .irradianceStore = {}
        .visibilityStore = {}
        .environment     = {}
        .environmentEntry = {}
        .clampEntry      = {}
        .pipelines       = [{}, {}, {}, {}]
        .active          = false
        .volume          = {}
    }

    // Reports whether `device` can trace and update probes: compute, storage textures and ray
    // queries.
    func isSupported(device: IDevice)->bool
    {
        let features = device.features()
        return features.compute and features.storageTextures and features.rayQuery
    }

    // Creates the resources of the layout of `settings` on `device`, unless they exist for it.
    //
    // Every probe starts fresh: zero maps and zero data, so it gives no light until it updates.
    mtd prepare(device: IDevice, settings: GlobalIlluminationSettings) fail
    {
        if .data.isValid() and not .volume.needsLayout(settings)
        {
            return
        }

        .release(device)
        defer #fail .release(device)
        .volume.setLayout(settings)

        let irradiance = .volume.atlasSize(ProbeVolume.IrradianceTexels)
        let visibility = .volume.atlasSize(ProbeVolume.VisibilityTexels)
        var zeros: Array!{u8}
        zeros.resize(cast(u64, Math.max(irradiance.width * irradiance.height * 8, visibility.width * visibility.height * 4)))
        .irradiance = try device.createTexture({width: irradiance.width, height: irradiance.height, format: .Rgba16Float, mipmaps: false, storage: true},
                                               zeros[0 until irradiance.width * irradiance.height * 8])
        .visibility = try device.createTexture({width: visibility.width, height: visibility.height, format: .Rg16Float, mipmaps: false, storage: true},
                                               zeros[0 until visibility.width * visibility.height * 4])
        .sampler    = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, mipFilter: .None})

        let probes = cast(u64, .volume.probeCount())
        .data           = try device.createBuffer(BufferDesc{size: probes * 32, usage: .Storage}, [])
        .constantBuffer = try device.createBuffer(BufferDesc{size: #sizeof(GpuProbeVolume), usage: .Storage}, [])
        .rays           = try device.createBuffer(BufferDesc{size: cast(u64, .volume.probesPerFrame) * .volume.raysPerProbe * 16, usage: .Storage}, [])

        .irradianceEntry = try device.createTextureDescriptor(.irradiance)
        .visibilityEntry = try device.createTextureDescriptor(.visibility)
        .samplerEntry    = try device.createSamplerDescriptor(.sampler)
        .dataEntry       = try device.createBufferDescriptor(.data, 0, 0)
        .constantEntry   = try device.createBufferDescriptor(.constantBuffer, 0, 0)
        .raysEntry       = try device.createBufferDescriptor(.rays, 0, 0)
        .irradianceStore = try device.createStorageTextureDescriptor(.irradiance, 0)
        .visibilityStore = try device.createStorageTextureDescriptor(.visibility, 0)

        // Each stage is the shared probe code, the stage's own, and for the trace hit shading.
        func compile(device: IDevice, define: string, stage: string, traces: bool)->PipelineHandle fail
        {
            var source = String.from("#version 450\n")
            source += define
            source += cast(string, ProbeCommonSource)
            source += cast(string, ProbesSource)
            if traces
            {
                source += cast(string, RayTracingSource)
            }

            source += stage
            return try device.createComputePipeline({shaders: {glslCompute: source}, pushConstantBytes: cast(u32, #sizeof(ProbePushConstants))})
        }

        .pipelines[cast(u32, ProbeStage.Trace)]      = try compile(device, "", cast(string, TraceSource), true)
        .pipelines[cast(u32, ProbeStage.Relocate)]   = try compile(device, "", cast(string, RelocateSource), false)
        .pipelines[cast(u32, ProbeStage.Irradiance)] = try compile(device, "#define PROBE_IRRADIANCE\n", cast(string, UpdateSource), false)
        .pipelines[cast(u32, ProbeStage.Visibility)] = try compile(device, "", cast(string, UpdateSource), false)
        .passes = [{me, .Trace}, {me, .Relocate}, {me, .Irradiance}, {me, .Visibility}]
    }

    // Centers the cascades on `eye` and chooses the probes this frame updates.
    mtd beginFrame(settings: GlobalIlluminationSettings, eye: Vector3)
    {
        .volume.follow(eye)
        let batch = .volume.schedule()
        .first = batch.first
        .volume.fillConstants(ref .constants, settings, batch.first, .volume.frame)
        .constants.atlases = [.irradianceEntry.index, .visibilityEntry.index, .samplerEntry.index, .dataEntry.index]
        .constants.scene   = [0, 0, 0, 0]
        .active = true
    }

    // Names what the rays of the frame see: the top level and the tables of `scene`, `lightCount`
    // lights in the light data `lights` (zero for none), and the environment, whose prefiltered
    // cube `environment` is read through `clamp`, a trilinear clamped sampler.
    mtd setScene(device: IDevice, scene: *const RayTracingScene, lights: Descriptor, lightCount: u32, environment: *const Environment, clamp: SamplerHandle) fail
    {
        if not .clampEntry.isValid()
        {
            .clampEntry = try device.createSamplerDescriptor(clamp)
        }

        let cube = environment.specular.texture
        if cube.id != .environment.id
        {
            if .environmentEntry.isValid()
            {
                device.destroyDescriptor(.environmentEntry)
            }

            .environmentEntry = {}
            .environment      = cube
            if cube.isValid()
            {
                .environmentEntry = try device.createTextureDescriptor(cube)
            }
        }

        // A miss reads the cube a little blurred, which the rays of an update average anyway; the
        // estimate of the environment's diffuse light reads its blurriest level.
        let levels = cast(f32, Math.max(environment.specular.levels, 1))
        .constants.scene       = [scene.topEntry.index, scene.recordEntry.index, scene.materialEntry.index, lights.index]
        .constants.lighting    = [lights.isValid() ? lightCount : 0, .environmentEntry.index, .clampEntry.index, 0]
        .constants.environment = [environment.intensity, Math.min(MissLevel, levels - 1), MaterialLevel, levels - 1]

        // The rows of the turn from world to environment directions.
        let rotation = environment.uniforms().rotation
        for row in 3
        {
            for column in 3
            {
                .constants.environmentRotation[row * 4 + column] = rotation.m[column, row]
            }
        }
    }

    // Sends the constants of the frame to the device.
    mtd writeConstants(device: IDevice) fail
    {
        try device.writeBuffer(.constantBuffer, 0, Swag.makeSlice(cast([*] const u8, ref .constants), #sizeof(GpuProbeVolume)))
    }

    // Adds the passes of the update of the frame to `graph` and their recorders to `recorders`,
    // after the passes that build `top`, the top level of the scene. Returns the resources the
    // shading passes read.
    mtd declare(graph: *RenderGraph, recorders: *Array!{IRenderPass}, top: GraphResource)->ProbeResources
    {
        var result: #returntype
        result.irradiance = graph.importTexture("probe irradiance", .irradiance, .ShaderRead)
        result.visibility = graph.importTexture("probe distances", .visibility, .ShaderRead)
        result.data       = graph.importBuffer("probe data", .data)
        let rays          = graph.importBuffer("probe rays", .rays)

        let trace = graph.addPass("probe trace", .Compute)
        graph.read(trace, top)
        graph.read(trace, result.irradiance)
        graph.read(trace, result.visibility)
        graph.read(trace, result.data)
        graph.write(trace, rays)
        recorders.add(ref .passes[cast(u32, ProbeStage.Trace)])

        let relocate = graph.addPass("probe relocation", .Compute)
        graph.read(relocate, rays)
        graph.write(relocate, result.data)
        recorders.add(ref .passes[cast(u32, ProbeStage.Relocate)])

        let irradiance = graph.addPass("probe irradiance", .Compute)
        graph.read(irradiance, rays)
        graph.read(irradiance, result.data)
        graph.write(irradiance, result.irradiance)
        recorders.add(ref .passes[cast(u32, ProbeStage.Irradiance)])

        let visibility = graph.addPass("probe distances", .Compute)
        graph.read(visibility, rays)
        graph.read(visibility, result.data)
        graph.write(visibility, result.visibility)
        recorders.add(ref .passes[cast(u32, ProbeStage.Visibility)])
        return result
    }

    // Returns the resources of the volume in `graph` for a frame that does not update it.
    mtd declareRead(graph: *RenderGraph)->ProbeResources
    {
        var result: #returntype
        result.irradiance = graph.importTexture("probe irradiance", .irradiance, .ShaderRead)
        result.visibility = graph.importTexture("probe distances", .visibility, .ShaderRead)
        result.data       = graph.importBuffer("probe data", .data)
        return result
    }

    // Returns the index of the volume constants in the buffer table, zero when shading does not
    // read the probes.
    mtd const probeVolumeIndex()->u32 => .active ? .constantEntry.index : 0

    // Returns the index of the probe data in the buffer table, zero when shading does not read
    // the probes.
    mtd const probeDataIndex()->u32 => .active ? .dataEntry.index : 0
}
