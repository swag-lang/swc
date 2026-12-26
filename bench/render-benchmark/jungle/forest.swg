#global internal

using Core, Core.Math, Prism, Pixel

private const ForestOrigin = WorldCell{5_000_000, -5_000_000}
private const GroundPeriod = 4
private const GroundCount  = GroundPeriod * GroundPeriod
private const ViewNames: [4] string = ["ground", "canopy", "panorama", "return"]

func cookForest(catalogPath, packPath: string, side: u32, density: f32) fail
{
    if side < 16 or side > 128 or side % 2 != 0 or not (density > 0 and density <= 4)
    {
        fail Errors.BadParameterError{"Forest cook needs an even side from 16 to 128 cells and a density scale in (0, 4]"}
    }

    let glb   = try File.readAllBytes(catalogPath)
    let scene = try Scene.load(catalogPath, {deferImageFiles: true})
    if scene.meshes.count != PrototypeCount + GroundCount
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

    var cells:      Array!{WorldPack.Cell}
    var placements: Array!{Array!{StreamCellPlacement}}

    // Reserve all owners before handing out slices of the cell payloads.
    cells.reserve(side * side)
    placements.resize(side * side)
    var trees, vegetation, triangles: u64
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
            let cell    = ref placements[cells.count]
            cell.add({PrototypeCount + tile, Matrix4x4.createIdentity()})
            cell.add(crown.toSlice())
            cell.add(cover.toSlice())
            for index in 1 until cell.count
            {
                triangles += sourceTriangles[cell[index].mesh]
            }

            cells.add({{ForestOrigin.x + x, ForestOrigin.z + z}, cell.toSlice()})
            trees      += crown.count
            vegetation += crown.count + cover.count
        }
    }

    try WorldPack.write(packPath, glb.toSlice(), cells.toSlice())
    Console.printf("forest side=% cells=% cell_m=% density=% trees=% placements=% instanced_source_triangles=%\n",
                   side,
                   cells.count,
                   CellSize,
                   density,
                   trees,
                   vegetation,
                   triangles)
}

private struct ForestCell
{
    coordinate:     WorldCell
    requestedUs:    u64
    requestedFrame: s32
    ready:          bool
}

struct ForestTravel
{
    pack:       *const WorldPack
    stream:     *WorldStreaming
    firstMesh:  u32
    active:     HashTable!{u64, ForestCell}
    departures: Array!{u64}
    clock:      Time.Stopwatch
}

impl ForestTravel
{
    mtd update(center: WorldCell, radius: s32, frame: s32)->CellCounts fail
    {
        let reach = radius + 1
        var counts: CellCounts
        .departures.clear()
        for ref id, resident in .active
        {
            let x = resident.coordinate.x - center.x
            let z = resident.coordinate.z - center.z
            if Math.abs(x) > reach or Math.abs(z) > reach
            {
                .departures.add(deref id)
            }
        }

        for id in .departures
        {
            Swag.require(.stream.remove(id))
            .active.remove(id)
            counts.left += 1
        }

        for x in -reach to reach
        {
            for z in -reach to reach
            {
                let cell    = WorldCell{center.x + x, center.z + z}
                let id      = cell.id()
                let visible = Math.abs(x) <= radius and Math.abs(z) <= radius
                if not .active.contains(id)
                {
                    let start     = .clock.elapsedMicroseconds()
                    var positions = try .pack.loadCell(cell, .firstMesh)
                    counts.readUs += .clock.elapsedMicroseconds() - start
                    Swag.require(positions.count > 1, "The forest cell has no placement payload")
                    try .stream.prefetchCell(cell, #move positions)
                    discard .active.add(id, {cell, start, frame, false})
                    counts.entered += 1
                }

                let resident = unwrap .active.tryFind(id)
                if not resident.value.ready and .stream.isReady(id)
                {
                    resident.value.ready = true
                    Console.printf("ready first=% frame=% cell_x=% cell_z=% elapsed_us=%\n",
                                   resident.value.requestedFrame,
                                   frame,
                                   cell.x,
                                   cell.z,
                                   .clock.elapsedMicroseconds() - resident.value.requestedUs)
                }

                Swag.require(.stream.setVisible(id, visible and resident.value.ready))
                if visible
                {
                    counts.visible += 1
                    counts.missing += resident.value.ready ? 0 : 1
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
    renderer.settings.autoExposure.enabled = false
    renderer.settings.toneMapper = .AgxPunchy
    renderer.settings.exposure   = {0.92}

    let firstRadius = cast(s32, window)
    var camera      = forestCamera(0, 12, firstRadius)
    var warm        = 0_u32
    var firstReady  = 0_u64
    let warmLimit   = options.warmFrames + 60
    for frame in warmLimit
    {
        let cells = try travel.update(ForestOrigin, firstRadius, cast(s32, frame) - cast(s32, warmLimit))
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
        Console.printf("view name=% first=% count=% radius=%\n", name, globalFrame, options.forestFrames, radius)
        for frame in options.forestFrames
        {
            let t     = cast(f32, Math.min(frame, movingFrames - 1)) / (movingFrames - 1)
            let x     = 12 + CellSize * (view % 2 == 0 ? t : 1 - t)
            let focus = WorldCell{ForestOrigin.x + Math.floorS32(x / CellSize), ForestOrigin.z}
            camera = forestCamera(view == 3 ? 0 : view, x, radius)
            timer.restart()
            let cells = try travel.update(focus, radius, cast(s32, globalFrame))
            if options.wind
            {
                try world.setWindTime(cast(f64, globalFrame) * FramePacing.FrameSeconds)
            }

            let update = timer.elapsedMicroseconds()
            try renderer.render(world, camera, target, Background)
            reportSample(vulkan, renderer, globalFrame, x, cells, world.instanceCount(), update, timer.elapsedMicroseconds())
            globalFrame += 1
        }

        let image = try device.readTarget(target)
        try image.save(Format.toString("%-%.png", output, name))
        Console.printf("view_end name=% eye_y=% distance=%\n", name, camera.position().y, camera.distance)
    }

    let before = renderer.meshStreamingStats()
    let images = renderer.imageStreamingStats().resident
    travel.stream.clear()
    for 6
    {
        try renderer.render(world, camera, target, Background)
    }

    for ref stats in deref timings
    {
        reportGpu(stats)
    }

    reportFinish(vulkan, renderer, motion, timings.count, world.instanceCount(), before, images)
}
