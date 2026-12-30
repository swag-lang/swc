#global internal

using Core, Core.Math, Core.Math.Geometry

#assert(#sizeof(Shading.FogShape) == FogVolumeTexels * #sizeof(Vector4))
#assert((Shading.FogSceneBins & (0xFFFF | Shading.FogParticleTwoSamples | Shading.FogAuthoredInscattering)) == 0)

// The compute pipelines of the fog, by their place in [[ScreenSpaceLighting.fogPipelines]].
const FogVariantCount            = 8
const FogTilePipeline            = 0
const FogInjectPipeline          = 1
const FogIntegratePipeline       = 2
const FogReachPipeline           = 3
const FogCachedInjectPipeline    = 4
const FogCachedIntegratePipeline = 5
const FogMarkPipeline            = 6
const FogCachedMarkPipeline      = 7

// Returns whether the pipeline of variant `variant` serves the path whose columns share one
// dilation of their depths, at the slice budget of [[FogSharedReachSlices]].
func fogSharesReach(variant: u64)->bool => variant == FogReachPipeline or
                                           variant == FogCachedInjectPipeline or
                                           variant == FogCachedIntegratePipeline or
                                           variant == FogCachedMarkPipeline

// The stages of the pipelines, in the order of the constants above.
const FogSwag: [FogVariantCount] StageSource = #run [fogColumnShader("measureColumns"), fogCellShader(false, false), fogColumnShader("integrateColumns", [0]),
                                                     fogColumnShader("dilateColumns"), fogCellShader(true, false), fogColumnShader("integrateColumns", [1]),
                                                     fogCellShader(false, true), fogCellShader(true, true)]

private func fogColumnShader(entry: string, arguments: [..] const u64 = [])->StageSource
{
    return stageOf(entry, [SwagCommon, SwagScreenSpace, SwagFog], arguments)
}

private func fogCellShader(isDilated, onlyMarks: bool)->StageSource
{
    let files = [SwagCommon, SwagScreenSpace, SwagProbes, SwagLightShadows, SwagFog, SwagFogTail, swagFile("foglight.swg", #include("shaders/foglight.swg"))]
    return stageOf("lightCells", files, [isDilated ? 1_u64 : 0, onlyMarks ? 1_u64 : 0])
}

// Returns the stage of a compute variant of the fog.
func fogShaders(variant: u64)->ShaderSources => {compute: FogSwag[variant], name: "volumetricfog.comp"}

const SwagFog = #run swagFile("fog.swg", #include("shaders/fog.swg"))

// The stage that composes the fog over the scene.
const FogComposeSwag = #run stageOf("composeFog", [SwagCommon, SwagScreenSpace, SwagLightShadows, SwagFog, SwagFogTail, swagFile("fogcompose.swg", #include("shaders/fogcompose.swg"))])

// A separate 2D dilation pays off at the 128-slice budget, where every column reuses it most.
const FogSharedReachSlices = 128_u32

// The fog textures for one view: two histories, the integrated volume, column depth and
// its optional dilation. Reserve R32F extinction for virtual shadow marking even when
// this frame does not use it, so that a change in lighting does not resize the history.
struct FogGridLayout
{
    tile, columns, rows, slices: u32
}

impl FogGridLayout
{
    private func of(width, height, tile, slices: u32)->FogGridLayout
    {
        return {tile, 1 + (Math.max(width, 1) - 1) / tile, 1 + (Math.max(height, 1) - 1) / tile, slices}
    }

    private mtd const count()->u64 => cast(u64, .columns) * .rows

    // Keeps the requested depth resolution and coarsens the whole screen by the same tile
    // size. A constrained view restores finer tiles once it has room below the limit.
    func fit(width, height: u32, settings: VolumetricFogSettings, previousTile: u32)->FogGridLayout
    {
        let preferred = Math.clamp(settings.tileSize, 4_u32, 32_u32)
        let slices    = Math.clamp(settings.slices, 16_u32, 128_u32)
        let stride    = 28_u64 * slices + (slices >= FogSharedReachSlices ? 8 : 4)
        var limit     = Math.max(settings.gridMemoryBudget / stride, 1_u64)
        if previousTile > preferred
        {
            let previous = of(width, height, previousTile, slices).count()
            if previous <= limit
            {
                limit = Math.max(previous, limit - limit / 10)
            }
        }

        let requested = of(width, height, preferred, slices)
        if requested.count() <= limit
        {
            return requested
        }

        var first = preferred + 1
        var last  = Math.max(Math.max(width, height), first)
        while first < last
        {
            let middle = first + (last - first) / 2
            if of(width, height, middle, slices).count() <= limit
            {
                last = middle
            }
            else
            {
                first = middle + 1
            }
        }

        return of(width, height, first, slices)
    }
}

// Texels of one fog volume in the fog volume data: the three columns of its transform from world
// space to its own, then its density, edge and shape.
const FogVolumeTexels = 4_u32

// Keep small shape lists on their direct shader path.
const FogBinMinVolumes = 4_u32

// Longest time between two frames that the wind moves the medium by, so that a hitch does not
// make it jump.
const FogMaxFrameTime = 0.1_f32

// Least far depth of the volume, as a multiple of the depth of the near plane.
const FogLeastRange = 1.001_f32

// A world slot breaks equal-distance ties without rounding its u32 index through a float.
struct FogVolumeCandidate
{
    distance: f32
    slot:     u32
}

// The selected optical data from one frame of a view.
struct FogVolumeSnapshot
{
    slot:    u32
    toLocal: Matrix4x4
    optics:  Vector4
}

private impl FogVolumeSnapshot
{
    mtd const appearsIn(snapshots: [..] const FogVolumeSnapshot)->bool
    {
        for ref snapshot in snapshots where snapshot.slot == .slot
        {
            return Memory.compare(ref .toLocal, ref snapshot.toLocal, #sizeof(Matrix4x4)) == 0 and
                   Memory.compare(ref .optics, ref snapshot.optics, #sizeof(Vector4)) == 0
        }

        return false
    }
}

// Higher priority means farther away, then a later world slot.
private func farthestFogFirst(a, b: *const FogVolumeCandidate)->s32
{
    return a.distance > b.distance ? -1 : a.distance < b.distance ? 1 : b.slot <=> a.slot
}

// The light the volumetric fog scatters.
struct FogLighting
{
    lights:        bool              // Whether the medium scatters the lights of the light grid.
    lightData:     u32               // Entry of the light data of the light grid.
    atlas:         GraphResource     // Shadow atlas of the lights, read after the shadow passes draw it; invalid for none.
    atlasEntry:    u32               // Its entry in the texture table.
    virtualPool:   GraphResource     // Pool of the virtual shadow maps, read after the pages are drawn; invalid for none.
    virtualMarks:  GraphResource     // Marks of the frame's virtual shadow maps, where the cells mark the pages they read; invalid when the frame does not mark.
    towardLight:   Vector3           // Unit direction toward a light the light data does not list, such as the headlight.
    lightRadiance: Vector3           // Its illuminance, zero for none.
    sky:           maybe *const Environment     // Environment whose average radiance lights the medium from every side; null for none.
    exposure:      f32 = 1           // Exposure scale the scene color is stored with.
}

private func fogRadiance(color: Vector3)->Vector3
{
    if not color.isFinite()
    {
        return {}
    }

    return {Math.clamp(color.x, 0, 65504), Math.clamp(color.y, 0, 65504), Math.clamp(color.z, 0, 65504)}
}

// What the volumetric fog of a frame declared before the injection of its cells
// ([[ScreenSpaceLighting.declareFogColumns]]): the depths of its columns, its history and the
// constants of its injection, which its pages of the virtual shadow maps may be marked with
// before their allocation.
struct FogFrame
{
    declared:    bool     // Whether the frame declared them, and not yet its injection.
    marked:      bool     // Whether a pass marked the pages its cells read.
    sharesReach: bool
    columns:     u32
    rows:        u32
    slices:      u32
    far:         f32
    reach:       GraphResource     // The depths of the columns, dilated when the columns share them.
    density:     GraphResource     // Extinction computed while marking virtual pages.
    current:     GraphResource     // The cells of the frame, then those of the frame before.
    previous:    GraphResource
    valid:       bool     // Whether the history holds the frame before.
    medium:      Vector4
    extra:       Vector3
    entry:       u32     // Entry of the sky's irradiance, zero for none.
    ambient:     f32
    albedo:      f32
    flags:       u32
    inject:      Shading.FogLightPush
}

// The integrated volumetric fog of a frame, as transparent surfaces read it.
struct IntegratedFog
{
    volume: GraphResource     // The integrated volume; invalid without fog.
    words:  Shading.U32x4     // [[Shading.FrameConstants.fogVolume]], without the volume's entry, which the pass records.
    view:   Vector4           // [[Shading.FrameConstants.fogView]].
}

impl IntegratedFog
{
    // Returns whether the frame has fog.
    mtd const isValid()->bool => .volume.isValid()
}

// Blends the integrated volumetric fog over the opaque scene color, a full-screen draw.
struct FogComposePass
{
    pipeline:  PipelineHandle
    constants: Shading.FogComposePush
    fog:       GraphResource     // The integrated volume.
    gbuffer:   GraphResource     // The G-buffer, whose depth places each pixel in the volume.
    target:    GraphResource     // The scene color.
}

impl IRenderPass for FogComposePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        constants.fog   = graph.textureDescriptor(.fog).index
        constants.depth = graph.depthDescriptor(.gbuffer).index
        commands.resumePass(graph.target(.target))
        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.draw(3)
        commands.endPass()
    }
}

impl ScreenSpaceLighting
{
    // Declares the volumetric fog of a frame of `width` by `height` scene pixels: the farthest
    // visible depth of each cell column, the lit cells of the frustum volume in front of it,
    // blended with their reprojected history, their front-to-back integration, and its blend
    // over the opaque scene in `sceneColor`, seen through `camera`. Returns the integrated volume,
    // which transparent surfaces read at their own depth, invalid when the fog is off or the world holds
    // no medium for it ([[Prism.VolumetricFogSettings.hasMedium]]).
    mtd declareVolumetricFog(device: IDevice, graph: *RenderGraph, camera: *const CameraFrame, sceneColor: GraphResource, gbuffer: GraphResource, settings: VolumetricFogSettings, lighting: FogLighting, world: *const RenderWorld, historyValid: bool, recorders: *Array!{IRenderPass}, particles: [..] const ParticleVolume = [])->IntegratedFog fail
        where recorders keeps me
        where ends .fogVolumeTexels
        where ends graph
        where ends recorders
    {
        if not .fogFrame.declared and not try .declareFogColumns(device, graph, camera, gbuffer, settings, lighting, world, historyValid, recorders, particles)
        {
            return {}
        }

        let fog = ref .fogFrame
        fog.declared = false
        let width       = camera.width
        let height      = camera.height
        let columns     = fog.columns
        let rows        = fog.rows
        let slices      = fog.slices
        let far         = fog.far
        let sharesReach = fog.sharesReach
        let reach       = fog.reach
        let history     = {current: fog.current, previous: fog.previous}
        let valid       = fog.valid
        let medium      = fog.medium
        let extra       = fog.extra
        let entry       = fog.entry
        let ambient     = fog.ambient
        let albedo      = fog.albedo
        let flags       = fog.flags
        var inject      = fog.inject
        if fog.marked
        {
            inject.flags |= Shading.FogPagesMarked
        }

        let injectPipeline = .fogPipelines[sharesReach ? FogCachedInjectPipeline : FogInjectPipeline]
        .fogDispatches[2]         = ScreenDispatch.of(injectPipeline, inject, columns, rows)
        .fogDispatches[2].groupsZ = slices
        .fogDispatches[2].bind(#offsetof(Shading.FogLightPush.depth), gbuffer, .Depth)
        .fogDispatches[2].bind(#offsetof(Shading.FogLightPush.destination), history.current, .Storage)
        .fogDispatches[2].bind(#offsetof(Shading.FogLightPush.reach), reach, .Texture)
        if valid
        {
            .fogDispatches[2].bind(#offsetof(Shading.FogLightPush.history), history.previous, .Texture)
        }

        let injecting = graph.addPass("volumetric fog", .Compute)
        if fog.marked and (inject.flags & Shading.FogMediumBins) == 0
        {
            .fogDispatches[2].bind(#offsetof(Shading.FogLightPush.volumes), fog.density, .Texture)
            graph.read(injecting, fog.density)
        }

        graph.read(injecting, gbuffer)
        graph.use(injecting, gbuffer, .DepthRead)
        graph.read(injecting, reach)
        if flags & Shading.FogLightShadows
        {
            graph.read(injecting, lighting.atlas)
        }

        if flags & Shading.FogVirtualShadows
        {
            graph.read(injecting, lighting.virtualPool)
            if lighting.virtualMarks.isValid() and not fog.marked
            {
                graph.write(injecting, lighting.virtualMarks)
            }
        }

        if valid
        {
            graph.read(injecting, history.previous)
        }

        if inject.probes
        {
            graph.read(injecting, .probes.resources.irradiance)
            graph.read(injecting, .probes.resources.visibility)
            graph.read(injecting, .probes.resources.data)
        }

        graph.write(injecting, history.current)
        recorders.add(ref .fogDispatches[2])

        let volume            = TextureDesc{width: columns, height: rows, depth: slices, dimension: .Texture3D, format: .Rgba16Float, mipmaps: false, storage: true}
        let integrated        = graph.createTexture("volumetric fog integration", volume)
        let integration       = Shading.FogIntegratePush{view: .viewDescriptor.index, slices: slices, size: [columns, rows], far: far}
        let integratePipeline = .fogPipelines[sharesReach ? FogCachedIntegratePipeline : FogIntegratePipeline]
        .fogDispatches[3] = ScreenDispatch.of(integratePipeline, integration, columns, rows)
        .fogDispatches[3].bind(#offsetof(Shading.FogIntegratePush.source), history.current, .Texture)
        .fogDispatches[3].bind(#offsetof(Shading.FogIntegratePush.destination), integrated, .Storage)
        .fogDispatches[3].bind(#offsetof(Shading.FogIntegratePush.reach), reach, .Texture)

        let integrating = graph.addPass("volumetric fog integration", .Compute)
        graph.read(integrating, history.current)
        graph.read(integrating, reach)
        graph.write(integrating, integrated)
        recorders.add(ref .fogDispatches[3])

        .fogCompose = {pipeline: .fogComposePipeline, fog: integrated, gbuffer: gbuffer, target: sceneColor,
                       constants: {view: .viewDescriptor.index, slices: slices, size: [width, height], far: far, exposure: lighting.exposure,
                                   medium: vectorOf(medium),
                                   extra: [lighting.towardLight.x, lighting.towardLight.y, lighting.towardLight.z, Math.max(settings.horizon, 0)],
                                   extraRadiance: [extra.x, extra.y, extra.z, 0],
                                   ambient: [cast #bit (f32, entry), ambient, albedo, 0],
                                   lights: [lighting.lightData, 0, flags, 0]}}
        if settings.inscattering.enabled
        {
            let authored    = settings.inscattering
            let color       = fogRadiance(authored.color)
            let directional = fogRadiance(authored.directionalColor)
            let exponent    = authored.directionalExponent
            let start       = authored.directionalStartDistance
            .fogCompose.constants.ambient       = [color.x, color.y, color.z, Math.isFinite(start) ? Math.max(start, 0) : 0]
            .fogCompose.constants.extraRadiance = [directional.x, directional.y, directional.z, Math.isFinite(exponent) ? Math.clamp(exponent, 0.001, 128) : 4]
        }

        let composing = graph.addPass("volumetric fog composite")
        graph.read(composing, integrated)
        graph.read(composing, gbuffer)
        graph.use(composing, gbuffer, .DepthRead)
        graph.read(composing, sceneColor)
        graph.write(composing, sceneColor)
        recorders.add(ref .fogCompose)

        // Match the near plane used for volume bins and by the fog shaders.
        let view = camera.view.m
        let near = camera.nearPlane
        .fogBounds = {near, far}
        return {volume: integrated, words: [0, .linear.index, slices, cast #bit (u32, far)],
                view: {-view[0, 2], -view[1, 2], -view[2, 2], near}}
    }

    // Declares the pass that marks the pages of the virtual shadow maps the cells of the fog of the
    // frame will read into `marks`, the marks of the frame whose buffer table entry is `marksEntry`,
    // before their allocation, once [[ScreenSpaceLighting.declareFogColumns]] declared the depths
    // of its columns: the same cells at the same points as its injection, which then marks none.
    // Declares nothing when the cells read no page or the pipeline that marks them is still pending.
    mtd declareFogMarks(graph: *RenderGraph, gbuffer, marks: GraphResource, marksEntry: u32, recorders: *Array!{IRenderPass})
        where recorders keeps me
        where ends graph
        where ends recorders
    {
        let fog      = ref .fogFrame
        let pipeline = .fogPipelines[fog.sharesReach ? FogCachedMarkPipeline : FogMarkPipeline]
        if not fog.declared or (fog.flags & Shading.FogVirtualShadows) == 0 or not pipeline.isValid()
        {
            return
        }

        var constants = fog.inject
        constants.destination     = marksEntry
        .fogDispatches[4]         = ScreenDispatch.of(pipeline, constants, fog.columns, fog.rows)
        .fogDispatches[4].groupsZ = fog.slices
        .fogDispatches[4].bind(#offsetof(Shading.FogLightPush.depth), gbuffer, .Depth)
        .fogDispatches[4].bind(#offsetof(Shading.FogLightPush.reach), fog.reach, .Texture)

        let marking = graph.addPass("volumetric fog page marks", .Compute)
        if (constants.flags & Shading.FogMediumBins) == 0
        {
            // Reuse static extinction when the lighting pass does not need the
            // particles or the edit masks in the volume buffer.
            fog.density = graph.createTexture("fog extinction", {width: fog.columns, height: fog.rows, depth: fog.slices,
                                                                 dimension: .Texture3D, format: .R32Float, mipmaps: false, storage: true})
            .fogDispatches[4].bind(#offsetof(Shading.FogLightPush.history), fog.density, .Storage)
            graph.write(marking, fog.density)
        }
        graph.read(marking, gbuffer)
        graph.use(marking, gbuffer, .DepthRead)
        graph.read(marking, fog.reach)
        graph.read(marking, marks)
        graph.write(marking, marks)
        recorders.add(ref .fogDispatches[4])
        fog.marked = true
    }

    // Declares the first passes of the volumetric fog of a frame, as [[declareVolumetricFog]]
    // describes them: the farthest visible depth of each cell column, and their dilation, then
    // keeps what its injection needs ([[FogFrame]]). Returns false, declaring nothing, when the
    // fog is off or the world holds no medium for it.
    mtd declareFogColumns(device: IDevice, graph: *RenderGraph, camera: *const CameraFrame, gbuffer: GraphResource, settings: VolumetricFogSettings, lighting: FogLighting, world: *const RenderWorld, historyValid: bool, recorders: *Array!{IRenderPass}, particles: [..] const ParticleVolume = [])->bool fail
        where recorders keeps me
        where ends .fogVolumeTexels
        where ends graph
        where ends recorders
    {
        .fogFrame = {}
        let hasCandidates = settings.particleLimit > 0 and particles.count > 0
        let hasSceneFog = settings.hasMedium(world.fogVolumeCount())
        if not settings.enabled or (not hasSceneFog and not hasCandidates) or
           not gbuffer.isValid() or not camera.fogGrid.tile or
           not .fogComposePipeline.isValid()
        {
            .fogClock.reset()
            .previousParticleFog.clear()
            .previousFogVolumes.clear()
            return false
        }

        let width  = camera.width
        let height = camera.height

        let columns = camera.fogGrid.columns
        let rows    = camera.fogGrid.rows
        let slices  = camera.fogGrid.slices

        // A volume that ends at or before the near plane keeps a thin range past it, so that the
        // slices stay finite and the medium beyond starts there.
        let nearPlane = camera.nearPlane
        let far       = Math.max(Math.max(settings.maxDistance, 0.01), nearPlane * FogLeastRange)
        let volume    = TextureDesc{width: columns, height: rows, depth: slices, dimension: .Texture3D,
                                     format: .Rgba16Float, mipmaps: false, storage: true}

        let grid = FogVolumeGrid{columns, rows, slices, nearPlane, far}
        let volumes = try .uploadFogVolumes(device, world, camera, grid, particles, settings.particleLimit)
        if not hasSceneFog and not volumes.particles
        {
            .fogClock.reset()
            .previousParticleFog.clear()
            .previousFogVolumes.clear()
            return false
        }

        // The wind carries the noise by the time since the previous fogged frame.
        var elapsed = .fogClock.isRunning() ? Math.min(cast(f32, .fogClock.elapsedMicroseconds()) / 1_000_000, FogMaxFrameTime) : 0
        if .fogSeconds >= 0 and .fogClock.isRunning()
        {
            elapsed = .fogSeconds
        }

        .fogClock.restart()
        .fogDrift += settings.wind * elapsed

        // Light scattered rather than absorbed: the albedo's share of the extinction.
        let albedo   = Math.clamp(settings.albedo, 0, 1)
        let authored = settings.inscattering.enabled
        let extra    = lighting.lightRadiance * albedo
        var ambient: f32
        var entry:   u32
        if let sky = lighting.sky where not authored
        {
            ambient = albedo * Math.max(settings.ambient, 0) * sky.intensity
            if ambient > 0
            {
                entry = try .fogIrradianceIndex(device, sky.irradiance)
            }
        }

        var flags = authored ? Shading.FogAuthoredInscattering : 0_u32
        if lighting.lights
        {
            flags |= Shading.FogLightData
            if lighting.atlas.isValid()
            {
                flags |= Shading.FogLightShadows
                if settings.localShadows
                {
                    flags |= Shading.FogLocalShadows
                }
            }

            if not authored and lighting.virtualPool.isValid()
            {
                flags |= Shading.FogVirtualShadows
            }
        }

        let localLights = Math.min(settings.localLights, 32_u32)
        let noise       = Math.clamp(settings.noiseStrength, 0, 1)

        // The farthest visible depth of each column, which bounds the cells worth lighting.
        let depths     = graph.createTexture("volumetric fog column depth", {width: columns, height: rows, format: .R32Float, mipmaps: false, storage: true})
        let tileDepths = Shading.FogColumnPush{view: .viewDescriptor.index, columns: [columns, rows], size: [width, height], far: far}
        .fogDispatches[0] = ScreenDispatch.of(.fogPipelines[FogTilePipeline], tileDepths, columns * 8, rows * 8)
        .fogDispatches[0].bind(#offsetof(Shading.FogColumnPush.depth), gbuffer, .Depth)
        .fogDispatches[0].bind(#offsetof(Shading.FogColumnPush.destination), depths, .Storage)

        let measuring = graph.addPass("volumetric fog column depth", .Compute)
        graph.read(measuring, gbuffer)
        graph.use(measuring, gbuffer, .DepthRead)
        graph.write(measuring, depths)
        recorders.add(ref .fogDispatches[0])

        let sharesReach = slices >= FogSharedReachSlices
        var reach       = depths
        if sharesReach
        {
            // The edge of a visible column filters its neighbours. Dilate the depths once for all slices.
            reach = graph.createTexture("volumetric fog column reach", {width: columns, height: rows, format: .R32Float, mipmaps: false, storage: true})
            let reachConstants = Shading.FogReachPush{size: [columns, rows]}
            .fogDispatches[1] = ScreenDispatch.of(.fogPipelines[FogReachPipeline], reachConstants, columns, rows)
            .fogDispatches[1].bind(#offsetof(Shading.FogReachPush.source), depths, .Texture)
            .fogDispatches[1].bind(#offsetof(Shading.FogReachPush.destination), reach, .Storage)
            let extending = graph.addPass("volumetric fog column reach", .Compute)
            graph.read(extending, depths)
            graph.write(extending, reach)
            recorders.add(ref .fogDispatches[1])
        }

        let history = graph.createHistory("volumetric fog", volume)
        let valid   = historyValid and
                      .fogBounds.x > 0 and
                      .fogBounds.y > .fogBounds.x and
                      graph.isHistoryValid(history.previous)
        let lightElapsed = elapsed > 0 ? elapsed : 1.0_f32 / 60
        let localShadows = Shading.FogLightShadows | Shading.FogLocalShadows
        let shadowed     = (flags & localShadows) == localShadows
        let shadowDepth  = shadowed ? world.depthRevision : 0
        .fogLightResponse = valid ? Math.max(0, .fogLightResponse - lightElapsed) : 0
        if valid and world.lightingRevision != .fogLightRevision
        {
            .fogLightResponse = 0.15
        }

        // A geometry edit can affect any shadow map. Require local shadow evidence in the shader.
        .fogShadowResponse = valid and shadowed ? Math.max(0, .fogShadowResponse - lightElapsed) : 0
        if valid and shadowed and shadowDepth != .fogShadowDepth
        {
            .fogShadowResponse = 0.15
        }

        .fogLightRevision  = world.lightingRevision
        .fogShadowDepth    = shadowDepth
        let shadowRejection = .fogLightResponse <= 0 and .fogShadowResponse > 0
        let lightRejection = .fogLightResponse > 0 or shadowRejection ? cast(u32, Math.round(255 * (1 - Math.pow(0.55_f32, 60 * lightElapsed)))) : 0_u32
        let medium = Vector4{Math.max(settings.density, 0), settings.baseHeight,
                             Math.max(settings.heightFalloff, 0), Math.clamp(settings.anisotropy, -0.95, 0.95)}
        let inject = Shading.FogLightPush{view: .viewDescriptor.index,
                                          size: columns | (rows << 16),
                                          probes: authored ? 0 : .probes.volume,
                                          slices: slices | (volumes.scenes << 16) | (volumes.particles << 24),
                                          volumes: volumes.scenes or volumes.bins ? .fogVolumeEntry.index : 0,
                                          medium: vectorOf(medium),
                                          toward: [lighting.towardLight.x, lighting.towardLight.y, lighting.towardLight.z],
                                          far: far,
                                          illuminance: [extra.x, extra.y, extra.z],
                                          noise: noise,
                                          irradiance: entry,
                                          skyShare: ambient,
                                          albedo: albedo,
                                          blend: Math.clamp(settings.temporalBlend, 0, 1),
                                          lights: lighting.lightData,
                                          atlas: lighting.atlasEntry,
                                          flags: flags |
                                          (valid ? Shading.FogHistory : 0) |
                                          (shadowRejection ? Shading.FogShadowRejection : 0) |
                                          (lightRejection << Shading.FogLightRejectionShift) |
                                          (volumes.bins ? Shading.FogMediumBins : 0) |
                                          (volumes.sceneBins ? Shading.FogSceneBins : 0) |
                                          (volumes.particles and settings.particleSelfShadows ? Shading.FogParticleShadows : 0) |
                                          (volumes.particles and settings.particleDepthSamples > 1 ? Shading.FogParticleTwoSamples : 0) |
                                          (localLights << 8),
                                          wind: [.fogDrift.x, .fogDrift.y, .fogDrift.z],
                                          probeShare: albedo * Math.max(settings.ambient, 0)}

        .fogFrame = {declared: true, sharesReach: sharesReach, columns: columns, rows: rows, slices: slices, far: far, reach: reach, current: history.current, previous: history.previous, valid: valid,
                     medium: medium, extra: extra, entry: entry, ambient: ambient, albedo: albedo, flags: flags, inject: inject}
        return true
    }

    // Uploads the fog volumes of `world` that reach the cells of `camera`, in view and up to `far` in
    // front of it, the nearest first, at most [[Prism.MaxFogVolumes]], and returns how many.
    private mtd uploadFogVolumes(device: IDevice, world: *const RenderWorld, camera: *const CameraFrame, grid: FogVolumeGrid,
                                 particles: [..] const ParticleVolume, limit: u32)->struct {scenes, particles: u32, bins, sceneBins: bool} fail
    {
        let far = grid.far
        let eye     = camera.view.inverted().transformPoint({0, 0, 0})
        let frustum = Frustum3.fromMatrix(camera.viewProjection)
        var sides   = [frustum.left, frustum.right, frustum.bottom, frustum.top, frustum.near]

        // Returns whether the bounding sphere of a volume reaches a cell.
        let reaches = func|ref sides, far|(view: *const Matrix4x4, center: Vector3, radius: f32)->bool
        {
            if -view.transformPoint(center).z - radius >= far
            {
                return false
            }

            for side in sides
            {
                if side.signedDistanceTo(center) + radius * 1.001 < 0
                {
                    return false
                }
            }

            return true
        }

        var nearest = PriorityQueue!{FogVolumeCandidate}.create(ref farthestFogFirst)
        for slot in world.fogVolumes.records.count where world.fogVolumes.records[slot].live
        {
            let record = ref world.fogVolumes.records[slot]
            if record.volume.density <= 0 or not reaches(ref camera.view, record.center, record.radius)
            {
                continue
            }

            let candidate = FogVolumeCandidate{(record.center - eye).length() - record.radius, cast(u32, slot)}
            if nearest.count == MaxFogVolumes
            {
                if farthestFogFirst(ref candidate, nearest.peekPtr()) <= 0
                {
                    continue
                }

                discard nearest.pop()
            }
            else if nearest.isEmpty()
            {
                nearest.reserve(Math.min(world.fogVolumes.liveCount, MaxFogVolumes))
            }

            nearest.push(candidate)
        }

        let count = cast(u32, nearest.count)
        var slots: [MaxFogVolumes] u32
        for index in count
        {
            slots[count - index - 1] = nearest.pop().slot
        }

        .fogVolumeTexels.clear()
        var snapshots: Array!{FogVolumeSnapshot}
        snapshots.reserve(count)
        for i in count
        {
            let record = ref world.fogVolumes.records[slots[i]]
            let m      = record.toLocal.m
            for column in 3
            {
                .fogVolumeTexels.add(Vector4{m[0, column], m[1, column], m[2, column], m[3, column]})
            }

            let optics = Vector4{record.volume.density, Math.clamp(record.volume.edge, 0, 1), cast(f32, record.volume.shape), 0}
            .fogVolumeTexels.add(optics)
            snapshots.add({slots[i], record.toLocal, optics})
        }

        // A shape can leave the grid or be displaced from the selected set without being
        // edited. Include that old footprint as well as added and moved shapes.
        var edits: Array!{Matrix4x4}
        if .fogClock.isRunning()
        {
            for ref snapshot in .previousFogVolumes where not snapshot.appearsIn(snapshots.toSlice())
            {
                edits.add(snapshot.toLocal)
            }

            for ref snapshot in snapshots where not snapshot.appearsIn(.previousFogVolumes.toSlice())
            {
                edits.add(snapshot.toLocal)
            }
        }

        let dynamic   = .appendFogMedia(camera, grid, particles, limit, edits.toSlice())
        let sceneBins = count >= FogBinMinVolumes and .appendFogVolumeMasks(world, camera, grid, slots[until count])
        let bytes     = .fogVolumeTexels.count * #sizeof(Vector4)
        if not bytes
        {
            return {0, 0, false, false}
        }

        if bytes > .fogVolumeCapacity
        {
            let least    = cast(u64, MaxFogVolumes) * FogVolumeTexels * #sizeof(Vector4)
            let capacity = Math.max(bytes, Math.max(least, .fogVolumeCapacity * 2))
            let buffer = try device.createBuffer(BufferDesc{size: capacity, usage: .Storage}, [])
            defer #fail device.destroyBuffer(buffer)
            let entry = try device.createBufferDescriptor(buffer, 0, capacity)
            device.destroyDescriptor(.fogVolumeEntry)
            device.destroyBuffer(.fogVolumeBuffer)
            .fogVolumeBuffer   = buffer
            .fogVolumeEntry    = entry
            .fogVolumeCapacity = capacity
        }

        try device.writeBuffer(.fogVolumeBuffer, 0, Swag.makeSlice(cast([*] const u8, .fogVolumeTexels.buffer), bytes))
        .previousFogVolumes = #move snapshots
        return {count, dynamic.count, dynamic.bins, sceneBins}
    }

    // Adds one mask per block, after any particle records and masks. Keep it only when the
    // average block can skip at least half the shapes.
    private mtd appendFogVolumeMasks(world: *const RenderWorld, camera: *const CameraFrame, grid: FogVolumeGrid, slots: [..] const u32)->bool
    {
        let first  = .fogVolumeTexels.count
        let blocks = grid.length()
        .fogVolumeTexels.resize(first + (blocks + 3) / 4)
        let masks = Swag.makeSlice(cast([*] u32, ref .fogVolumeTexels[first]), blocks)
        for slot, index in slots
        {
            if not grid.markShape(masks, camera, world.fogVolumes.records[slot].toLocal, 1_u32 << index)
            {
                .fogVolumeTexels.resize(first)
                return false
            }
        }

        var covered: u64
        for mask in masks
        {
            covered += Math.countOnes(mask)
        }

        if covered * 2 > blocks * slots.count
        {
            .fogVolumeTexels.resize(first)
            return false
        }

        return true
    }

    // Returns the table entry of the irradiance texture `texture`, made once for each texture.
    private mtd fogIrradianceIndex(device: IDevice, texture: TextureHandle)->u32 fail
    {
        if .fogIrradiance.id != texture.id or not .fogIrradianceEntry.isValid()
        {
            let descriptor = try device.createTextureDescriptor(texture)
            device.destroyDescriptor(.fogIrradianceEntry)
            .fogIrradiance      = texture
            .fogIrradianceEntry = descriptor
        }

        return .fogIrradianceEntry.index
    }

    // Forgets the descriptor of the irradiance texture `texture`, before the texture is released.
    mtd forgetFogIrradiance(device: IDevice, texture: TextureHandle)
    {
        if .fogIrradiance.id == texture.id
        {
            device.destroyDescriptor(.fogIrradianceEntry)
            .fogIrradiance      = {}
            .fogIrradianceEntry = {}
        }
    }
}
