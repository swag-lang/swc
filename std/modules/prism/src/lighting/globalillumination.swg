#global internal

using Core, Core.Math

// The GPU side of the probe volume of a renderer: the atlases of the probes' maps, their data,
// the constants the shaders read, the results of the rays of each update, and the compute
// pipelines that trace and blend them.
//
// [[GlobalIllumination.prepare]] creates them for the layout of the settings, again when it
// changes, every probe fresh. [[GlobalIllumination.beginFrame]] then centers the cascades on the
// eye, and [[GlobalIllumination.writeConstants]] sends the constants. With a traced scene,
// [[GlobalIllumination.declare]] adds six compute passes to the frame graph: the schedule, which
// lists the probes the frame updates by priority within the ray budget and writes the arguments
// of the indirect dispatches of the others; the trace of their rays through the [[RayScene]] of
// the renderer; with the experimental radiance cache, the gathering of their radiance into it;
// the relocation and classification of the probes; and the blends into the irradiance and
// distance maps. Shading passes read the volume through [[GlobalIllumination.probeVolumeIndex]]
// and [[GlobalIllumination.probeDataIndex]], which the forward shading (`renderer/shaders/shading.swg`) reaches from the
// push constants of the light grid.
#[Swag.NoCopy]
struct GlobalIllumination
{
    volume:           ProbeVolume
    constants:        Shading.ProbeConstants
    irradiance:       TextureHandle     // Irradiance maps with the emission history below, Rgba16Float.
    visibility:       TextureHandle     // Mean and mean square distance maps of every probe, Rg16Float.
    irradianceEntry:  Descriptor
    visibilityEntry:  Descriptor
    sampler:          SamplerHandle     // Bilinear, clamped, without mips.
    samplerEntry:     Descriptor
    data:             BufferHandle     // Three texels per probe: offset and state, grid coordinate and updates, blend frames and excess (`shaders/probes.swg`).
    dataEntry:        Descriptor
    schedule:         BufferHandle     // The probes a frame updates and the arguments of its dispatches (`shaders/probecommon.swg`).
    scheduleEntry:    Descriptor
    constantBuffer:   BufferHandle     // The constants of the frame.
    constantEntry:    Descriptor
    rays:             BufferHandle     // The ray results and, with the cache, room for their path transmission.
    raysEntry:        Descriptor
    rayTintOffset:    u32     // Transmission texel offset in `rays`, zero when the trace applies the filter.
    cache:            RadianceCache          // Persistent world-space radiance gathered by probe rays.
    irradianceStore:  Descriptor             // The irradiance atlas as a storage image.
    visibilityStore:  Descriptor             // The distance atlas as a storage image.
    scene:            Shading.TraceScene     // Tables of the traced scene of the frame, for the trace.
    hits:             BufferHandle           // Hits of the hardware trace whose light waits for the lighting pass, after its dispatch.
    hitsEntry:        Descriptor
    pipelines:        [7] PipelineHandle     // By ProbeStage.
    tracePipelines:   [14] PipelineHandle     // Each ProbeTraceVariant is built on its first use.
    lightPipelines:   [7] PipelineHandle     // Deferred lighting for each hardware probe trace variant.
    defersLight:      bool     // Whether the trace of the frame leaves the light of its hits to a pass of its own.
    traceVariant:     ProbeTraceVariant
    traceRayQuery:    bool
    passes:           [7] ProbePass
    graphicsHandoff:  GraphBarrierPass
    debug:            ProbeDebug     // The debug view of the settings.
    active:           bool           // Whether the shading of the frame reads the probes.
    updated:          bool           // Whether a frame updated the probes since their layout was set.
    lightingHash:     u64            // Hash of the lights, environment and geometry of the last frame.
    lightingKnown:    bool           // Whether `lightingHash` holds a frame's lighting.
    gatherFrame:      u32            // The directional cache can outlive a probe layout.
    gridFrame:        u32            // Last frame that replaced a large part of the probes: a first layout, a cut, or a new spacing.
    scrollFrame:      u32            // Last frame whose grid was not the one of the frame before.
    lightingFrame:    u32            // Frame of the last edit of the lighting, zero before any.
    lightingMoving:   bool           // Whether that edit followed another one by a few frames.
    geometryRevision: u64            // Streamed geometry seen by the fixed rays.
    geometryFrame:    u32            // Last batch, pending a sweep without another arrival.
    placementHash:    u64            // Rigid geometry, instance transforms and material coverage used by the fixed rays.
    placementFrame:   u32            // First frame that can supply a current placement for that geometry.
    unboundedLightSamples: u32       // Lamp samples per non-fixed probe hit, zero for exhaustive lighting.
}

enum ProbeTraceVariant
{
    Software
    Hardware
    DiffuseSoftware
    DiffuseHardware
    MaterialFactors
    HardwareFactors
    GlassFactors
    HardwareGlassFactors
    UnlitSoftware
    UnlitHardware
    MeshFactors
    HardwareMeshFactors
    MeshSheetFactors
    HardwareMeshSheetFactors
}

enum MeshProbeFactors
{
    None
    Opaque
    Sheets
}

private func probeLightIndex(variant: ProbeTraceVariant)->u32
{
    switch variant
    {
    case .DiffuseHardware:      return 1
    case .HardwareFactors:      return 2
    case .HardwareGlassFactors: return 3
    case .UnlitHardware:        return 4
    case .HardwareMeshFactors:  return 5
    case .HardwareMeshSheetFactors: return 6
    default:                    return 0
    }
}

// The compute passes of an update of the probes, in order.
enum ProbeStage
{
    Schedule       // Lists the probes the frame updates.
    Trace          // Traces the rays of the probes of the update.
    Light          // Lights the hits the hardware trace deferred.
    Cache          // Adds their radiance and hit positions to the world-space cache.
    Relocate       // Moves the probes out of walls, and sleeps those far from any surface.
    Irradiance     // Blends the radiance of the rays into the irradiance maps.
    Visibility     // Blends the distances of the rays into the distance maps.
}

// Records one stage of the update of the probes.
struct ProbePass
{
    probes: maybe *GlobalIllumination     // Set by GlobalIllumination.prepare.
    stage:  ProbeStage
}

impl IRenderPass for ProbePass
{
    mtd impl record(_: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let probes = unwrap .probes
        var push   = Shading.ProbePush{probes.constantEntry.index, probes.raysEntry.index, probes.dataEntry.index, 0, probes.cache.descriptor.index}
        switch .stage
        {
        case .Trace: commands.setPipeline(probes.tracePipelines[cast(u32, probes.traceVariant)])
        case .Light: commands.setPipeline(probes.lightPipelines[probeLightIndex(probes.traceVariant)])
        default:     commands.setPipeline(probes.pipelines[cast(u32, .stage)])
        }

        // The schedule pass writes the arguments of the dispatches of the others: `shaders/probecommon.swg`.
        const ArgumentBytes = 16_u64
        switch .stage
        {
        case .Schedule:
            push.target     = probes.defersLight ? probes.hitsEntry.index : 0
            push.maxFull    = probes.volume.dispatchLimits.full
            push.maxPartial = probes.volume.dispatchLimits.partial
            push.maxListed  = probes.volume.dispatchLimits.listed
            commands.setPushConstants(push)
            commands.dispatch(1)

        case .Trace:

            // The second dispatch is that of the probes that trace their fixed rays only.
            var constants = Shading.ProbeTracePush{scene: probes.scene, volume: push.volume, rays: push.rays, data: push.data,
                                                   cache: probes.cache.descriptor.index, hits: probes.defersLight ? probes.hitsEntry.index : 0,
                                                   unboundedSamples: probes.unboundedLightSamples, cacheTint: probes.rayTintOffset}
            commands.setPushConstants(constants)
            commands.dispatchIndirect(probes.schedule, 0)
            constants.isFixed = 1
            commands.setPushConstants(constants)
            commands.dispatchIndirect(probes.schedule, ArgumentBytes)

        case .Light:
            commands.setPushConstants(Shading.ProbeTracePush{scene: probes.scene, volume: push.volume, rays: push.rays, data: push.data,
                                                           hits: probes.hitsEntry.index, unboundedSamples: probes.unboundedLightSamples})
            commands.dispatchIndirect(probes.hits, 0)

        case .Cache:

            // One invocation per ray the frame can trace; those past the rays of the schedule stop.
            push.target = probes.rayTintOffset
            commands.setPushConstants(push)
            commands.dispatch((probes.volume.rayCapacity() + 63) / 64)

        case .Relocate:
            commands.setPushConstants(push)
            commands.dispatchIndirect(probes.schedule, 2 * ArgumentBytes)

        case .Irradiance:
            push.target = probes.irradianceStore.index
            commands.setPushConstants(push)
            commands.dispatchIndirect(probes.schedule, 3 * ArgumentBytes)

        case .Visibility:
            push.target = probes.visibilityStore.index
            commands.setPushConstants(push)
            commands.dispatchIndirect(probes.schedule, 3 * ArgumentBytes)
        }
    }
}

// The resources of the probe volume in a frame graph, for the passes that shade with it.
struct ProbeResources
{
    irradiance: GraphResource
    visibility: GraphResource
    data:       GraphResource
    cache:      GraphResource
    rays:       GraphResource
    schedule:   GraphResource
    hits:       GraphResource     // Hits the trace leaves to the lighting pass.
    constants:  GraphResource     // The constants passed between queues during an asynchronous update.
}

// What the shaders that read the probes share, then their passes alone.
const SwagProbes              = #run swagFile("probes.swg", #include("shaders/probes.swg"))
private const SwagProbeCommon = #run swagFile("probecommon.swg", #include("shaders/probecommon.swg"))
const SwagRadianceCache       = #run swagFile("radiancecache.swg", #include("shaders/radiancecache.swg"))
const SwagReflectance         = #run swagFile("reflectance.swg", #include("shaders/reflectance.swg"))

impl GlobalIllumination
{
    // Three placement and scheduling texels, then two directional radiance texels per probe.
    private const ProbeBytes = 80_u64

    // Frames between two edits of the lighting past which they are not one animation.
    private const LightingAnimationGap = 4_u32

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
        destroy(device, .scheduleEntry)
        destroy(device, .constantEntry)
        destroy(device, .raysEntry)
        destroy(device, .hitsEntry)
        destroy(device, .irradianceStore)
        destroy(device, .visibilityStore)
        .cache.release(device)
        .debug.release(device)
        for pipeline in .pipelines
        {
            if pipeline.isValid()
            {
                device.destroyPipeline(pipeline)
            }
        }

        for pipeline in .tracePipelines where pipeline.isValid()
        {
            device.destroyPipeline(pipeline)
        }

        for pipeline in .lightPipelines where pipeline.isValid()
        {
            device.destroyPipeline(pipeline)
        }

        device.destroyTexture(.irradiance)
        device.destroyTexture(.visibility)
        device.destroySampler(.sampler)
        device.destroyBuffer(.data)
        device.destroyBuffer(.schedule)
        device.destroyBuffer(.constantBuffer)
        device.destroyBuffer(.rays)
        device.destroyBuffer(.hits)
        .irradiance       = {}
        .visibility       = {}
        .sampler          = {}
        .data             = {}
        .schedule         = {}
        .constantBuffer   = {}
        .rays             = {}
        .irradianceEntry  = {}
        .visibilityEntry  = {}
        .samplerEntry     = {}
        .dataEntry        = {}
        .scheduleEntry    = {}
        .constantEntry    = {}
        .raysEntry        = {}
        .hits             = {}
        .hitsEntry        = {}
        .irradianceStore  = {}
        .visibilityStore  = {}
        .pipelines        = [{}, {}, {}, {}, {}, {}, {}]
        .tracePipelines   = [{}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}]
        .lightPipelines   = [{}, {}, {}, {}, {}, {}, {}]
        .defersLight      = false
        .rayTintOffset    = 0
        .traceVariant     = .Software
        .traceRayQuery    = false
        .active           = false
        .updated          = false
        .volume           = {}
        .lightingKnown    = false
        .lightingFrame    = 0
        .lightingMoving   = false
        .placementFrame   = 0
        .geometryRevision = 0
        .geometryFrame    = 0
        .constants.cascades[0].origin.w = 0
    }

    // Reports whether `device` can trace the scene's BVH and update the irradiance maps on the GPU.
    func isSupported(device: IDevice)->bool
    {
        return supports(device.features())
    }

    // Reports whether this device can update probes, including through the software BVH.
    func supports(features: DeviceFeatures)->bool
    {
        return features.compute and features.storageBuffers and features.storageTextures
    }

    // Creates the resources of the layout of `settings` on `device`, unless they exist for it.
    //
    // Every probe starts fresh: zero maps and zero data, so it gives no light until it updates.
    mtd prepare(device: IDevice, settings: GlobalIlluminationSettings, automatic: bool) fail
    {
        // The schedule addresses a single 32-byte record per ray. Keep
        // complete probe batches within the device's descriptor range.
        var layout = settings
        let limit  = device.features().maxStorageBufferBytes
        if limit != 0
        {
            layout.rayBudget = cast(u32, Math.min(cast(u64, settings.rayBudget), limit / 32))
        }

        var dispatchLimits: ProbeDispatchLimits
        if device is VulkanDevice as vulkan
        {
            let groups = vulkan.maxDispatchGroups()
            dispatchLimits.full    = Math.min(groups[0], groups[1])
            dispatchLimits.partial = groups[1]
            dispatchLimits.listed  = cast(u32, Math.min(cast(u64, groups[0]) * 32, cast(u64, Swag.U32.Max)))
            if layout.useRadianceCache
            {
                layout.rayBudget = cast(u32, Math.min(cast(u64, layout.rayBudget), cast(u64, groups[0]) * 64))
            }
        }

        if .data.isValid() and
           .volume.automatic == automatic and
           .cache.buffer.isValid() == settings.useRadianceCache and
           not .volume.needsLayout(layout)
        {
            .volume.dispatchLimits = dispatchLimits
            return
        }

        .release(device)
        defer #fail .release(device)
        .volume.setLayout(layout, automatic)
        .volume.dispatchLimits = dispatchLimits

        if device is VulkanDevice as vulkan
        {
            let limit = vulkan.maxTextureDimension()
            let fits  = .volume.fitAtlases(limit)
        if .volume.storageCount() > .volume.probeCount()
        {
                let irradiance = .volume.atlasSize(ProbeVolume.IrradianceTexels)
                let visibility = .volume.atlasSize(ProbeVolume.VisibilityTexels)
                let bytes      = cast(u64, irradiance.width) * irradiance.height * 8 +
                                 cast(u64, visibility.width) * visibility.height * 4 +
                                 cast(u64, .volume.storageCount()) * ProbeBytes
                if not fits or bytes > vulkan.availableMemory()
                {
                    .volume.storageCounts = .volume.counts
                    discard .volume.fitAtlases(limit)
                }
            }
        }

        let irradiance = .volume.atlasSize(ProbeVolume.IrradianceTexels)
        let visibility = .volume.atlasSize(ProbeVolume.VisibilityTexels)
        let lightDesc  = TextureDesc{width: irradiance.width, height: irradiance.height, format: .Rgba16Float, mipmaps: false, storage: true}
        let depthDesc  = TextureDesc{width: visibility.width, height: visibility.height, format: .Rg16Float, mipmaps: false, storage: true}
        var zeros: Array!{u8}
        switch device
        {
        case VulkanDevice as vulkan:
            .irradiance = try vulkan.createClearedColorTexture(lightDesc)
            .visibility = try vulkan.createClearedColorTexture(depthDesc)

        default:
            let lightBytes = cast(u64, irradiance.width) * irradiance.height * 8
            let depthBytes = cast(u64, visibility.width) * visibility.height * 4
            zeros.resize(Math.max(lightBytes, depthBytes))
            .irradiance = try device.createTexture(lightDesc, zeros[0 until lightBytes])
            .visibility = try device.createTexture(depthDesc, zeros[0 until depthBytes])
        }

        .sampler = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, mipFilter: .None})

        // Six header texels, four probes per texel and a base direction per ray.
        let probes = cast(u64, .volume.probeCount())

        // The data and the schedule start at zero: device memory is uninitialized and could hold
        // a valid-looking old probe, or cursors beyond the probes.
        // Two tables of transmitted light of 4096 cells, two texels per cell (probes.swg).
        let dataSize     = cast(u64, .volume.storageCount()) * ProbeBytes + 2 * 4096 * 32
        let scheduleSize = (6 + (probes + 3) / 4 + .volume.raysPerProbe) * 16
        zeros.resize(Math.max(dataSize, scheduleSize))

        .data           = try device.createBuffer(BufferDesc{size: dataSize, usage: .Storage | .CopySource}, zeros[0 until dataSize])
        .schedule       = try device.createBuffer(BufferDesc{size: scheduleSize, usage: .Storage | .Indirect | .CopySource}, zeros[0 until scheduleSize])
        .constantBuffer = try device.createBuffer(BufferDesc{size: #sizeof(Shading.ProbeConstants), usage: .Storage}, [])
        let rayBytes    = settings.useRadianceCache ? 48_u64 : 32_u64
        .rays           = try device.createBuffer(BufferDesc{size: cast(u64, .volume.rayCapacity()) * rayBytes, usage: .Storage}, [])
        if device.features().rayQuery
        {
            .hits      = try device.createBuffer(BufferDesc{size: (cast(u64, .volume.rayCapacity()) * 3 + 1) * 16, usage: .Storage | .Indirect}, [])
            .hitsEntry = try device.createBufferDescriptor(.hits, 0, 0)
        }

        if settings.useRadianceCache
        {
            try .cache.prepare(device)
        }

        .irradianceEntry = try device.createTextureDescriptor(.irradiance)
        .visibilityEntry = try device.createTextureDescriptor(.visibility)
        .samplerEntry    = try device.createSamplerDescriptor(.sampler)
        .dataEntry       = try device.createBufferDescriptor(.data, 0, 0)
        .scheduleEntry   = try device.createBufferDescriptor(.schedule, 0, 0)
        .constantEntry   = try device.createBufferDescriptor(.constantBuffer, 0, 0)
        .raysEntry       = try device.createBufferDescriptor(.rays, 0, 0)
        .irradianceStore = try device.createStorageTextureDescriptor(.irradiance, 0)
        .visibilityStore = try device.createStorageTextureDescriptor(.visibility, 0)

        .pipelines[cast(u32, ProbeStage.Schedule)] = try compile(device, .Schedule)
        if settings.useRadianceCache
        {
            .pipelines[cast(u32, ProbeStage.Cache)] = try compile(device, .Cache)
        }

        .pipelines[cast(u32, ProbeStage.Relocate)]   = try compile(device, .Relocate)
        .pipelines[cast(u32, ProbeStage.Irradiance)] = try compile(device, .Irradiance)
        .pipelines[cast(u32, ProbeStage.Visibility)] = try compile(device, .Visibility)
        .passes = [{me, .Schedule}, {me, .Trace}, {me, .Light}, {me, .Cache}, {me, .Relocate}, {me, .Irradiance}, {me, .Visibility}]
    }

    private func compile(device: IDevice, stage: ProbeStage)->PipelineHandle fail => try device.createComputePipeline(passDesc(stage))

    private func passDesc(stage: ProbeStage)->ComputePipelineDesc
    {
        return {shaders: passShaders(stage), pushConstantBytes: cast(u32, #sizeof(Shading.ProbePush))}
    }

    // Reports whether the device still builds the passes that [[prepare]] creates with a volume.
    mtd const buildsPasses(device: IDevice, settings: GlobalIlluminationSettings)->bool
    {
        if .data.isValid()
        {
            return false
        }

        var compute: Array!{ComputePipelineDesc}
        for stage in [ProbeStage.Schedule, .Cache, .Relocate, .Irradiance, .Visibility] where stage != .Cache or settings.useRadianceCache
        {
            compute.add(passDesc(stage))
        }

        return buildsPipelines(device, compute.toSlice())
    }

    // Returns the shaders of a pass that traces no ray.
    func passShaders(stage: ProbeStage)->ShaderSources
    {
        const ScheduleSwag   = #run probeShader("scheduleProbes", "probeschedule.swg", #include("shaders/probeschedule.swg"))
        const RelocateSwag   = #run probeShader("relocateProbes", "proberelocate.swg", #include("shaders/proberelocate.swg"))
        const IrradianceSwag = #run probeShader("updateProbeIrradiance", "probeupdate.swg", #include("shaders/probeupdate.swg"))
        const VisibilitySwag = #run probeShader("updateProbeVisibility", "probeupdate.swg", #include("shaders/probeupdate.swg"))
        const CacheSwag      = #run stageOf("collectProbeRays", [SwagCommon, SwagProbes, SwagProbeCommon, SwagRadianceCache, swagFile("probecache.swg", #include("shaders/probecache.swg"))])
        switch stage
        {
        case .Schedule:   return {compute: ScheduleSwag, name: "probeschedule.comp"}
        case .Cache:      return {compute: CacheSwag, name: "probecache.comp"}
        case .Relocate:   return {compute: RelocateSwag, name: "proberelocate.comp"}
        case .Irradiance: return {compute: IrradianceSwag, name: "probeupdate.comp"}
        case .Visibility: return {compute: VisibilitySwag, name: "probeupdate.comp"}
        default:          return {}     // The trace and its light have no text here.
        }
    }

    private func probeShader(entry, name: string, source: [..] const u8)->StageSource
    {
        return stageOf(entry, [SwagCommon, SwagProbes, SwagProbeCommon, swagFile(name, source)])
    }

    // Returns the shaders of the trace of the probes, or with `lights` those of the pass that lights the hits the hardware
    // trace deferred.
    func traceShaders(rayQuery, diffuse: bool, lights = false, factors = false, glass = false, unlit = false, emitterFactors = MeshProbeFactors.None)->ShaderSources
    {
        const Rich            = Shading.TraceMode.Rigid | .Panes | .Shells | .Sheets
        const Plain           = Shading.TraceMode.Rigid | .Plain
        const Factors         = Shading.TraceMode.Rigid | .CoverageFactors
        const Software        = #run traceShader("traceProbes", Rich)
        const SoftwareFactors = #run traceShader("traceProbes", Factors)
        const Hardware        = #run traceShader("traceProbes", Rich | .TopOnly)
        const HardwareFactors = #run traceShader("traceProbes", Factors | .TopOnly)
        const Lights          = #run traceShader("lightProbeHits", Rich | .TopOnly)
        const FactorLights    = #run traceShader("lightProbeHits", Factors | .TopOnly)
        const GlassFactors    = Factors | .Panes | .Shells
        const SoftwareGlass   = #run traceShader("traceProbes", GlassFactors)
        const HardwareGlass   = #run traceShader("traceProbes", GlassFactors | .TopOnly)
        const GlassLights     = #run traceShader("lightProbeHits", GlassFactors | .TopOnly)

        const Unlit        = Shading.TraceMode.Rigid | .UnlitScene
        const UnlitSoft    = #run traceShader("traceProbes", Unlit)
        const UnlitQueries = #run traceShader("traceProbes", Unlit | .TopOnly)
        const UnlitLights  = #run traceShader("lightProbeHits", Unlit | .TopOnly)
        if unlit
        {
            return lights ? {compute: UnlitLights, name: "probelight.unlit.comp"} :
                            {compute: rayQuery ? UnlitQueries : UnlitSoft, name: "probetrace.unlit.comp"}
        }

        if glass
        {
            return lights ? {compute: GlassLights, name: "probelight.comp"} :
                            {compute: rayQuery ? HardwareGlass : SoftwareGlass, name: "probetrace.glass.factors.comp"}
        }

        if emitterFactors == .Sheets
        {
            const SheetFactors  = Factors | .FactorMeshEmitters | .Sheets
            const SheetSoftware = #run traceShader("traceProbes", SheetFactors)
            const SheetHardware = #run traceShader("traceProbes", SheetFactors | .TopOnly)
            const SheetLights   = #run traceShader("lightProbeHits", SheetFactors | .TopOnly)
            return lights ? {compute: SheetLights, name: "probelight.sheets.factors.comp"} :
                            {compute: rayQuery ? SheetHardware : SheetSoftware, name: "probetrace.sheets.factors.comp"}
        }

        if emitterFactors == .Opaque
        {
            const MeshFactors = Factors | .FactorMeshEmitters
            const MeshSoftware = #run traceShader("traceProbes", MeshFactors)
            const MeshHardware = #run traceShader("traceProbes", MeshFactors | .TopOnly)
            const MeshLights   = #run traceShader("lightProbeHits", MeshFactors | .TopOnly)
            return lights ? {compute: MeshLights, name: "probelight.emitters.factors.comp"} :
                            {compute: rayQuery ? MeshHardware : MeshSoftware, name: "probetrace.emitters.factors.comp"}
        }

        // A scene without glass, sheets nor emitters.
        const DiffuseSoftware = #run traceShader("traceProbes", Plain)
        const DiffuseHardware = #run traceShader("traceProbes", Plain | .TopOnly)
        const DiffuseLights   = #run traceShader("lightProbeHits", Plain | .TopOnly)
        if lights
        {
            return {compute: diffuse ? DiffuseLights : (factors ? FactorLights : Lights), name: "probelight.comp"}
        }

        if factors
        {
            return {compute: rayQuery ? HardwareFactors : SoftwareFactors, name: "probetrace.factors.comp"}
        }

        let swag = rayQuery ? (diffuse ? DiffuseHardware : Hardware) : (diffuse ? DiffuseSoftware : Software)
        return {compute: swag, name: "probetrace.comp"}
    }

    private func traceShader(entry: string, mode: Shading.TraceMode)->StageSource
    {
        let files = [SwagCommon, SwagScreenSpace, SwagProbes, SwagProbeCommon, SwagRadianceCache, RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights, swagFile("probetrace.swg", #include("shaders/probetrace.swg"))]
        return stageOf(entry, files, [cast(u64, mode)])
    }

    private func diffuseTrace(scene: *const RayScene)->bool => not scene.advancedProbeSurfaces and not scene.hasLights()

    // Constant materials use coverage and surface factors, including the tint of clear glass.
    // An active panorama also tests visibility between probes and the viewer.
    private func factorSurfaces(scene: *const RayScene, allowGlass: bool, allowSheets = false)->bool
    {
        let panorama = scene.frame.environment.x > 0 and (scene.frame.counts.w & Shading.FramePanorama) != 0
        let glass    = allowGlass and scene.traceMaterials == .Panes and scene.factorGlassMaterials == scene.complexProbeMaterials
        let sheets   = allowSheets and scene.factorSheetMaterials == scene.complexProbeMaterials
        return (scene.complexProbeMaterials == 0 or glass or sheets) and not panorama and
               scene.frame.irradiance.x == 0 and scene.frame.irradiance.w == 0 and
               (scene.frame.counts.w & Shading.FrameViewTextures) == 0
    }

    func factorTrace(scene: *const RayScene)->bool => scene.frame.counts.x == 0 and factorSurfaces(scene, true)

    // During scene preparation the frame light count has not been published yet.
    func emitterFactorTrace(scene: *const RayScene, preparing = false)->bool
    {
        let emitters = preparing ? scene.hasLights() : scene.frame.counts.x != 0
        return emitters and scene.traceMaterials != .Panes and factorSurfaces(scene, false, allowSheets: true)
    }

    private func meshProbeFactors(scene: *const RayScene, preparing = false)->MeshProbeFactors
    {
        if not emitterFactorTrace(scene, preparing)
        {
            return .None
        }

        return scene.factorSheetMaterials != 0 ? .Sheets : .Opaque
    }

    // Queues the trace selected by the uploaded scene alongside its other frame pipelines, and returns its shader name.
    #[Swag.Discardable]
    internal func prepareTracePipeline(device: *VulkanDevice, scene: *const RayScene, rayQueries: bool)->string
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        let unlit   = scene.onlyUnlitSurfaces()
        let diffuse = not unlit and diffuseTrace(scene)
        let emitters = not unlit and not diffuse ? meshProbeFactors(scene, preparing: true) : MeshProbeFactors.None
        let factors  = not unlit and not diffuse and emitters == .None and factorTrace(scene)
        let glass   = factors and scene.factorGlassMaterials != 0
        let shaders = traceShaders(rayQueries, diffuse, factors: factors, glass: glass, unlit: unlit, emitterFactors: emitters)
        device.prepareComputePipeline({shaders: shaders})
        if rayQueries
        {
            device.prepareComputePipeline({shaders: traceShaders(true, diffuse, lights: true, factors: factors, glass: glass, unlit: unlit, emitterFactors: emitters)})
            // These modes can trace in software while the top level is being built.
            if unlit or diffuse or factors or emitters != .None
            {
                device.prepareComputePipeline({shaders: traceShaders(false, diffuse, factors: factors, glass: glass, unlit: unlit, emitterFactors: emitters)})
            }
        }

        return shaders.name
    }

    // Starts building the probe passes that every scene uses. Only the scene can select the
    // trace pipeline, so its native compilation is requested when that variant is needed.
    internal func preparePipelines(device: Gpu.IPipelinePreparation)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        for stage in [ProbeStage.Schedule, .Cache, .Relocate, .Irradiance, .Visibility]
        {
            device.prepareCompute({shaders: passShaders(stage)})
        }
    }

    // Places the cascades using the scene bounds and eye, then counts the frame.
    mtd beginFrame(settings: GlobalIlluminationSettings, eye: Vector3, bounds: Bounds = {})
    {
        .unboundedLightSamples = settings.unboundedLightSamples
        .volume.follow(eye, bounds)
        .volume.frame += 1

        // Leave one unused stamp between layouts. An earlier observation
        // then always predates the new layout, even before its first edit.
        .gatherFrame += .volume.frame == 1 ? 2 : 1

        let previous = .constants.cascades
        .volume.fillConstants(ref .constants, settings, .volume.frame)
        if .volume.frame == 1 or not Memory.bytesEqual(ref previous, ref .constants.cascades)
        {
            // A grid that follows a moving camera keeps most of its probes.
            .scrollFrame = .volume.frame
            let kept = .volume.keptProbes(previous)
            if .volume.frame == 1 or 4 * kept < 3 * .volume.probeCount()
            {
                .gridFrame = .volume.frame
            }
        }

        .constants.atlases  = [.irradianceEntry.index, .visibilityEntry.index, .samplerEntry.index, .dataEntry.index]
        .constants.schedule = [.scheduleEntry.index, 0, 0, 0]
        .active = true
    }

    private mtd const sweepFrames()->u32
    {
        let perFrame = .volume.rayBudget / .volume.raysPerProbe
        return (.volume.probeCount() + perFrame - 1) / perFrame
    }

    // Frames after a step of the grid during which the camera counts as moving.
    const ScrollFrames = 32

    // Leave the full budget to lighting changes and to a layout made of new
    // cells. Once a layout has had time for an initial sweep and six more to
    // propagate bounces, spend half the budget on background refresh, and a
    // quarter while the camera moves: the few cells it brings in come first
    // in the schedule, and the others light surfaces that soon leave the view.
    // Count every slot as active so inactive probes cannot shorten the ramp.
    mtd limitSettledUpdates()
    {
        let last  = Math.max(.gridFrame, Math.max(.lightingFrame, .placementFrame))
        let sweep = .sweepFrames()
        if .volume.frame > last and .volume.frame - last >= 7 * sweep
        {
            let scrolls = .volume.frame - .scrollFrame < ScrollFrames
            .constants.rays[2] = Math.max(.volume.raysPerProbe, .volume.rayBudget / (scrolls ? 4 : 2))
        }
    }

    // A probe that moved out of a partial wall can stay on the wrong side
    // of the finished wall. Once arrivals pause for one sweep, retry displaced
    // probes from the grid centers. Readers keep the old light until
    // each probe gets its turn. A continuous stream must not starve later probes.
    mtd settleGeometry(revision: u64)
    {
        if revision != .geometryRevision
        {
            .geometryRevision = revision
            .geometryFrame    = .volume.frame
        }
        else if .geometryFrame and .volume.frame - .geometryFrame >= .sweepFrames()
        {
            // The fourth word after the first grid origin is free.
            .constants.cascades[0].origin.w = cast(s32, .volume.frame)
            .placementFrame = .volume.frame
            .geometryFrame  = 0
        }
    }

    // Sends the constants of the frame to the device.
    mtd writeConstants(device: IDevice) fail
    {
        try device.writeBuffer(.constantBuffer, 0, Swag.makeSlice(cast([*] const u8, ref .constants), #sizeof(Shading.ProbeConstants)))
    }

    // Prepares the probe trace and stamps the last edit of its geometry or incident light.
    mtd prepareTrace(device: IDevice, scene: *RayScene, rayQueries: bool, directMesh: bool, activity: maybe *ViewActivityLog, deferHardware, awaitsTop: bool, interactive: maybe *VulkanDevice)->bool fail
    {
        .traceRayQuery = rayQueries and scene.frame.hasTop()
        let unlit    = scene.onlyUnlitSurfaces()
        let diffuse  = not unlit and diffuseTrace(scene)
        let factors  = not unlit and not diffuse and factorTrace(scene)
        let emitters = not unlit and not diffuse ? meshProbeFactors(scene) : MeshProbeFactors.None
        let glass    = factors and scene.factorGlassMaterials != 0
        var hardware = ProbeTraceVariant.Hardware
        var software = ProbeTraceVariant.Software
        if unlit
        {
            hardware = .UnlitHardware
            software = .UnlitSoftware
        }
        else if diffuse
        {
            hardware = .DiffuseHardware
            software = .DiffuseSoftware
        }
        else if glass
        {
            hardware = .HardwareGlassFactors
            software = .GlassFactors
        }
        else if emitters != .None
        {
            hardware = emitters == .Sheets ? .HardwareMeshSheetFactors : .HardwareMeshFactors
            software = emitters == .Sheets ? .MeshSheetFactors : .MeshFactors
        }
        else if factors
        {
            hardware = .HardwareFactors
            software = .MaterialFactors
        }
        if interactive and rayQueries and (.traceRayQuery or awaitsTop)
        {
            let queries = ref .tracePipelines[cast(u32, hardware)]
            if not queries.isValid()
            {
                deref queries = interactive.adoptCompute({shaders: traceShaders(true, diffuse, factors: factors, glass: glass, unlit: unlit, emitterFactors: emitters)})
            }

            // The diffuse software trace compiles in about a second: trace with it meanwhile. The
            // general one takes longer to compile than the ray queries and the top level take to
            // arrive: use it only when an earlier scene already compiled it.
            if awaitsTop or not queries.isValid()
            {
                .traceRayQuery = false
                if not unlit and not diffuse and not factors and emitters == .None and not .tracePipelines[cast(u32, software)].isValid()
                {
                    return false
                }
            }
        }
        else if device is VulkanDevice as vulkan where rayQueries and
                                                       deferHardware and
                                                       (.traceRayQuery or .volume.frame > 1) and
                                                       Swag.workerCount() and
                                                       not .tracePipelines[cast(u32, hardware)].isValid()
        {
            let ready = vulkan.preparedComputeReady({shaders: traceShaders(true, diffuse, factors: factors, glass: glass, unlit: unlit, emitterFactors: emitters)})
            .traceRayQuery = .traceRayQuery and ready
        }

        .traceVariant = .traceRayQuery ? hardware : software
        let rich = not unlit and not diffuse and (not factors or glass)
        .rayTintOffset = rich and scene.traceMaterials == .Panes and .cache.buffer.isValid() ? .volume.rayCapacity() * 2 : 0
        let pipeline = ref .tracePipelines[cast(u32, .traceVariant)]
        if interactive and not pipeline.isValid()
        {
            deref pipeline = interactive.adoptCompute({shaders: traceShaders(.traceRayQuery, diffuse, factors: factors, glass: glass, unlit: unlit, emitterFactors: emitters)})
            if not pipeline.isValid()
            {
                return false
            }
        }

        if not pipeline.isValid()
        {
            let started  = beginViewPipeline(activity, .traceRayQuery ? "Probe trace (hardware)" : "Probe trace (software)")
            var compiled = false
            defer endViewPipeline(activity, started, compiled)
            deref pipeline = try device.createComputePipeline({shaders: traceShaders(.traceRayQuery, diffuse, factors: factors, glass: glass, unlit: unlit, emitterFactors: emitters), pushConstantBytes: cast(u32, #sizeof(Shading.ProbeTracePush))})
            compiled       = true
        }

        // Until the lighting pass is ready, the trace lights its hits itself.
        let light = ref .lightPipelines[probeLightIndex(.traceVariant)]
        if .traceRayQuery and not light.isValid()
        {
            let desc = ComputePipelineDesc{shaders: traceShaders(true, diffuse, lights: true, factors: factors, glass: glass, unlit: unlit, emitterFactors: emitters), pushConstantBytes: cast(u32, #sizeof(Shading.ProbeTracePush))}
            if interactive
            {
                deref light = interactive.adoptCompute(desc)
            }
            else
            {
                // A streamed scene goes on tracing while a worker builds the pass.
                var ready = true
                if device is VulkanDevice as vulkan where deferHardware and Swag.workerCount()
                {
                    ready = vulkan.preparedComputeReady(desc)
                }

                if ready
                {
                    deref light = try device.createComputePipeline(desc)
                }
            }
        }

        .defersLight = .traceRayQuery and light.isValid()

        // The probes restart their irradiance blend at an edit, including a batch of streamed
        // geometry changes. Camera movement and the noise of a ray batch cannot restart it.
        let lights = Swag.makeSlice(cast([*] const u8, cast(*const void, scene.punctual.toSlice().buffer)), scene.punctual.count * #sizeof(TracedLight))
        let worldToEnvironment = Swag.makeSlice(cast([*] const u8, ref scene.frame.environmentRotation), #sizeof(Matrix4x4))

        // Descriptor slots change when another view binds its own sky.
        // The device may recycle a discarded panorama's texture slot.
        let cube          = scene.environmentShown ? scene.environmentShown.contentKey : 0_u64
        let sky: [2] u64  = [cube, cast(u64, cast #bit (u32, scene.frame.environment.x))]
        let environment   = Swag.makeSlice(cast([*] const u8, ref sky), #sizeof(sky))
        let placement     = scene.probePlacementHash()
        let geometry      = Swag.makeSlice(cast([*] const u8, ref scene.revision), #sizeof(u64))
        if not .lightingKnown or placement != .placementHash
        {
            .placementHash  = placement
            .placementFrame = .volume.frame
        }

        .settleGeometry(scene.revision)
        .constants.schedule[1] = .placementFrame
        .constants.schedule[2] = cast(u32, directMesh or scene.frame.counts[0] == 0)
        .constants.schedule[3] = cast(u32, scene.hasDiffuseSheets and scene.frame.counts[0] != 0)
        let hash  = Hash.xxHash64(geometry, Hash.xxHash64(environment, Hash.xxHash64(worldToEnvironment, Hash.xxHash64(lights, cast(u64, directMesh)))))
        let since = .volume.frame - Math.min(.lightingFrame, .volume.frame)
        if .lightingKnown and hash != .lightingHash
        {
            // Edits a few frames apart are one animation of the lighting.
            .lightingMoving = since <= LightingAnimationGap
            .lightingFrame  = .volume.frame
        }
        else if since > LightingAnimationGap
        {
            .lightingMoving = false
        }

        .lightingHash        = hash
        .lightingKnown       = true
        .constants.params[3] = cast #bit (f32, .lightingFrame)
        return true
    }

    // Adds the passes of the update of the frame to `graph` and their recorders to `recorders`.
    // The trace uses `top` when present, or the scene's BVH.
    mtd declare(graph: *RenderGraph, recorders: *Array!{IRenderPass}, scene: Shading.TraceScene, top: GraphResource, asyncUpdate: bool, viewTextures: [..] const GraphResource = [])->ProbeResources
        where recorders keeps me
        where ends graph
        where ends recorders
    {
        var result: #returntype
        result.irradiance = graph.importTexture("probe irradiance", .irradiance, .ShaderRead)
        result.visibility = graph.importTexture("probe distances", .visibility, .ShaderRead)
        result.data       = graph.importBuffer("probe data", .data)
        result.rays       = graph.importBuffer("probe rays", .rays)
        result.schedule   = graph.importBuffer("probe schedule", .schedule)
        if .defersLight
        {
            result.hits = graph.importBuffer("probe hits", .hits)
        }

        if asyncUpdate
        {
            result.constants = graph.importBuffer("probe constants", .constantBuffer)
        }

        if .cache.buffer.isValid()
        {
            result.cache = graph.importBuffer("probe radiance cache", .cache.buffer)
        }

        .scene   = scene
        .updated = true
        let queue = asyncUpdate ? QueueKind.Compute : .Graphics
        if asyncUpdate
        {
            // This signal also makes the bindless ray data visible to compute. Submit the probe
            // dispatches here so they can run while graphics culls and draws the G-buffer.
            .handoff(graph, recorders, result, top, "probe compute handoff", viewTextures)
        }

        .declareTrace(graph, recorders, result, top, queue, viewTextures)
        .declareBlend(graph, recorders, result, queue)
        return result
    }

    private mtd declareTrace(graph: *RenderGraph, recorders: *Array!{IRenderPass}, probes: ProbeResources, top: GraphResource, queue: QueueKind, viewTextures: [..] const GraphResource)
    {
        let scheduled = graph.addPass("probe schedule", .Compute, queue)
        readConstants(graph, scheduled, probes)
        graph.write(scheduled, probes.data)
        graph.write(scheduled, probes.schedule)
        if probes.hits.isValid()
        {
            graph.write(scheduled, probes.hits)
        }

        recorders.add(ref .passes[cast(u32, ProbeStage.Schedule)])

        let traced = graph.addPass(.traceRayQuery ? "probe trace (hardware)" : "probe trace", .Compute, queue)
        readViewTextures(graph, traced, viewTextures)
        graph.read(traced, probes.irradiance)
        graph.read(traced, probes.visibility)
        graph.write(traced, probes.data)
        readUpdateInputs(graph, traced, probes)
        if .traceRayQuery and top.isValid()
        {
            graph.read(traced, top)
        }

        if probes.cache.isValid()
        {
            graph.read(traced, probes.cache)
        }

        graph.write(traced, probes.rays)
        if probes.hits.isValid()
        {
            graph.write(traced, probes.hits)
        }

        recorders.add(ref .passes[cast(u32, ProbeStage.Trace)])
        if probes.hits.isValid()
        {
            let lit = graph.addPass("probe light (hardware)", .Compute, queue)
            readViewTextures(graph, lit, viewTextures)
            readUpdateInputs(graph, lit, probes)
            graph.read(lit, probes.irradiance)
            graph.read(lit, probes.visibility)
            graph.read(lit, probes.data)
            graph.read(lit, probes.hits)
            graph.use(lit, probes.hits, .IndirectArgument)
            if top.isValid()
            {
                graph.read(lit, top)
            }

            graph.write(lit, probes.rays)
            recorders.add(ref .passes[cast(u32, ProbeStage.Light)])
        }

        if probes.cache.isValid()
        {
            let cached = graph.addPass("probe radiance cache", .Compute, queue)
            readConstants(graph, cached, probes)
            if .rayTintOffset != 0
            {
                graph.write(cached, probes.rays)
            }
            else
            {
                graph.read(cached, probes.rays)
            }
            graph.read(cached, probes.data)
            graph.read(cached, probes.schedule)
            graph.write(cached, probes.cache)
            recorders.add(ref .passes[cast(u32, ProbeStage.Cache)])
        }
    }

    private func readConstants(graph: *RenderGraph, pass: GraphPass, probes: ProbeResources)
    {
        if probes.constants.isValid()
        {
            graph.read(pass, probes.constants)
        }
    }

    // The indirect update passes both read the schedule and dispatch through it.
    private func readUpdateInputs(graph: *RenderGraph, pass: GraphPass, probes: ProbeResources)
    {
        readConstants(graph, pass, probes)
        graph.read(pass, probes.schedule)
        graph.use(pass, probes.schedule, .IndirectArgument)
    }

    private mtd declareBlend(graph: *RenderGraph, recorders: *Array!{IRenderPass}, probes: ProbeResources, blendQueue: QueueKind)
    {
        let relocate = graph.addPass("probe relocation", .Compute, blendQueue)
        graph.read(relocate, probes.rays)
        readUpdateInputs(graph, relocate, probes)
        graph.write(relocate, probes.data)
        recorders.add(ref .passes[cast(u32, ProbeStage.Relocate)])

        // The irradiance blend also records in the data how far each update lay beyond its noise.
        let irradiance = graph.addPass("probe irradiance", .Compute, blendQueue)
        graph.read(irradiance, probes.rays)
        readUpdateInputs(graph, irradiance, probes)
        graph.write(irradiance, probes.data)
        graph.write(irradiance, probes.irradiance)
        recorders.add(ref .passes[cast(u32, ProbeStage.Irradiance)])

        let visibility = graph.addPass("probe distances", .Compute, blendQueue)
        graph.read(visibility, probes.rays)
        graph.read(visibility, probes.data)
        readUpdateInputs(graph, visibility, probes)
        graph.write(visibility, probes.visibility)
        recorders.add(ref .passes[cast(u32, ProbeStage.Visibility)])
    }

    // Return the volume before shading reads it and the inputs before the next graphics upload.
    mtd finishAsyncUpdate(graph: *RenderGraph, recorders: *Array!{IRenderPass}, probes: ProbeResources, top: GraphResource, viewTextures: [..] const GraphResource)
        where recorders keeps me
        where ends graph
        where ends recorders
    {
        if not probes.constants.isValid()
        {
            return
        }

        .handoff(graph, recorders, probes, top, "probe graphics handoff", viewTextures)
    }

    private mtd handoff(graph: *RenderGraph, recorders: *Array!{IRenderPass}, probes: ProbeResources, top: GraphResource, name: string, viewTextures: [..] const GraphResource)
    {
        let handoff   = graph.addPass(name, .Barriers)
        let tracedTop = .traceRayQuery ? top : GraphResource{}
        for resource in [probes.constants, probes.rays, probes.schedule, probes.irradiance, probes.visibility,
                         probes.data, probes.cache, probes.hits, tracedTop] where resource.isValid()
        {
            graph.use(handoff, resource, .ImportState)
        }

        // View attachments stay sampled across the ownership transfer, like the trace reads them.
        readViewTextures(graph, handoff, viewTextures)

        recorders.add(ref .graphicsHandoff)
    }

    // Returns the resources of the volume in `graph` for a frame that does not update it.
    mtd declareRead(graph: *RenderGraph)->ProbeResources
        where ends graph
    {
        var result: #returntype
        result.irradiance = graph.importTexture("probe irradiance", .irradiance, .ShaderRead)
        result.visibility = graph.importTexture("probe distances", .visibility, .ShaderRead)
        result.data       = graph.importBuffer("probe data", .data)
        if .cache.buffer.isValid()
        {
            result.cache = graph.importBuffer("probe radiance cache", .cache.buffer)
        }

        return result
    }

    // Returns the index of the volume constants in the buffer table, zero when shading does not
    // read the probes.
    mtd const probeVolumeIndex()->u32 => .active ? .constantEntry.index : 0

    // Returns the index of the probe data in the buffer table, zero when shading does not read
    // the probes.
    mtd const probeDataIndex()->u32 => .active ? .dataEntry.index : 0

    // Returns the frames since the lighting was edited: a light, the environment, the traced
    // geometry or the intensity of the probes' light. Before any edit, the frames since the
    // layout was set. An animation edits the lighting every few frames: the frames it lasts
    // return `Swag.U32.Max`, for a history shortened at each of them would never settle.
    mtd const lightingAge()->u32
    {
        return .lightingMoving ? Swag.U32.Max : .volume.frame - Math.min(.lightingFrame, .volume.frame)
    }
}
