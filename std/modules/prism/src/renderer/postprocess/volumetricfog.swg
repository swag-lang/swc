#global internal

using Core, Core.Math, Core.Math.Geometry

// Push constants of the column depth variant of `shaders/volumetricfog.comp`.
struct FogTileConstants
{
    view:        u32
    depth:       u32
    destination: u32
    padding:     u32
    columns:     [2] u32
    size:        [2] u32
    far:         f32
}

// Push constants of the column reach variant of `shaders/volumetricfog.comp`.
struct FogReachConstants
{
    source:      u32
    destination: u32
    size:        [2] u32
}

// Push constants of the injection variant of `shaders/volumetricfog.comp`.
struct FogInjectConstants
{
    view:          u32
    depth:         u32
    destination:   u32
    history:       u32
    size:          u32         // Cell columns across, then rows down from bit 16.
    probeVolume:   u32         // Constants of the probe volume, zero for none.
    slices:        u32         // Slices along each column, then the fog volumes from bit 16.
    volumes:       u32         // Entry of the fog volume data, zero for none.
    medium:        Vector4     // Density, base height, height falloff, anisotropy.
    extra:         Vector4     // Unit direction toward a light outside the light data, then the far depth of the volume.
    extraRadiance: Vector4     // Scattered share of that light's illuminance, zero for none, then the noise strength.
    ambient:       Vector4     // Irradiance texture entry as bits, scattered share of its average radiance, of the lights, temporal blend.
    lights:        [4] u32     // Light data entry, shadow atlas entry, flags then local lights per cell from bit 8, column reach entry.
    wind:          Vector4     // World-space offset of the density noise, then the scattered share of the probes' radiance.
}

// Push constants of the integration variant of `shaders/volumetricfog.comp`.
struct FogIntegrateConstants
{
    view:        u32
    source:      u32
    destination: u32
    slices:      u32
    size:        [2] u32
    far:         f32
    reach:       u32
}

// Push constants of the composite variant of `shaders/volumetricfog.comp`.
struct FogComposeConstants
{
    fog:           u32
    depth:         u32
    view:          u32
    slices:        u32
    size:          [2] u32
    far:           f32
    exposure:      f32
    medium:        Vector4     // Density, base height, height falloff, anisotropy.
    extra:         Vector4     // Unit direction toward a light outside the light data, then the horizon, zero for none.
    extraRadiance: Vector4     // Scattered share of that light's illuminance, zero for none.
    ambient:       Vector4     // Irradiance texture entry as bits, scattered share of its average radiance, of the lights.
    lights:        [4] u32     // Light data entry, unused, flags, unused.
}

#assert(#sizeof(FogTileConstants) == 36)
#assert(#sizeof(FogReachConstants) == 16)
#assert(#sizeof(FogInjectConstants) == 128)
#assert(#sizeof(FogIntegrateConstants) == 32)
#assert(#sizeof(FogComposeConstants) == 112)

const VolumetricFogSource = #run shaderText(#include("shaders/volumetricfog.comp"))

// Defines of the compute pipelines of `shaders/volumetricfog.comp`, in the order of
// [[ScreenSpaceLighting.fogPipelines]]; `FogComposeDefine` selects its fragment stage.
const FogVariants: [8] string = ["#define FOG_TILES\n", "#define FOG_INJECT\n", "#define FOG_INTEGRATE\n",
                                 "#define FOG_REACH\n", "#define FOG_INJECT\n#define FOG_CACHED_REACH\n",
                                 "#define FOG_INTEGRATE\n#define FOG_CACHED_REACH\n",
                                 "#define FOG_INJECT\n#define FOG_MARK\n", "#define FOG_INJECT\n#define FOG_CACHED_REACH\n#define FOG_MARK\n"]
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

// A separate 2D dilation pays off at the 128-slice budget, where every column reuses it most.
const FogSharedReachSlices = 128_u32
const FogComposeDefine     = "#define FOG_COMPOSE\n"

// Flags of the injection, in the low byte of its third light word.
const FogLightData      = 1_u32      // The light data lists the scene's lights.
const FogLightShadows   = 2_u32      // The shadow atlas holds their shadow views.
const FogLocalShadows   = 4_u32      // Local lights read their shadows too.
const FogHistory        = 8_u32      // The previous frame's cells are valid to blend with.
const FogVirtualShadows = 16_u32     // Directional lights read the pages of their virtual shadow maps.
const FogPagesMarked    = 32_u32     // A pass before the allocation of the pages marked those the cells read.

// Texels of one fog volume in the fog volume data: the three columns of its transform from world
// space to its own, then its density, edge and shape.
const FogVolumeTexels = 4_u32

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
    inject:      FogInjectConstants
}

// The integrated volumetric fog of a frame, as transparent surfaces read it.
struct IntegratedFog
{
    volume: GraphResource     // The integrated volume; invalid without fog.
    words:  [4] u32           // [[FrameRecord.fogVolume]], without the volume's entry, which the pass records.
    view:   Vector4           // [[FrameRecord.fogView]].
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
    constants: FogComposeConstants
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
    mtd declareVolumetricFog(device: IDevice, graph: *RenderGraph, camera: *const CameraFrame, sceneColor: GraphResource, gbuffer: GraphResource, settings: VolumetricFogSettings, lighting: FogLighting, world: *const RenderWorld, historyValid: bool, recorders: *Array!{IRenderPass})->IntegratedFog fail
        where recorders keeps me
        where ends .fogVolumeTexels
        where ends graph
        where ends recorders
    {
        if not .fogFrame.declared and not try .declareFogColumns(device, graph, camera, gbuffer, settings, lighting, world, historyValid, recorders)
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
            inject.lights[2] |= FogPagesMarked
        }

        let injectPipeline = .fogPipelines[sharesReach ? FogCachedInjectPipeline : FogInjectPipeline]
        .fogDispatches[2]         = ScreenDispatch.of(injectPipeline, inject, columns, rows)
        .fogDispatches[2].groupsZ = slices
        .fogDispatches[2].bind(#offsetof(FogInjectConstants.depth), gbuffer, .Depth)
        .fogDispatches[2].bind(#offsetof(FogInjectConstants.destination), history.current, .Storage)
        .fogDispatches[2].bind(#offsetof(FogInjectConstants.lights) + 12, reach, .Texture)
        if valid
        {
            .fogDispatches[2].bind(#offsetof(FogInjectConstants.history), history.previous, .Texture)
        }

        let injecting = graph.addPass("volumetric fog", .Compute)
        if fog.marked
        {
            .fogDispatches[2].bind(#offsetof(FogInjectConstants.volumes), fog.density, .Texture)
            graph.read(injecting, fog.density)
        }

        graph.read(injecting, gbuffer)
        graph.use(injecting, gbuffer, .DepthRead)
        graph.read(injecting, reach)
        if flags & FogLightShadows
        {
            graph.read(injecting, lighting.atlas)
        }

        if flags & FogVirtualShadows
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

        if .probes.volume
        {
            graph.read(injecting, .probes.resources.irradiance)
            graph.read(injecting, .probes.resources.visibility)
            graph.read(injecting, .probes.resources.data)
        }

        graph.write(injecting, history.current)
        recorders.add(ref .fogDispatches[2])

        let volume            = TextureDesc{width: columns, height: rows, depth: slices, dimension: .Texture3D, format: .Rgba16Float, mipmaps: false, storage: true}
        let integrated        = graph.createTexture("volumetric fog integration", volume)
        let integration       = FogIntegrateConstants{view: .viewDescriptor.index, slices: slices, size: [columns, rows], far: far}
        let integratePipeline = .fogPipelines[sharesReach ? FogCachedIntegratePipeline : FogIntegratePipeline]
        .fogDispatches[3] = ScreenDispatch.of(integratePipeline, integration, columns, rows)
        .fogDispatches[3].bind(#offsetof(FogIntegrateConstants.source), history.current, .Texture)
        .fogDispatches[3].bind(#offsetof(FogIntegrateConstants.destination), integrated, .Storage)
        .fogDispatches[3].bind(#offsetof(FogIntegrateConstants.reach), reach, .Texture)

        let integrating = graph.addPass("volumetric fog integration", .Compute)
        graph.read(integrating, history.current)
        graph.read(integrating, reach)
        graph.write(integrating, integrated)
        recorders.add(ref .fogDispatches[3])

        .fogCompose = {pipeline: .fogComposePipeline, fog: integrated, gbuffer: gbuffer, target: sceneColor,
                       constants: {view: .viewDescriptor.index, slices: slices, size: [width, height], far: far, exposure: lighting.exposure,
                                   medium: medium,
                                   extra: {lighting.towardLight.x, lighting.towardLight.y, lighting.towardLight.z, Math.max(settings.horizon, 0)},
                                   extraRadiance: {extra.x, extra.y, extra.z, 0},
                                   ambient: {cast #bit (f32, entry), ambient, albedo, 0},
                                   lights: [lighting.lightData, 0, flags, 0]}}
        let composing = graph.addPass("volumetric fog composite")
        graph.read(composing, integrated)
        graph.read(composing, gbuffer)
        graph.use(composing, gbuffer, .DepthRead)
        graph.read(composing, sceneColor)
        graph.write(composing, sceneColor)
        recorders.add(ref .fogCompose)

        // The near depth of the volume, as the shaders find it: the camera's near plane, or a
        // hundredth of the far depth.
        let projection = camera.projection.m
        let view       = camera.view.m
        let nearPlane  = projection[2, 3] == 0 ? (projection[3, 2] + 1) / projection[2, 2] : projection[3, 2] / (projection[2, 2] - 1)
        let near       = Math.max(nearPlane, far * 1e-2)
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
        if not fog.declared or (fog.flags & FogVirtualShadows) == 0 or not pipeline.isValid()
        {
            return
        }

        var constants = fog.inject
        constants.destination     = marksEntry
        .fogDispatches[4]         = ScreenDispatch.of(pipeline, constants, fog.columns, fog.rows)
        .fogDispatches[4].groupsZ = fog.slices
        .fogDispatches[4].bind(#offsetof(FogInjectConstants.depth), gbuffer, .Depth)
        .fogDispatches[4].bind(#offsetof(FogInjectConstants.lights) + 12, fog.reach, .Texture)

        // The mark pass never reads temporal history. Reuse that binding for the
        // scalar field, leaving the full injection constants within the device limit.
        fog.density = graph.createTexture("fog extinction", {width: fog.columns, height: fog.rows, depth: fog.slices,
                                                             dimension: .Texture3D, format: .R32Float, mipmaps: false, storage: true})
        .fogDispatches[4].bind(#offsetof(FogInjectConstants.history), fog.density, .Storage)
        let marking = graph.addPass("volumetric fog page marks", .Compute)
        graph.write(marking, fog.density)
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
    mtd declareFogColumns(device: IDevice, graph: *RenderGraph, camera: *const CameraFrame, gbuffer: GraphResource, settings: VolumetricFogSettings, lighting: FogLighting, world: *const RenderWorld, historyValid: bool, recorders: *Array!{IRenderPass})->bool fail
        where recorders keeps me
        where ends .fogVolumeTexels
        where ends graph
        where ends recorders
    {
        .fogFrame = {}
        if not settings.hasMedium(world.fogVolumeCount()) or
           not gbuffer.isValid() or
           not .fogComposePipeline.isValid()
        {
            .fogClock.reset()
            return false
        }

        let width  = camera.width
        let height = camera.height

        let tile    = Math.clamp(settings.tileSize, 4_u32, 32_u32)
        let slices  = Math.clamp(settings.slices, 16_u32, 128_u32)
        let columns = Math.max((width + tile - 1) / tile, 1_u32)
        let rows    = Math.max((height + tile - 1) / tile, 1_u32)

        // A volume that ends at or before the near plane keeps a thin range past it, so that the
        // slices stay finite and the medium beyond starts there.
        let projection = camera.projection.m
        let nearPlane  = projection[3, 2] / (projection[2, 2] - 1)
        let far        = Math.max(Math.max(settings.maxDistance, 0.01), nearPlane * FogLeastRange)
        let volume     = TextureDesc{width: columns, height: rows, depth: slices, dimension: .Texture3D,
                                     format: .Rgba16Float, mipmaps: false, storage: true}

        // The wind carries the noise by the time since the previous fogged frame.
        var elapsed = .fogClock.isRunning() ? Math.min(cast(f32, .fogClock.elapsedMicroseconds()) / 1_000_000, FogMaxFrameTime) : 0
        if .fixedFrame > 0 and .fogClock.isRunning()
        {
            elapsed = .fixedFrame
        }

        .fogClock.restart()
        .fogDrift += settings.wind * elapsed

        // Light scattered rather than absorbed: the albedo's share of the extinction.
        let albedo = Math.clamp(settings.albedo, 0, 1)
        let extra  = lighting.lightRadiance * albedo
        var ambient: f32
        var entry:   u32
        if let sky = lighting.sky
        {
            ambient = albedo * Math.max(settings.ambient, 0) * sky.intensity
            if ambient > 0
            {
                entry = try .fogIrradianceIndex(device, sky.irradiance)
            }
        }

        var flags: u32
        if lighting.lights
        {
            flags |= FogLightData
            if lighting.atlas.isValid()
            {
                flags |= FogLightShadows
                if settings.localShadows
                {
                    flags |= FogLocalShadows
                }
            }

            if lighting.virtualPool.isValid()
            {
                flags |= FogVirtualShadows
            }
        }

        let volumes     = try .uploadFogVolumes(device, world, camera, far)
        let localLights = Math.min(settings.localLights, 32_u32)
        let noise       = Math.clamp(settings.noiseStrength, 0, 1)

        // The farthest visible depth of each column, which bounds the cells worth lighting.
        let depths     = graph.createTexture("volumetric fog column depth", {width: columns, height: rows, format: .R32Float, mipmaps: false, storage: true})
        let tileDepths = FogTileConstants{view: .viewDescriptor.index, columns: [columns, rows], size: [width, height], far: far}
        .fogDispatches[0] = ScreenDispatch.of(.fogPipelines[FogTilePipeline], tileDepths, columns * 8, rows * 8)
        .fogDispatches[0].bind(#offsetof(FogTileConstants.depth), gbuffer, .Depth)
        .fogDispatches[0].bind(#offsetof(FogTileConstants.destination), depths, .Storage)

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
            let reachConstants = FogReachConstants{size: [columns, rows]}
            .fogDispatches[1] = ScreenDispatch.of(.fogPipelines[FogReachPipeline], reachConstants, columns, rows)
            .fogDispatches[1].bind(#offsetof(FogReachConstants.source), depths, .Texture)
            .fogDispatches[1].bind(#offsetof(FogReachConstants.destination), reach, .Storage)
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
        let medium = Vector4{Math.max(settings.density, 0), settings.baseHeight,
                             Math.max(settings.heightFalloff, 0), Math.clamp(settings.anisotropy, -0.95, 0.95)}
        let inject = FogInjectConstants{view: .viewDescriptor.index,
                                        size: columns | (rows << 16),
                                        probeVolume: .probes.volume,
                                        slices: slices | (volumes << 16),
                                        volumes: volumes ? .fogVolumeEntry.index : 0,
                                        medium: medium,
                                        extra: {lighting.towardLight.x, lighting.towardLight.y, lighting.towardLight.z, far},
                                        extraRadiance: {extra.x, extra.y, extra.z, noise},
                                        ambient: {cast #bit (f32, entry), ambient, albedo, Math.clamp(settings.temporalBlend, 0, 1)},
                                        lights: [lighting.lightData, lighting.atlasEntry, flags | (valid ? FogHistory : 0) | (localLights << 8), 0],
                                        wind: {.fogDrift.x, .fogDrift.y, .fogDrift.z, albedo * Math.max(settings.ambient, 0)}}

        .fogFrame = {declared: true, sharesReach: sharesReach, columns: columns, rows: rows, slices: slices, far: far, reach: reach, current: history.current, previous: history.previous, valid: valid,
                     medium: medium, extra: extra, entry: entry, ambient: ambient, albedo: albedo, flags: flags, inject: inject}
        return true
    }

    // Uploads the fog volumes of `world` that reach the cells of `camera`, in view and up to `far` in
    // front of it, the nearest first, at most [[Prism.MaxFogVolumes]], and returns how many.
    private mtd uploadFogVolumes(device: IDevice, world: *const RenderWorld, camera: *const CameraFrame, far: f32)->u32 fail
    {
        if not world.fogVolumes.liveCount
        {
            return 0
        }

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

        var nearest: Array!{FogVolumeCandidate}     // Distance to the volume, then its slot.
        for slot in world.fogVolumes.records.count where world.fogVolumes.records[slot].live
        {
            let record   = ref world.fogVolumes.records[slot]
            let distance = (record.center - eye).length() - record.radius
            if record.volume.density > 0 and reaches(ref camera.view, record.center, record.radius)
            {
                if not nearest.count
                {
                    nearest.reserve(Math.min(cast(u64, world.fogVolumes.liveCount), cast(u64, MaxFogVolumes)))
                }

                nearest.add({distance, cast(u32, slot)})
            }
        }

        if nearest.count > 1
        {
            nearest.sort(func(a, b: FogVolumeCandidate)->s32 => a.distance < b.distance ? -1 :
                         a.distance > b.distance ? 1 :
                         a.slot < b.slot ? -1 : a.slot > b.slot ? 1 : 0)
        }

        let count = cast(u32, Math.min(nearest.count, cast(u64, MaxFogVolumes)))
        if not count
        {
            return 0
        }

        .fogVolumeTexels.clear()
        for i in count
        {
            let record = ref world.fogVolumes.records[nearest[i].slot]
            let m      = record.toLocal.m
            for column in 3
            {
                .fogVolumeTexels.add(Vector4{m[0, column], m[1, column], m[2, column], m[3, column]})
            }

            .fogVolumeTexels.add(Vector4{record.volume.density, Math.clamp(record.volume.edge, 0, 1), cast(f32, record.volume.shape), 0})
        }

        let bytes = .fogVolumeTexels.count * #sizeof(Vector4)
        if bytes > .fogVolumeCapacity
        {
            device.destroyDescriptor(.fogVolumeEntry)
            device.destroyBuffer(.fogVolumeBuffer)
            let capacity = cast(u64, MaxFogVolumes) * FogVolumeTexels * #sizeof(Vector4)
            .fogVolumeBuffer   = try device.createBuffer(BufferDesc{size: capacity, usage: .Storage}, [])
            .fogVolumeEntry    = try device.createBufferDescriptor(.fogVolumeBuffer, 0, capacity)
            .fogVolumeCapacity = capacity
        }

        try device.writeBuffer(.fogVolumeBuffer, 0, Swag.makeSlice(cast([*] const u8, .fogVolumeTexels.buffer), bytes))
        return count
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
