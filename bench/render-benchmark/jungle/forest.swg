#global internal

using Core, Core.Math, Prism, Pixel

const ForestOrigin         = WorldCell{5_000_000, -5_000_000}
private const GroundPeriod = 4
private const GroundCount  = GroundPeriod * GroundPeriod
const ProxyFirst           = PrototypeCount + GroundCount
const ProxyCount           = KarstMesh + 1
private const ViewNames: [4] string = ["ground", "canopy", "panorama", "return"]

private struct ForestCrown
{
    position: Vector3
    scale:    f32
    mesh:     u32
}

#assert(#sizeof(ForestCrown) == 20)

func cookForest(catalogPath, packPath: string, side: u32, density: f32, crownPath: string) fail
{
    if side < 16 or side > 128 or side % 2 != 0 or not (density > 0 and density <= 4)
    {
        fail Errors.BadParameterError{"Forest cook needs an even side from 16 to 128 cells and a density scale in (0, 4]"}
    }

    let glb   = try File.readAllBytes(catalogPath)
    let scene = try Scene.load(catalogPath, {deferImageFiles: true})
    if scene.meshes.count != ProxyFirst and scene.meshes.count != ProxyFirst + ProxyCount
    {
        fail Errors.BadParameterError{"Forest cook needs the forest catalog"}
    }

    var receivers:       [GroundCount] Array!{Scatter.Triangle}
    var sourceTriangles: [PrototypeCount] u64
    for index in GroundCount
    {
        receivers[index] = try Scatter.trianglesOf(ref scene.meshes[PrototypeCount + index])
    }

    for index in PrototypeCount
    {
        for primitive in scene.meshes[index].primitives
        {
            sourceTriangles[index] += primitive.triangleCount()
        }
    }

    var writer = try WorldPackWriter.create(packPath, glb.toSlice())
    var crownStage:  File.StagedFile
    var crownStream: File.FileStream
    if crownPath.count
    {
        crownStage  = File.stage(crownPath)
        crownStream = try File.open(crownStage.path.toString(), .CreateNew, .Write, .Zero)
    }

    var trees, vegetation, triangles, peakCellBytes: u64
    let half = cast(s32, side / 2)
    for x in -half until half
    {
        for z in -half until half
        {
            let tx   = cast(u32, (x % GroundPeriod + GroundPeriod) % GroundPeriod)
            let tz   = cast(u32, (z % GroundPeriod + GroundPeriod) % GroundPeriod)
            let tile = tx * GroundPeriod + tz
            let seed = cast(u32, x + 64) * 1021 + cast(u32, z + 64) * 17 + 7919
            let zone = (tx + 2 * tz) % 3 * 4
            let canopy: [2] Scatter.Prototype = [{zone, minScale: 0.72, maxScale: 1.30, weight: 3},
                                                 {zone + 1, minScale: 0.66, maxScale: 1.28}]
            let floor: [3] Scatter.Prototype = [{zone + 2, minScale: 0.38, maxScale: 1.18, weight: 5},
                                                {14, minScale: 0.50, maxScale: 1.42, weight: 3},
                                                {zone + 3, minScale: 0.28, maxScale: 0.90}]
            let terrain = receivers[tile].toSlice()
            let crown   = try Scatter.cellPlacements(ref scene, terrain, canopy, {density: 0.047 * density, seed: seed})
            let cover   = try Scatter.cellPlacements(ref scene, terrain, floor, {density: 0.245 * density, seed: seed + 239})

            var crowns: Array!{ForestCrown}
            if crownPath.count
            {
                crowns.reserve(crown.count)
                let offset = Vector3{cast(f32, x + half) * CellSize, 0, cast(f32, z + half) * CellSize}
                for ref tree in crown
                {
                    let position = tree.transform.transformPoint(Vector3.Zero)
                    let axis     = Vector3{tree.transform.m[0, 0], tree.transform.m[0, 1], tree.transform.m[0, 2]}
                    crowns.add({position + offset, axis.length(), tree.mesh})
                }

                try crownStream.writeAll(cast([..] const u8, crowns.toSlice()))
            }

            var cell: Array!{StreamCellPlacement}
            cell.reserve(1 + crown.count + cover.count)
            cell.add({PrototypeCount + tile, Matrix4x4.createIdentity()})
            cell.add(crown.toSlice())
            cell.add(cover.toSlice())
            for index in 1 until cell.count
            {
                triangles += sourceTriangles[cell[index].mesh]
            }

            try writer.add({ForestOrigin.x + x, ForestOrigin.z + z}, cell.toSlice())
            let bytes = (cell.capacity + crown.capacity + cover.capacity) * #sizeof(StreamCellPlacement) +
                        crowns.capacity * #sizeof(ForestCrown)
            peakCellBytes = Math.max(peakCellBytes, bytes)
            trees         += crown.count
            vegetation    += crown.count + cover.count
        }
    }

    if crownPath.count
    {
        try crownStream.flush()
        crownStream.close()
    }

    try writer.publish()
    if crownPath.count
    {
        try crownStage.commit(durable: false)
    }

    Console.printf("forest side=% cells=% cell_m=% density=% trees=% placements=% instanced_source_triangles=% peak_cell_bytes=%\n",
                   side,
                   side * side,
                   CellSize,
                   density,
                   trees,
                   vegetation,
                   triangles,
                   peakCellBytes)
}

private struct ForestView
{
    center: WorldCell
    radius: s32
    eye:    Vector3
    pixels: f32
}

private impl ForestView
{
    mtd const contains(cell: WorldCell, ring: s32 = 0)->bool
    {
        return Math.abs(cell.x - .center.x) <= .radius + ring and
               Math.abs(cell.z - .center.z) <= .radius + ring
    }

    mtd const useProxy(cell: WorldCell, alreadyProxy: bool)->bool
    {
        // Bound the near side of the cell's vegetation instead of measuring its center.
        let x    = cast(f32, cell.x - ForestOrigin.x) * CellSize
        let z    = cast(f32, cell.z - ForestOrigin.z) * CellSize
        let near = Vector3{Math.clamp(.eye.x, x - 8, x + CellSize + 8),
                           Math.clamp(.eye.y, -2, 20),
                           Math.clamp(.eye.z, z - 8, z + CellSize + 8)}
        let tolerance = alreadyProxy ? 2_f32 : 1.65_f32
        return (.eye - near).length() * tolerance >= .pixels * 0.14
    }
}

private struct ForestCell
{
    coordinate:     WorldCell
    requestedUs:    u64
    requestedFrame: s32
    request:        Streaming.Request
    positions:      Array!{StreamCellPlacement}
    registered:     [2] bool
    visible:        s32 = -1
    preparing:      s32 = -1
    logged:         bool
}

private func forestId(cell: WorldCell, level: s32)->u64 => cell.id() ^ (cast(u64, level) << 63)

func forestProxyPlacements(placements: [..] StreamCellPlacement, firstMesh: u32)
{
    for ref placement in placements
    {
        let original = placement.mesh - firstMesh
        if original < KarstMesh or original == UnderstoryMesh
        {
            let proxy = original == UnderstoryMesh ? KarstMesh : original
            placement.mesh = firstMesh + ProxyFirst + proxy
        }
    }
}

struct ForestTravel
{
    reader:     *WorldPackCellReader
    stream:     *WorldStreaming
    firstMesh:  u32
    proxies:    bool
    active:     HashTable!{u64, ForestCell}
    requests:   HashTable!{u64, u64}
    finished:   Array!{Streaming.Request}
    departures: Array!{u64}
    clock:      Time.Stopwatch
}

impl ForestTravel
{
    private mtd remove(cell: *ForestCell)
    {
        if cell.request.isValid()
        {
            .reader.cancel(cell.request)
            .requests.remove(cell.request.id())
        }

        for registered, level in cell.registered where registered
        {
            Swag.require(.stream.remove(forestId(cell.coordinate, cast(s32, level))))
        }
    }

    private mtd register(cell: *ForestCell, level: s32) fail
    {
        var placements: Array!{StreamCellPlacement}
        placements.add(cell.positions.toSlice())
        if level == 1
        {
            forestProxyPlacements(placements.toSlice(), .firstMesh)
        }

        try .stream.prefetchCell(forestId(cell.coordinate, level), cell.coordinate, #move placements)
        cell.registered[level] = true
    }

    mtd update(current, ahead: ForestView, frame: s32)->CellCounts fail
    {
        const MaxRegistrations = 24
        const MaxActivations   = 96
        var counts: CellCounts
        var activationBudget: WorldCellActivationBudget
        .departures.clear()
        for ref id, resident in .active
        {
            if not current.contains(resident.coordinate, 1) and not ahead.contains(resident.coordinate, 1)
            {
                .departures.add(deref id)
            }
        }

        for id in .departures
        {
            .remove(ref (unwrap .active.tryFind(id)).value)
            .active.remove(id)
            counts.left += 1
        }

        let start = .clock.elapsedMicroseconds()
        .finished.clear()
        .reader.pump(ref .finished)
        for request in .finished
        {
            let id       = (unwrap .requests.tryFind(request.id())).value
            let resident = ref (unwrap .active.tryFind(id)).value
            resident.positions = try .reader.take(request)
            resident.request   = {}
            .requests.remove(request.id())
        }

        counts.readUs = .clock.elapsedMicroseconds() - start
        let left   = Math.min(current.center.x - current.radius, ahead.center.x - ahead.radius) - 1
        let right  = Math.max(current.center.x + current.radius, ahead.center.x + ahead.radius) + 1
        let bottom = Math.min(current.center.z - current.radius, ahead.center.z - ahead.radius) - 1
        let top    = Math.max(current.center.z + current.radius, ahead.center.z + ahead.radius) + 1
        var registrations, activations: u32
        for phase in 2
        {
            for x in left to right
            {
                for z in bottom to top
                {
                    let coordinate = WorldCell{x, z}
                    let visible    = current.contains(coordinate)
                    if (phase == 0) != visible or
                       (not current.contains(coordinate, 1) and not ahead.contains(coordinate, 1))
                    {
                        continue
                    }

                    let id = coordinate.id()
                    if not .active.contains(id)
                    {
                        let request = try .reader.request(coordinate, visible ? 2 : 1)
                        Swag.require(request.isValid())
                        discard .requests.add(request.id(), id)
                        discard .active.add(id, {coordinate, .clock.elapsedMicroseconds(), frame, request})
                        counts.entered += 1
                    }

                    let cell     = ref (unwrap .active.tryFind(id)).value
                    let useProxy = .proxies and (visible ? current : ahead).useProxy(coordinate, cell.visible == 1)
                    let next     = useProxy ? 1 : 0
                    let nextId   = forestId(coordinate, next)
                    if cell.preparing >= 0 and (not visible or cell.preparing != next)
                    {
                        Swag.require(.stream.setVisible(forestId(coordinate, cell.preparing), false))
                        cell.preparing = -1
                    }

                    if not cell.registered[next] and
                       cell.positions.count and
                       registrations < MaxRegistrations
                    {
                        try .register(cell, next)
                        registrations += 1
                    }

                    let ready = cell.registered[next] and .stream.isReady(nextId)
                    if ready and not cell.logged
                    {
                        cell.logged = true
                        Console.printf("ready first=% frame=% cell_x=% cell_z=% elapsed_us=%\n",
                                       cell.requestedFrame,
                                       frame,
                                       x,
                                       z,
                                       .clock.elapsedMicroseconds() - cell.requestedUs)
                    }

                    if not visible
                    {
                        if cell.visible >= 0
                        {
                            Swag.require(.stream.setVisible(forestId(coordinate, cell.visible), false))
                            cell.visible = -1
                        }

                        continue
                    }

                    if ready and cell.visible != next and activations < MaxActivations
                    {
                        if .stream.prepareActivation(nextId, ref activationBudget)
                        {
                            if cell.visible >= 0
                            {
                                Swag.require(.stream.setVisible(forestId(coordinate, cell.visible), false))
                            }

                            Swag.require(.stream.setVisible(nextId, true))
                            cell.visible   = next
                            cell.preparing = -1
                            activations   += 1
                        }
                        else
                        {
                            cell.preparing = next
                        }
                    }

                    counts.visible += 1
                    counts.missing += cell.visible < 0 ? 1 : 0
                    counts.proxies += cell.visible == 1 ? 1 : 0
                }
            }
        }

        return counts
    }
}

private func forestCamera(view: u32, x: f32, radius: s32)->OrbitCamera
{
    let reach = cast(f32, radius) * CellSize
    if view == 0
    {
        var camera = OrbitCamera{distance: 9, sceneRadius: reach * 1.25, nearClip: 0.12,
                                 yaw: Angle.fromDegrees(-80), pitch: Angle.fromDegrees(-2),
                                 verticalFov: Angle.fromDegrees(52)}
        camera.target = Vector3{x, 2.45, 12} - camera.axes().back * camera.distance
        return camera
    }

    return {target: {x, 0, 12}, distance: reach * (view == 1 ? 0.72 : 0.96),
            yaw: Angle.fromDegrees(26), pitch: Angle.fromDegrees(view == 1 ? 57 : 78),
            sceneRadius: reach * 1.8, nearClip: view == 1 ? 0.5 : 2,
            verticalFov: Angle.fromDegrees(49)}
}

private func forestView(view: u32, window: u32, x, height: f32)->ForestView
{
    let kind   = view == 3 ? 0 : view
    let radius = cast(s32, window << kind)
    let camera = forestCamera(kind, x, radius)
    return {{ForestOrigin.x + Math.floorS32(x / CellSize), ForestOrigin.z}, radius,
            camera.position(), height * 0.5 / camera.halfHeightAt(1)}
}

func runForest(vulkan: *VulkanDevice, renderer: *Renderer, world: *RenderWorld, target: TargetHandle, travel: *ForestTravel, output: string, options: *const Options) fail
{
    let window = options.forestWindow
    if not window or
       window > 12 or
       options.forestSide / 2 <= window * 4 + 2 or
       options.forestFrames < 4 or
       options.forestFrames > 360 or
       not options.meshBudgetMiB or
       not options.imageBudgetMiB
    {
        fail Errors.BadParameterError{"Forest replay needs room for its three nested windows, 4 to 360 frames per view and positive budgets"}
    }

    let device: IDevice = vulkan
    travel.clock.start()
    try travel.stream.setGridOrigin(ForestOrigin, CellSize)
    renderer.setMeshMemoryBudget(cast(u64, options.meshBudgetMiB) * 1024 * 1024)
    renderer.setImageMemoryBudget(cast(u64, options.imageBudgetMiB) * 1024 * 1024)
    renderer.settings.autoExposure.enabled    = false
    renderer.settings.toneMapper              = .AgxPunchy
    renderer.settings.exposure                = {0.92}
    renderer.settings.shadows.virtual.enabled = false
    renderer.settings.shadows.atlasSize       = 2048
    renderer.settings.shadows.cascadeSize     = 1024
    renderer.settings.shadows.cascadeCount    = 2
    renderer.settings.shadows.cascadeDistance = 150 * cast(f32, window)
    renderer.setMeshShadowLevelError(4)

    let firstRadius = cast(s32, window)
    let height      = cast(f32, options.height)
    let initial     = forestView(0, window, 12, height)
    let firstMove   = forestView(0, window, 36, height)
    var camera      = forestCamera(0, 12, firstRadius)
    var warm        = 0_u32
    var firstReady  = 0_u64
    let warmLimit   = options.warmFrames + 60
    for frame in warmLimit
    {
        let cells = try travel.update(initial, firstMove, cast(s32, frame) - cast(s32, warmLimit))
        try renderer.render(world, camera, target, Background)
        warm += 1
        if not firstReady and not cells.missing
        {
            firstReady = travel.clock.elapsedMicroseconds()
        }

        if warm >= options.warmFrames and
           firstReady and
           renderer.meshStreamingStats().drawnTriangles > 0
        {
            break
        }
    }

    Swag.require(firstReady, "The first forest window did not become drawable")
    Console.printf("warm frames=% first_ready_us=% visible_placements=%\n", warm, firstReady, world.instanceCount())
    let motion  = cast(u32, ViewNames.count) * options.forestFrames
    let stop    = warm + motion
    let timings = Memory.new!{Array!{FrameStats}}()
    defer Memory.delete(timings)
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

    var timer: Time.Stopwatch
    var globalFrame = 0_u32
    for name, viewIndex in ViewNames
    {
        let view         = cast(u32, viewIndex)
        let radius       = cast(s32, window << (view == 3 ? 0 : view))
        let movingFrames = Math.max(2_u32, options.forestFrames / 2)
        let nextView     = Math.min(view + 1, 3)
        let lookAhead    = forestView(nextView, window, view % 2 == 0 ? 36 : 12, height)
        Console.printf("view name=% first=% count=% radius=%\n", name, globalFrame, options.forestFrames, radius)
        for frame in options.forestFrames
        {
            let t = cast(f32, Math.min(frame, movingFrames - 1)) / (movingFrames - 1)
            let x = 12 + CellSize * (view % 2 == 0 ? t : 1 - t)
            camera = forestCamera(view == 3 ? 0 : view, x, radius)
            timer.restart()
            let cells = try travel.update(forestView(view, window, x, height), lookAhead, cast(s32, globalFrame))
            if options.wind
            {
                try world.setWindTime(cast(f64, globalFrame) * FramePacing.FrameSeconds)
            }

            let update = timer.elapsedMicroseconds()
            try renderer.render(world, camera, target, Background)
            reportSample(vulkan, renderer, globalFrame, x, cells, world.instanceCount(), update, timer.elapsedMicroseconds())
            globalFrame += 1
        }

        if options.forestCapture
        {
            let image = try Prism.readTarget(device, target)
            try image.save(Format.toString("%-%.png", output, name))
        }

        Console.printf("view_end name=% eye_y=% distance=%\n", name, camera.position().y, camera.distance)
    }

    let before = renderer.meshStreamingStats()
    let images = renderer.imageStreamingStats().resident
    travel.stream.clear()
    for _ in 6
    {
        try renderer.render(world, camera, target, Background)
    }

    for ref stats in deref timings
    {
        reportGpu(stats)
    }

    reportFinish(vulkan, renderer, motion, timings.count, world.instanceCount(), before, images)
}
