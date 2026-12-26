#global private

using Core, Core.Math, Prism, Pixel

const Columns                 = 9
const Rows                    = 5
const CellCount               = Columns * Rows
internal const CellSize       = 24_u32
internal const KarstMesh      = 12
const KarstLeaves             = KarstMesh + 1
internal const UnderstoryMesh = KarstLeaves + 1
const DeadfallMesh            = UnderstoryMesh + 1
internal const PrototypeCount = DeadfallMesh + 1
const FirstEye                = 30_f32
const LastEye                 = 186_f32
internal const JungleSunHour  = 8.55_f32
internal const JungleEnvironmentIntensity = 0.60_f32
internal const Background     = Vector4{0.56, 0.68, 0.72, 1}

// Positions are in world meters. Each buttress belongs to the cell containing its anchor.
const Outcrops = #run [{position: Vector3{40, -0.5, 23.8}, scale: Vector3{1.20, 0.58, 1.05}, yaw: 0.4_f32},
                       {position: Vector3{43, -1.0, 4.5}, scale: Vector3{1.30, 0.69, 1.22}, yaw: -0.9_f32},
                       {position: Vector3{61, -0.7, 18.5}, scale: Vector3{1.42, 1.26, 1.23}, yaw: 0.65_f32},
                       {position: Vector3{73, -0.8, 2.8}, scale: Vector3{1.34, 1.04, 1.35}, yaw: -0.20_f32},
                       {position: Vector3{89, -0.6, 24.9}, scale: Vector3{1.78, 1.53, 1.53}, yaw: 1.72_f32},
                       {position: Vector3{112, -0.8, 1.5}, scale: Vector3{1.66, 1.58, 1.42}, yaw: -2.05_f32},
                       {position: Vector3{151, -0.6, 25.0}, scale: Vector3{1.33, 1.01, 1.51}, yaw: 0.65_f32},
                       {position: Vector3{175, -0.5, 4.0}, scale: Vector3{1.05, 0.89, 1.20}, yaw: 1.6_f32}]

internal struct Options
{
    forestSide:     u32
    forestWindow:   u32  = 2
    forestFrames:   u32  = 24
    forestDensity:  f32  = 1
    forestProxies:  bool = true
    crownPath:      String
    horizon:        bool
    horizonFine:    bool
    horizonError:   f32  = 2
    horizonDetail:  String
    meshBudgetMiB:  u32  = 128
    imageBudgetMiB: u32  = 16
    cook:           bool
    wind:           bool
    still:          bool
    language:       ShaderLanguage = .Glsl
    meshError:      f32  = 2
    width:          u32  = 1280
    height:         u32  = 720
    legFrames:      u32  = 150
    turnFrames:     u32  = 24
    warmFrames:     u32  = 24
    captureEvery:   u32
    allowSoftware:  bool
    validation:     bool
    shadows:        bool = true
    shaderCache:    String
    meshCache:      String

    horizonForest:    u32
    horizonImpostors: String
    horizonForward:   bool
    cookImpostors:    bool
}

func trail(x: f32)->f32 => 12 + 3.4 * Math.sin(x * 0.065) + 1.1 * Math.sin(x * 0.155)

func terrainHeight(x, z: f32)->f32
{
    let edge = Math.min(1, Math.abs(z - trail(x)) / 11)
    return 0.55 * Math.sin(x * 0.076) + 0.38 * Math.cos(z * 0.24 + x * 0.067) +
           edge * (0.52 * Math.sin(x * 0.16 - z * 0.28) + 0.33 * Math.cos(x * 0.37 + z * 0.29))
}

func coordinate(index: u64)->WorldCell => {cast(s32, index / Rows), cast(s32, index % Rows) - 2}

#[Swag.Propagate]
func cook(catalogPath, packPath: string) fail
{
    let glb   = File.readAllBytes(catalogPath)
    let scene = Scene.load(catalogPath, {deferImageFiles: true})
    Swag.require(scene.meshes.count == PrototypeCount + CellCount, "The jungle catalog needs its generated meshes")
    var sourceTriangles = 0_u64
    var meshTriangles: [PrototypeCount] u64
    for mesh, index in scene.meshes where index < PrototypeCount
    {
        var triangles = 0_u64
        for primitive in mesh.primitives
        {
            triangles += primitive.triangleCount()
        }

        sourceTriangles      += triangles
        meshTriangles[index] = triangles
        Console.printf("mesh index=% triangles=%\n", index, triangles)
    }

    var placements: [CellCount] Array!{StreamCellPlacement}
    var cells:      Array!{WorldPack.Cell}
    var vegetation       = 0_u64
    var logicalTriangles = 0_u64
    var landmarks        = 0_u32
    for index in CellCount
    {
        let cell     = coordinate(index)
        let ground   = PrototypeCount + index
        let zone     = cast(u32, cell.x / 3) * 4
        var receiver = Scatter.trianglesOf(ref scene.meshes[ground])
        let layers: [6] {prototype: Scatter.Prototype, density, setback: f32} = [
            {{zone, minScale: 0.73, maxScale: 1.22},                          0.026, 3.0},
            {{zone + 1, minScale: 0.62, maxScale: 1.42},                      0.031, 2.4},
            {{zone + 2, minScale: 0.50, maxScale: 1.52},                      0.30,  1.1},
            {{zone + 2, minScale: 0.17, maxScale: 0.55},                      0.44,  0.78},
            {{zone + 3, minScale: 0.32, maxScale: 1.90, alignToNormal: true}, 0.047, 1.75},
            {{UnderstoryMesh, minScale: 0.58, maxScale: 1.42},                0.19,  1.1}]

        let values = ref placements[index]
        values.add({cast(u32, ground), Matrix4x4.createIdentity()})
        let origin = Vector3{cast(f32, cell.x) * CellSize, 0, cast(f32, cell.z) * CellSize}
        if cell.z == 0
        {
            let x        = origin.x + 14.5
            let side     = cell.x % 2 == 0 ? 1_f32 : -1_f32
            let z        = trail(x) + side * 2.6
            let rotation = Quaternion.fromAxisAngle({0, 1, 0}, 0.30 * side + 0.68)
            let local    = Vector3{x, terrainHeight(x, z) - 0.06, z} - origin
            values.add({DeadfallMesh, Transform3{local, rotation, {1, 1, 1}}.toMatrix4x4()})
            vegetation       += 1
            logicalTriangles += meshTriangles[DeadfallMesh]
        }

        for outcrop, landmark in Outcrops
        {
            let local = outcrop.position - origin
            if local.x < 0 or local.x >= CellSize or local.z < 0 or local.z >= CellSize
            {
                continue
            }

            let rotation  = Quaternion.fromAxisAngle({0, 1, 0}, outcrop.yaw)
            let transform = Transform3{local, rotation, outcrop.scale}.toMatrix4x4()
            values.add({KarstMesh, transform})
            values.add({KarstLeaves, transform})
            landmarks += 1

            // Ferns root on the exposed upper shelves of the actual fractured surface.
            var ledges = Scatter.trianglesOf(ref scene.meshes[KarstMesh], transform)
            for ref triangle in ledges where triangle.a.y < 2 or triangle.a.y > 0.78 * outcrop.scale.y * 17
            {
                triangle.density = 0
            }

            let palette: [1] Scatter.Prototype = [{zone + 2, minScale: 0.38, maxScale: 0.85, alignToNormal: true}]
            let plants = Scatter.cellPlacements(ref scene, ledges.toSlice(), palette, {density: 0.24, seed: 183_u32 + cast(u32, landmark), minUpDot: 0.49})
            values.add(plants.toSlice())
            vegetation       += plants.count
            logicalTriangles += meshTriangles[KarstMesh] + meshTriangles[KarstLeaves] + plants.count * meshTriangles[zone + 2]
        }

        for layer, layerIndex in layers
        {
            for ref triangle in receiver
            {
                let center  = (triangle.a + triangle.b + triangle.c) / 3
                let x       = cast(f32, cell.x) * CellSize + center.x
                let z       = cast(f32, cell.z) * CellSize + center.z
                let shore   = Math.abs(z - trail(x))
                let mask    = Math.clamp((shore - layer.setback) * 0.8, 0, 1)
                let pockets = 0.64 + 0.36 * Math.sin(x * 0.34 + z * 0.14) * Math.cos(z * 0.29 - x * 0.08)
                triangle.density = mask * pockets
            }

            let seed      = 193_u32 + cast(u32, index) * 17 + cast(u32, layerIndex) * 1543
            let palette: [1] Scatter.Prototype = [layer.prototype]
            let generated = Scatter.cellPlacements(ref scene, receiver.toSlice(), palette, {density: layer.density, seed: seed, minUpDot: 0.72})
            values.add(generated.toSlice())
            vegetation       += generated.count
            logicalTriangles += generated.count * meshTriangles[layer.prototype.mesh]
        }

        cells.add({cell, values.toSlice()})
    }

    WorldPack.write(packPath, glb.toSlice(), cells.toSlice())
    Console.printf("fixture cells=% prototypes=% source_triangles=% placements=% landmarks=% instanced_source_triangles=%\n",
                   CellCount,
                   PrototypeCount,
                   sourceTriangles,
                   vegetation,
                   landmarks,
                   logicalTriangles)
}

internal struct CellCounts
{
    readUs: u64
    entered, left, visible, missing, proxies: u32
}

struct Travel
{
    pack:       *const WorldPack
    stream:     *WorldStreaming
    firstMesh:  u32
    requested:  [CellCount] bool
    ready:      [CellCount] bool
    since:      [CellCount] u64
    sinceFrame: [CellCount] s32
    clock:      Time.Stopwatch
}

impl Travel
{
    // Placement lists are read on the calling thread, while Prism streams assets on its loaders.
    mtd update(x, direction: f32, frame: s32)->CellCounts fail
    {
        let current = cast(s32, x / CellSize)
        let forward = direction >= 0 ? 1 : -1
        var counts: #returntype
        for index in CellCount
        {
            let cell    = coordinate(index)
            let offset  = cell.x - current
            let nearRow = Math.abs(cell.z) <= 1
            let visible = nearRow and Math.abs(offset) <= 2
            let wanted  = visible or (nearRow and offset * forward == 3)
            let id      = cell.id()
            if not wanted and .requested[index]
            {
                Swag.require(.stream.remove(id))
                .requested[index] = false
                .ready[index]     = false
                counts.left       += 1
            }

            if wanted and not .requested[index]
            {
                .since[index]      = .clock.elapsedMicroseconds()
                .sinceFrame[index] = frame
                var placements = try .pack.loadCell(cell, .firstMesh)
                counts.readUs += .clock.elapsedMicroseconds() - .since[index]
                Swag.require(placements.count > 1, "A jungle cell needs a terrain tile and vegetation")
                try .stream.prefetchCell(cell, #move placements)
                .requested[index] = true
                counts.entered    += 1
            }

            if wanted and not .ready[index] and .stream.isReady(id)
            {
                .ready[index] = true
                Console.printf("ready first=% frame=% cell_x=% cell_z=% elapsed_us=%\n",
                               .sinceFrame[index],
                               frame,
                               cell.x,
                               cell.z,
                               .clock.elapsedMicroseconds() - .since[index])
            }

            if wanted
            {
                Swag.require(.stream.setVisible(id, visible and .ready[index]))
            }

            if visible
            {
                counts.visible += 1
                counts.missing += .ready[index] ? 0 : 1
            }
        }

        return counts
    }
}

func cameraAt(x, heading: f32)->OrbitCamera
{
    let z      = trail(x)
    let base   = terrainHeight(x, z)
    let wobble = 13 * Math.sin(x * 0.065 + 0.8) + 6 * Math.cos(x * 0.155)
    var camera = OrbitCamera{distance: 9, sceneRadius: 62,
                             verticalFov: Angle.fromDegrees(52),
                             yaw: Angle.fromDegrees(heading + wobble),
                             pitch: Angle.fromDegrees(-1.5 + 6.0 * Math.cos(x * 0.11))}
    camera.target = Vector3{x, base + 2.15, z} - camera.axes().back * camera.distance
    return camera
}

func portraitCamera()->OrbitCamera
{
    var camera = cameraAt(FirstEye, -83)
    let eye    = camera.position()
    camera.pitch       = Angle.fromDegrees(-10)
    camera.verticalFov = Angle.fromDegrees(52)
    camera.target      = eye - camera.axes().back * camera.distance
    return camera
}

func lightPortrait(settings: *RenderSettings, shadows: bool)
{
    settings.solarSky                = {hour: 8.55, atmosphere: .Clear}
    settings.toneMapper              = .AgxPunchy
    settings.autoExposure.enabled    = false
    settings.exposure                = {0.92}
    settings.environmentIntensity    = 0.64
    settings.shadows.enabled         = shadows
    settings.shadows.virtual.enabled = false
    settings.shadows.atlasSize       = 2048
    settings.shadows.cascadeSize     = 1024
    settings.shadows.cascadeCount    = 2
    settings.shadows.cascadeDistance = 64
    settings.volumetricFog           = {enabled: true, density: 0.0016, heightFalloff: 0.061, maxDistance: 115,
                                        horizon: 145, ambient: 0.38, tileSize: 24, slices: 32, noiseStrength: 0.20}
}

#[Swag.Propagate]
func savePortrait(device: IDevice, renderer: *Renderer, world: *const RenderWorld, travel: *Travel, target: TargetHandle, output: string, startFrame: u32, shadows: bool) fail
{
    lightPortrait(ref renderer.settings, shadows)
    renderer.setMeshLevelFade(0)
    renderer.setMeshShadowLevelError(4)
    let portrait = portraitCamera()
    var complete = 0_u32
    for frame in 64
    {
        let cells = travel.update(FirstEye, 1, cast(s32, startFrame + frame))
        renderer.render(world, portrait, target, Background)
        complete = cells.missing ? 0 : complete + 1
        if complete >= 10 and renderer.meshStreamingStats().residentRegions > 0
        {
            break
        }
    }

    Swag.require(complete and world.instanceCount(), "The jungle cells in the still did not become ready")
    let image = device.readTarget(target)
    image.save(Format.toString("%.png", output))
}

internal func reportGpu(stats: *const FrameStats)
{
    Console.printf("gpu frame=% timed=% total_ms=% cpu_ms=% wait_ms=%\n",
                   stats.frameIndex,
                   stats.gpuTimed,
                   stats.gpuMs,
                   stats.cpuMs,
                   stats.waitMs)
    for pass in stats.passes
    {
        Console.printf("pass frame=% name=% ms=%\n", stats.frameIndex, pass.name, pass.gpuMs)
    }
}

internal func reportSample(vulkan: *VulkanDevice, renderer: *Renderer, frame: u32, x: f32, cells: CellCounts, instances, update, submit: u64)
{
    let meshes = renderer.meshStreamingStats()
    let images = renderer.imageStreamingStats()
    let memory = vulkan.stats()
    Console.printf("sample frame=% x=% entered=% left=% wanted=% missing=% instances=% read_us=% update_us=% submit_us=% mesh_bytes=% image_bytes=% pending_pages=% pages=% page_in=% page_out=% page_draws=% triangles=% shadow_triangles=% proxy_cells=% mesh_reads=% image_reads=% retiring_bytes=% device_used_bytes=% device_allocated_bytes=% device_budget_denials=% mesh_failed=% image_failed=%\n",
                   frame,
                   x,
                   cells.entered,
                   cells.left,
                   cells.visible,
                   cells.missing,
                   instances,
                   cells.readUs,
                   update,
                   submit,
                   meshes.residentBytes,
                   images.resident,
                   meshes.pendingRegions,
                   meshes.residentRegions,
                   meshes.loadedRegions,
                   meshes.releasedRegions,
                   meshes.drawnRegions,
                   meshes.drawnTriangles,
                   meshes.shadowTriangles,
                   cells.proxies,
                   meshes.loader.bytesRead,
                   images.loader.bytesRead,
                   memory.retiringBytes,
                   memory.usedBytes,
                   memory.allocatedBytes,
                   memory.budgetDenials,
                   meshes.failed,
                   images.failed)
}

#[Swag.Propagate]
func run(packPath, output: string, options: *const Options) fail
{
    let vulkan = VulkanDevice.open({shaderLanguage: options.language, shaderFallbacks: false,
                                    validation: options.validation, cacheDirectory: options.shaderCache.toString()})
    let device: IDevice = vulkan
    defer closeDevice(device)
    let adapter  = device.features()
    let identity = String.from(adapter.identity)
    let software = identity.contains("llvmpipe") or identity.contains("SwiftShader") or identity.contains("WARP")
    Swag.require(not software or options.allowSoftware, "Select a hardware Vulkan device or enable the software smoke run")
    Swag.require(adapter.timestamps and adapter.indirectCount and adapter.primitiveIds,
                 "The jungle benchmark needs Vulkan timestamps, indirect count and primitive IDs")
    Console.printf("device %\n", adapter.identity)
    Console.printf("run language=% software=% width=% height=% shadows=% wind=% capture_every=%\n",
                   options.language,
                   software,
                   options.width,
                   options.height,
                   options.shadows,
                   options.wind,
                   options.captureEvery)

    var watch: Time.Stopwatch
    watch.start()
    let pack   = WorldPack.open(packPath)
    let target = device.createTarget({width: options.width, height: options.height})
    defer device.destroyTarget(target)
    let timings = Memory.new!{Array!{FrameStats}}()
    defer Memory.delete(timings)
    var renderer = Renderer.create(device, {quality: .High, streamOnUpload: false, pacing: .Fixed,
                                            cook: {directory: options.meshCache.toString(), racyWindow: 0}})
    renderer.settings.resolution.dynamic         = false
    renderer.settings.samples                    = 1
    renderer.settings.gpuCulling                 = true
    renderer.settings.visibilityBuffer           = not options.horizonForward
    renderer.settings.softwareRaster             = not options.horizonForward
    renderer.settings.background                 = .Environment
    renderer.settings.solarSky                   = {hour: JungleSunHour, atmosphere: .Clear}
    renderer.settings.environmentIntensity       = JungleEnvironmentIntensity
    renderer.settings.shadows.enabled            = options.shadows
    renderer.settings.tracedReflections.enabled  = false
    renderer.settings.globalIllumination.enabled = false
    renderer.settings.volumetricFog.enabled      = false
    renderer.settings.screenSpace.enabled        = false
    renderer.setMeshLevelError(options.meshError)
    renderer.setMeshUploadBudget(8 * 1024 * 1024)
    renderer.setImageUploadBudget(2 * 1024 * 1024)

    var scene: Scene
    var world: RenderWorld
    world.extract(ref scene)
    renderer.upload(ref scene)
    var stream = WorldStreaming.create(ref renderer, ref world)
    let mount  = stream.mountPack(ref pack)
    stream.setGridOrigin({0, 0}, CellSize)
    if options.wind and not options.horizon
    {
        world.setWind({velocity: {3, 0, 1.65}, gustSpeed: 2.6, gustPeriod: 2.8, gustWavelength: 23})
        for mesh in mount.meshCount
        {
            let index    = mount.firstMesh + cast(u32, mesh)
            let authored = world.meshWindResponse(index)
            if authored.branchBend > 0 or authored.leafFlutter > 0
            {
                continue
            }

            // Packs cooked before mesh wind use the same responses as the current catalog.
            var response: MeshWind
            if mesh < KarstMesh
            {
                switch mesh % 4
                {
                case 0: response = {0.52, 0.035}
                case 1: response = {0.37, 0.042}
                case 2: response = {0.16, 0.026}
                }
            }
            else if mesh == UnderstoryMesh
            {
                response = {0.18, 0.034}
            }

            if response.branchBend > 0
            {
                world.setMeshWind(index, response)
            }
        }
    }

    if options.horizon
    {
        runHorizon(vulkan, ref renderer, ref world, target, ref stream, mount, packPath, output, options)
        return
    }

    if options.forestSide
    {
        var reader: WorldPackCellReader
        reader.open(ref pack, mount.firstMesh)
        var forest = ForestTravel{reader: ref reader, stream: ref stream, firstMesh: mount.firstMesh,
                                  proxies: options.forestProxies and mount.meshCount > PrototypeCount + 16}
        runForest(vulkan, ref renderer, ref world, target, ref forest, output, options)
        return
    }

    var travel = Travel{pack: ref pack, stream: ref stream, firstMesh: mount.firstMesh}
    travel.clock.start()
    Console.printf("mount_us=%\n", watch.elapsedMicroseconds())
    if options.still
    {
        savePortrait(device, ref renderer, ref world, ref travel, target, output, 0, options.shadows)
        let meshes = renderer.meshStreamingStats()
        let images = renderer.imageStreamingStats()
        let end    = vulkan.stats()
        Swag.require(not meshes.failed and not images.failed and not end.validationMessages,
                     "The jungle still reported a streaming or Vulkan validation error")
        Console.printf("still instances=% pages=% mesh_bytes=% image_bytes=%\n",
                       world.instanceCount(),
                       meshes.residentRegions,
                       meshes.residentBytes,
                       images.resident)
        return
    }

    var warm       = 0_u32
    var firstReady = 0_u64
    let warmCamera = cameraAt(FirstEye, -90)
    const ExtraWarmFrames = 120_u32
    for frame in options.warmFrames + ExtraWarmFrames
    {
        let cells = travel.update(FirstEye, 1, cast(s32, frame) - cast(s32, options.warmFrames + ExtraWarmFrames))
        renderer.render(ref world, warmCamera, target, Background)
        warm += 1
        if not firstReady and not cells.missing
        {
            firstReady = travel.clock.elapsedMicroseconds()
        }

        if warm >= options.warmFrames and
           firstReady and
           renderer.meshStreamingStats().residentRegions > 0
        {
            break
        }
    }

    Swag.require(firstReady, "The initial jungle cells did not become ready")
    Console.printf("warm frames=% first_ready_us=% visible_placements=%\n", warm, firstReady, world.instanceCount())

    let motion = options.legFrames * 2 + options.turnFrames
    let stop   = warm + motion
    timings.reserve(motion)
    renderer.profiler().setFrameObserver(func|timings, warm, stop|(stats: *const FrameStats)
    {
        if stats.gpuTimed and stats.frameIndex >= warm and stats.frameIndex < stop
        {
            var sample: FrameStats
            sample.copyFrom(stats)
            timings.add(#move sample)
        }
    })
    defer renderer.profiler().setFrameObserver(null)
    var lastCamera = warmCamera
    for frame in motion + 6
    {
        let moving = frame < motion
        if moving
        {
            let outward   = frame < options.legFrames
            let backStart = options.legFrames + options.turnFrames
            let turning   = not outward and frame < backStart
            let local     = outward ? frame : (turning ? frame - options.legFrames : frame - backStart)
            let span      = turning ? options.turnFrames : options.legFrames
            let t         = cast(f32, local) / cast(f32, Math.max(1_u32, span - 1))
            let x         = turning ? LastEye : (outward ? Math.lerp(FirstEye, LastEye, t) : Math.lerp(LastEye, FirstEye, t))
            let heading   = turning ? Math.lerp(-90_f32, 90_f32, t) : (outward ? -90_f32 : 90_f32)
            lastCamera = cameraAt(x, heading)
            watch.restart()
            let cells = travel.update(x, (outward or turning) ? 1 : -1, cast(s32, frame))
            if options.wind
            {
                world.setWindTime(cast(f64, frame) * FramePacing.FrameSeconds)
            }

            let update = watch.elapsedMicroseconds()
            renderer.render(ref world, lastCamera, target, Background)
            reportSample(vulkan, ref renderer, frame, x, cells, world.instanceCount(), update, watch.elapsedMicroseconds())
            if options.captureEvery and frame % options.captureEvery == 0
            {
                let shot = device.readTarget(target)
                shot.save(Format.toString("%-%{04}.png", output, frame))
            }
        }
        else
        {
            renderer.render(ref world, lastCamera, target, Background)
        }
    }

    for ref stats in deref timings
    {
        reportGpu(stats)
    }

    savePortrait(device, ref renderer, ref world, ref travel, target, output, motion, options.shadows)
    let before         = renderer.meshStreamingStats()
    let residentImages = renderer.imageStreamingStats().resident
    for index in CellCount where travel.requested[index]
    {
        Swag.require(stream.remove(coordinate(index).id()))
    }

    for 6
    {
        renderer.render(ref world, lastCamera, target, Background)
    }

    reportFinish(vulkan, ref renderer, motion, timings.count, world.instanceCount(), before, residentImages)
}

internal func reportFinish(vulkan: *VulkanDevice, renderer: *Renderer, motion: u32, samples, instances: u64, before: MeshStreamingStats, residentImages: u64)
{
    let after       = renderer.meshStreamingStats()
    let afterImages = renderer.imageStreamingStats()
    let end         = vulkan.stats()
    Console.printf("finish motion=% gpu_samples=% shader_compiles=% fallbacks=% validation_messages=% final_mesh_failed=% final_image_failed=% teardown_pages_before=% teardown_pages_after=% teardown_mesh_bytes=% teardown_image_before=% teardown_image_after=%\n",
                   motion,
                   samples,
                   end.shaderCompiles,
                   end.fallbackPipelines,
                   end.validationMessages,
                   after.failed,
                   afterImages.failed,
                   before.residentRegions,
                   after.residentRegions,
                   after.residentBytes,
                   residentImages,
                   afterImages.resident)
    Swag.require(not instances and
                 not after.residentRegions and
                 not after.pendingRegions and
                 not afterImages.resident,
                 "The jungle still holds streamed resources after its last cell left")
    Swag.require(not after.failed and not afterImages.failed and not end.validationMessages,
                 "The jungle run reported a streaming or Vulkan validation error")
}

#main
{
    var options: Options
    let parsed = expect CommandLine.parse(ref options, Env.arguments()[1 to], {capturePositionals: true})
    let args   = parsed.positionals
    Swag.require(args.count == 2, "Give the catalog and pack paths to cook, or the pack and image prefix to render")
    if options.cook
    {
        if options.cookImpostors
        {
            expect cookHorizonImpostors(args[0], args[1], ref options)
        }
        else if options.horizon
        {
            let glb = expect File.readAllBytes(args[0])
            expect WorldPack.write(args[1], glb.toSlice())
        }
        else if options.forestSide
        {
            expect cookForest(args[0], args[1], options.forestSide, options.forestDensity, options.crownPath.toString())
        }
        else
        {
            expect cook(args[0], args[1])
        }
    }
    else
    {
        Swag.require(options.width and
                     options.height and
                     options.legFrames >= 2 and
                     options.turnFrames >= 2 and
                     options.warmFrames and
                     options.meshError >= 0 and
                     Math.isFinite(options.meshError),
                     "The jungle benchmark needs positive dimensions, warmup frames and a camera path")
        expect run(args[0], args[1], ref options)
    }
}
