#global internal

using Core, Core.Math, Core.Math.Geometry, Prism, Pixel

const FinestLevel = 2
private const CoarsestLevel    = 5
const HorizonViews: [3] string = ["approach", "panorama", "horizon"]

struct HorizonNode
{
    error:  f32
    region: u32
    visible, registered, wanted, pinned: bool
}

struct HorizonCut
{
    stream:               *WorldStreaming
    origin:               WorldCell
    side, firstMesh, top: u32
    offsets:              [CoarsestLevel + 1] u32
    nodes:                Array!{HorizonNode}
    requested:            Array!{u32}
    visible:              Array!{u32}
    pinned:               Array!{u32}
    regionPending:        Array!{bool}
    covered:              u32
    fine:                 bool
    nearFrustum:          Frustum3
    aspect:               f32
}

impl HorizonCut
{
    mtd read(side: u32, mount: WorldPackMount, path: string) fail
    {
        .side      = side
        .firstMesh = mount.firstMesh
        .origin    = {ForestOrigin.x - cast(s32, side / 2), ForestOrigin.z - cast(s32, side / 2)}
        let errors = try File.readAllBytes(Format.toString("%.lod", path))
        var count  = 0_u32
        for level in FinestLevel to CoarsestLevel
        {
            let tiles = side >> level
            if not tiles
            {
                break
            }

            .top  = cast(u32, level)
            .offsets[level] = count
            count += tiles * tiles
        }

        if errors.count != count * #sizeof(f32) or mount.meshCount != count + 1
        {
            fail Errors.InvalidFormatError{"the canopy catalog and its level errors disagree"}
        }

        .nodes.resize(count)
        let roots = side >> .top
        .regionPending.resize(roots * roots)
        for level in FinestLevel to .top
        {
            let width = side >> level
            let shift = .top - level
            for local in width * width
            {
                let index = .offsets[level] + local
                let node  = ref .nodes[index]
                node.region = cast(u32, ((local / width) >> shift) * roots + ((local % width) >> shift))
                Memory.copy(ref node.error, errors.storage() + index * #sizeof(f32), #sizeof(f32))
                if not Math.isFinite(node.error) or node.error < 0
                {
                    fail Errors.InvalidFormatError{"the canopy catalog has an invalid level error"}
                }
            }
        }
    }

    mtd select(level, x, z: u32, eye: Vector3, pixels, tolerance: f32)
    {
        let width      = .side >> level
        let index      = .offsets[level] + x * width + z
        let meters     = cast(f32, (1_u32 << level) * CellSize)
        let left       = cast(f32, x) * meters
        let front      = cast(f32, z) * meters
        let nearest    = Vector3{Math.clamp(eye.x, left, left + meters), Math.clamp(eye.y, -5, 25), Math.clamp(eye.z, front, front + meters)}
        let distance   = Math.max(1, (eye - nearest).length())
        let hysteresis = .nodes[index].visible ? 1.15_f32 : 0.85_f32

        // Keep nearby off-screen casters detailed. A remote node outside the view
        // still covers its region, but need not compete with foreground reads.
        var refine = true
        if .aspect > 0 and distance > 192
        {
            refine = .nearFrustum.intersects({{left - 8, -8, front - 8},
                                              {left + meters + 8, 29, front + meters + 8}})
        }

        if level > FinestLevel and
           (.fine or
            .nodes[index].pinned or
            (refine and .nodes[index].error * pixels > distance * tolerance * hysteresis))
        {
            for i in 2
            {
                for j in 2
                {
                    .select(level - 1, x * 2 + cast(u32, i), z * 2 + cast(u32, j), eye, pixels, tolerance)
                }
            }

            return
        }

        .nodes[index].wanted = true
        .requested.add(index)
    }

    mtd pinFine(index: u32)
    {
        var width = .side >> FinestLevel
        var x     = index / width
        var z     = index % width
        for level in FinestLevel until .top
        {
            width /= 2
            x     /= 2
            z     /= 2
            let parent = .offsets[level + 1] + x * width + z
            if not .nodes[parent].pinned
            {
                .nodes[parent].pinned = true
                .pinned.add(parent)
            }
        }
    }

    mtd clearPins()
    {
        for index in .pinned
        {
            .nodes[index].pinned = false
        }

        .pinned.clear()
    }

    mtd const nodeLevel(index: u32)->u32
    {
        var level = .top
        while index < .offsets[level]
        {
            level -= 1
        }

        return level
    }

    mtd const nodeCell(index: u32)->HlodCell
    {
        let level = .nodeLevel(index)
        let tiles = .side >> level
        let local = index - .offsets[level]
        let first = WorldCell{.origin.x + cast(s32, (local / tiles) << level),
                              .origin.z + cast(s32, (local % tiles) << level)}
        var result = HlodCell{first, cast(u8, level)}
        result.placements.add({.firstMesh + index, Matrix4x4.createIdentity()})
        return result
    }

    mtd request(index: u32) fail
    {
        let tile = .nodeCell(index)
        try .stream.prefetchHlod(cast(u64, index) + 1, ref tile)
        .nodes[index].registered = true
    }

    mtd update(camera: OrbitCamera, height: u32, tolerance: f32)->CellCounts fail
    {
        const RequestsPerFrame = 128
        var counts: CellCounts
        let root = .offsets[.top]

        // Keep the roots available for both initial coverage and zooming back out.
        var rootsReady = true
        for index in root until .nodes.count
        {
            if not .nodes[index].registered
            {
                try .request(cast(u32, index))
                counts.entered += 1
            }

            rootsReady = rootsReady and .stream.isReady(index + 1)
        }

        if rootsReady and .visible.isEmpty()
        {
            for index in root until .nodes.count
            {
                Swag.require(.stream.setVisible(index + 1, true))
                .nodes[index].visible = true
                .visible.add(cast(u32, index))
            }

            .covered = .side * .side
        }

        for ref node in .nodes
        {
            node.wanted = false
        }

        .requested.clear()
        if .aspect > 0
        {
            .nearFrustum = Frustum3.fromMatrix(camera.viewMatrix().multiplied(camera.projectionMatrix(.aspect)))
        }

        let eye    = camera.position()
        let pixels = cast(f32, height) * 0.5 / camera.halfHeightAt(1)
        for x in .side >> .top
        {
            for z in .side >> .top
            {
                .select(.top, cast(u32, x), cast(u32, z), eye, pixels, tolerance)
            }
        }

        .regionPending.fill(false)
        var pending = 0_u32
        for index in .requested
        {
            let key  = cast(u64, index) + 1
            let node = ref .nodes[index]
            if not node.registered and counts.entered < RequestsPerFrame
            {
                try .request(index)
                counts.entered += 1
            }

            if not node.registered or not .stream.isReady(key)
            {
                .regionPending[node.region] = true
                pending += 1
            }
        }

        // A root region swaps only when its whole replacement can draw. Keep other
        // regions moving even if a separate atlas or geometry request is still in flight.
        if not .visible.isEmpty()
        {
            var kept: u64
            for index in .visible
            {
                let node = ref .nodes[index]
                if not node.wanted and not .regionPending[node.region]
                {
                    Swag.require(.stream.setVisible(cast(u64, index) + 1, false))
                    node.visible = false
                }
                else
                {
                    .visible[kept] = index
                    kept += 1
                }
            }

            .visible.resize(kept)
            for index in .requested where not .nodes[index].visible and not .regionPending[.nodes[index].region]
            {
                Swag.require(.stream.setVisible(cast(u64, index) + 1, true))
                .nodes[index].visible = true
                .visible.add(index)
            }

            var covered: u32
            for index in .visible
            {
                covered += 1_u32 << (2 * .nodeLevel(index))
            }

            Swag.require(covered == .side * .side, "the canopy cut does not cover the forest")
            .covered = covered
        }

        for index in root
        {
            let node = ref .nodes[index]
            if node.registered and not node.visible and not node.wanted
            {
                Swag.require(.stream.remove(index + 1))
                node.registered = false
                counts.left     += 1
            }
        }

        counts.visible = cast(u32, .requested.count)
        counts.missing = pending
        counts.proxies = cast(u32, .visible.count)
        return counts
    }
}

private func horizonCamera(side, view: u32, travel: f32)->OrbitCamera
{
    let span     = cast(f32, side * CellSize)
    let middle   = span * 0.5
    let distance = view == 0 ? 0.42_f32 : view == 1 ? 0.87_f32 : 1.65_f32
    return {target: {middle + travel * span * 0.06, 0, middle}, distance: span * distance,
            yaw: Angle.fromDegrees(26 + travel * 14), pitch: Angle.fromDegrees(view == 0 ? 29 : view == 1 ? 34 : 24),
            sceneRadius: span, nearClip: 5, verticalFov: Angle.fromDegrees(56)}
}

private func showHorizonJunction(device: IDevice, renderer: *Renderer, world: *RenderWorld, target: TargetHandle, cut: *HorizonCut, output: string, options: *const Options) fail
{
    let pack  = try WorldPack.open(options.horizonDetail.toString())
    let mount = try cut.stream.mountPack(ref pack)
    Swag.require(mount.meshCount == ProxyFirst + ProxyCount, "the junction needs the catalog with tree proxies")
    var reader: WorldPackCellReader
    reader.open(ref pack, mount.firstMesh)
    const Width        = 1_u32 << FinestLevel
    const FirstChildId = 1_u64 << 32
    var requests: [Width * Width] Streaming.Request
    var children: [Width * Width] u64
    for x in Width
    {
        for z in Width
        {
            let index = x * Width + z
            requests[index] = try reader.request({ForestOrigin.x + cast(s32, x), ForestOrigin.z + cast(s32, z)}, 1)
            children[index] = FirstChildId + index
        }
    }

    let middle = cast(f32, (cut.side + Width) * CellSize) * 0.5
    let camera = OrbitCamera{target: {middle, 3, middle}, distance: 94, yaw: Angle.fromDegrees(28),
                             pitch: Angle.fromDegrees(20), verticalFov: Angle.fromDegrees(57),
                             sceneRadius: cast(f32, cut.side * CellSize), nearClip: 0.5}
    let tile    = cut.side / (2 * Width)
    let proxy   = cut.offsets[FinestLevel] + tile * (cut.side / Width) + tile
    let proxyId = cast(u64, proxy) + 1
    var finished:   Array!{Streaming.Request}
    var placements: u64
    var ready   = false
    renderer.setMeshLevelError(8)
    for _ in 180
    {
        finished.clear()
        reader.pump(ref finished)
        for request in finished
        {
            let index = Slice.findLinear(requests, request)
            Swag.require(index < requests.count)
            let coordinate = WorldCell{ForestOrigin.x + cast(s32, index / Width), ForestOrigin.z + cast(s32, index % Width)}
            var positions  = try reader.take(request)
            placements += positions.count
            forestProxyPlacements(positions.toSlice(), mount.firstMesh)
            try cut.stream.prefetchCell(children[index], coordinate, #move positions)
        }

        let cells = try cut.update(camera, options.height, options.horizonError)
        ready = not cells.missing and cut.nodes[proxy].visible
        for child in children where ready
        {
            ready = cut.stream.isReady(child)
        }

        if ready
        {
            break
        }

        try renderer.render(world, camera, target, Background)
    }

    Swag.require(ready, "the canopy tile and its detailed children did not become ready")
    var detailed = false
    var child: u64
    let entries = WorldCellActivationBudget{}.placements
    for frame in 180 + placements / entries * 2
    {
        var activation: WorldCellActivationBudget
        while child < children.count and cut.stream.prepareActivation(children[child], ref activation)
        {
            child += 1
        }

        if child == children.count
        {
            detailed = cut.stream.advanceDetail(proxyId, children, true, FramePacing.FrameSeconds, 0.12)
        }

        if options.wind
        {
            try world.setWindTime(cast(f64, frame) * FramePacing.FrameSeconds)
        }

        try renderer.render(world, camera, target, Background)
        if detailed
        {
            break
        }
    }

    Swag.require(detailed and world.instanceCount() == placements + cut.visible.count,
                 "the detailed forest did not replace its canopy tile")
    for _ in 3
    {
        try renderer.render(world, camera, target, Background)
    }

    if options.forestCapture
    {
        let image = try Prism.readTarget(device, target)
        try image.save(Format.toString("%-junction.png", output))
    }

    Console.printf("junction cells=% placements=% horizon_nodes=%\n", children.count, placements, cut.visible.count - 1)
}

func runHorizon(vulkan: *VulkanDevice, renderer: *Renderer, world: *RenderWorld, target: TargetHandle, stream: *WorldStreaming, mount: WorldPackMount, packPath, output: string, options: *const Options) fail
{
    let side   = options.forestSide
    let frames = options.forestFrames
    if side < 16 or
       side > 128 or
       side & (side - 1) != 0 or
       frames < 4 or
       frames > 360 or
       not Math.isFinite(options.horizonError) or
       options.horizonError <= 0
    {
        fail Errors.BadParameterError{"the canopy replay needs a power-of-two world, positive error, and 4 to 360 frames per view"}
    }

    var cut = HorizonCut{stream: stream, fine: options.horizonFine}
    try cut.read(side, mount, packPath)
    try stream.setGridOrigin(cut.origin, CellSize)
    const GroundId = Swag.U64.Max
    var ground = HlodCell{origin: cut.origin}
    ground.placements.add({mount.firstMesh + mount.meshCount - 1, Matrix4x4.createIdentity()})
    try stream.prefetchHlod(GroundId, ref ground)
    renderer.setMeshMemoryBudget(cast(u64, options.meshBudgetMiB) << 20)
    renderer.setImageMemoryBudget(cast(u64, options.imageBudgetMiB) << 20)
    renderer.settings.autoExposure.enabled    = false
    renderer.settings.toneMapper              = .AgxPunchy
    renderer.settings.exposure                = {0.92}
    renderer.settings.shadows.virtual.enabled = false
    renderer.settings.shadows.atlasSize       = 2048
    renderer.settings.shadows.cascadeSize     = 1024
    renderer.settings.shadows.cascadeCount    = 2
    renderer.setMeshShadowLevelError(4)
    if options.wind
    {
        try world.setWind({velocity: {3, 0, 1.65}, gustSpeed: 2.6, gustPeriod: 2.8, gustWavelength: 23})
    }

    var forestPack: WorldPack
    var forest:     HorizonForest
    let movingForest = options.horizonForest != 0
    if movingForest
    {
        forestPack = try WorldPack.open(options.horizonDetail.toString())
        try forest.open(ref cut, ref forestPack, options)
        cut.aspect = cast(f32, options.width) / cast(f32, options.height)
        renderer.setMeshLevelError(8)
    }

    var warm   = 0_u32
    var camera = movingForest ? forestCamera(side, 0, 0) : horizonCamera(side, 0, 0)
    var warmClock: Time.Stopwatch
    warmClock.start()
    for _ in options.warmFrames + 180
    {
        let cells = try cut.update(camera, options.height, options.horizonError)
        if stream.isReady(GroundId)
        {
            Swag.require(stream.setVisible(GroundId, true))
        }

        try renderer.render(world, camera, target, Background)
        warm += 1
        if warm >= options.warmFrames and
           not cells.missing and
           world.instanceCount() == cut.visible.count + 1 and
           renderer.meshStreamingStats().drawnTriangles
        {
            break
        }
    }

    Swag.require(cut.covered == side * side and
                 world.instanceCount() == cut.visible.count + 1 and
                 renderer.meshStreamingStats().drawnTriangles,
                 "the first canopy cut did not become drawable")
    Console.printf("warm frames=% first_ready_us=% visible_placements=%\n", warm, warmClock.elapsedMicroseconds(), world.instanceCount())
    let motion  = cast(u32, HorizonViews.count) * frames
    let stop    = warm + motion
    let timings = Memory.new!{Array!{FrameStats}}()
    defer Memory.delete(timings)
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

    var timer:  Time.Stopwatch
    var number = 0_u32
    let device: IDevice = vulkan
    for name, view in HorizonViews
    {
        Console.printf("view name=% first=% count=%\n", name, number, frames)
        let travelFrames = Math.max(2_u32, frames / 2)
        for frame in frames
        {
            let travel = cast(f32, Math.min(frame, travelFrames - 1)) / (travelFrames - 1)
            let leg    = cast(u32, view)
            camera = movingForest ? forestCamera(side, leg, travel) : horizonCamera(side, leg, travel)
            timer.restart()
            if movingForest
            {
                let next = Math.min(1_f32, travel + 6.0_f32 / cast(f32, travelFrames - 1))
                try forest.plan(ref cut, camera, forestCamera(side, leg, next))
            }

            var cells = try cut.update(camera, options.height, options.horizonError)
            if movingForest
            {
                try forest.advance(ref cut, ref cells, camera)
                forest.report(ref cut, number, world.instanceCount())
            }

            if options.wind
            {
                try world.setWindTime(cast(f64, number) * FramePacing.FrameSeconds)
            }

            let update = timer.elapsedMicroseconds()
            try renderer.render(world, camera, target, Background)
            reportSample(vulkan, renderer, number, camera.position().x, cells, world.instanceCount(), update, timer.elapsedMicroseconds())
            number += 1
        }

        if options.forestCapture
        {
            let image = try Prism.readTarget(device, target)
            try image.save(Format.toString("%-%.png", output, name))
        }

        Console.printf("view_end name=% eye_y=% distance=% cells=%\n", name, camera.position().y, camera.distance, cut.covered)
    }

    if not movingForest and not options.horizonImpostors.isEmpty()
    {
        try showImpostorJunction(device, renderer, world, target, ref cut, output, options)
    }
    else if not movingForest and not options.horizonDetail.isEmpty()
    {
        try showHorizonJunction(device, renderer, world, target, ref cut, output, options)
    }

    let before = renderer.meshStreamingStats()
    let images = renderer.imageStreamingStats().resident
    stream.clear()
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
