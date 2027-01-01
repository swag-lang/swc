#global internal

using Core, Core.Math, Prism

private const FlightCell = 32_u32
private const FlightRoot = 5_u8
private const FlightOrigin = WorldCell{-8_000_000, 8_000_000}
private const FlightTiles = 120_u32
private const FlightTerrainMaterial = 4_u32
private const FlightGeometry = 28_u64 * 1024 * 1024
private const FlightTextures = 8_u64 * 1024 * 1024

private func flightChannel(z: f32)->f32 => 492 + 58 * Math.sin(z * 0.0065) + 22 * Math.sin(z * 0.018)

// A glacial trough with rock ribs across the slopes and a low moraine on the eastern bank.
private func flightElevation(x, z: f32)->f32
{
    let bank     = Math.abs(x - flightChannel(z))
    let profile  = ramp(52, 420, bank)
    let warped   = z + 42 * (noise(x * 0.006, z * 0.009, 711) - 0.5)
    let spur     = ridge(x * 0.0039, warped * 0.0044, 701)
    let talus    = 44 * ridge(x * 0.032, warped * 0.017, 737) * ramp(145, 275, bank)
    let moraine  = 12 * detail(x * 0.027, z * 0.021, 793) * ramp(18, 106, bank)
    let knolls   = 3.2 * (detail(x * 0.16, z * 0.13, 809) - 0.5) * ramp(5, 65, bank)
    return 40 + 0.045 * z + (200 + 260 * spur) * profile + talus + moraine + knolls
}

private func flightRelief(x, z: f32, spacing: f64)->f32
{
    let step = cast(f32, spacing)
    return 3.2 * reliefBand(step, 28) * (ridge(x / 23, z / 32, 832) - 0.5) +
           0.72 * reliefBand(step, 7) * (detail(x / 7, z / 6, 881) - 0.5) +
           0.21 * reliefBand(step, 2.8) * (noise(x / 2.8, z / 2.8, 911) - 0.5)
}

private func flightSample(wx, wz: f64)->TerrainSample
{
    let x        = cast(f32, wx - cast(f64, FlightOrigin.x) * FlightCell)
    let z        = cast(f32, wz - cast(f64, FlightOrigin.z) * FlightCell)
    let elevation = flightElevation(x, z)
    let dx       = (flightElevation(x + 2, z) - flightElevation(x - 2, z)) * 0.25
    let dz       = (flightElevation(x, z + 2) - flightElevation(x, z - 2)) * 0.25
    let slope    = Math.sqrt(dx * dx + dz * dz)
    let patches  = detail(x * 0.032, z * 0.024, 921)
    let bank     = Math.abs(x - flightChannel(z))
    let rock     = ramp(0.54, 1.25, slope + 0.65 * (patches - 0.5))
    let snow     = ramp(282, 450, elevation - 90 * slope + 77 * patches + 34 * dz)
    let gravel   = Math.max(1 - ramp(16, 51, bank), ramp(0.38, 0.76, patches))
    let exposed  = (1 - snow) * rock
    let covered  = (1 - snow) * (1 - rock)
    return {height: elevation, weights: {covered * (1 - gravel), covered * gravel, exposed, snow}}
}

private func flightDisplacement(wx, wz, spacing: f64)->f32
{
    let x = cast(f32, wx - cast(f64, FlightOrigin.x) * FlightCell)
    let z = cast(f32, wz - cast(f64, FlightOrigin.z) * FlightCell)
    return flightRelief(x, z, spacing)
}

private func flightHeight(x, z: f32)->f32
{
    func vertex(x, z: f32)->f32 => flightElevation(x, z) + flightRelief(x, z, 1)
    let x0 = Math.floor(x)
    let z0 = Math.floor(z)
    let u  = x - x0
    let v  = z - z0
    let b  = vertex(x0 + 1, z0)
    let c  = vertex(x0, z0 + 1)
    if u + v <= 1
    {
        return vertex(x0, z0) * (1 - u - v) + b * u + c * v
    }

    return vertex(x0 + 1, z0 + 1) * (u + v - 1) + b * (1 - v) + c * (1 - u)
}

private func flightByte(x: f32)->u8 => cast(u8, 255 * Math.clamp(x, 0, 1))

// Periodic textures keep the same material at the edge of two tiles. The four materials have
// different amplitudes and characteristic sizes, from fine snow crystals to broken slate.
private func flightGrain(x, z: f32, layer: s32)->f32
{
    let phase = cast(f32, layer) * 13.0
    let low   = periodicNoise(x / 32, z / 32, 8, 911 + layer * 11)
    let clast = periodicNoise(x / 8 + phase, z / 8, 32, 1021 + layer * 31)
    let fine  = periodicNoise(x / 2, z / 2 + phase, 128, 1201 + layer * 41)
    if layer == 1
    {
        return 0.12 * low + 0.76 * ramp(0.29, 0.80, clast) + 0.12 * fine
    }

    if layer == 2
    {
        let lamina = 0.5 + 0.5 * Math.sin((z / 256 * 32 + low * 1.7 + x / 256 * 3) * Math.ConstF32.TwoPi)
        return 0.28 * low + 0.44 * lamina + 0.19 * clast + 0.09 * fine
    }

    return 0.47 * low + 0.26 * clast + 0.27 * fine
}

private func addFlightLayer(scene: *Scene, output: string, layer: s32) fail
{
    const Side = 256
    let stem = Format.toString("matter-%", layer)
    let colorPath  = Path.combine(output, Format.toString("%-albedo.png", stem))
    let normalPath = Path.combine(output, Format.toString("%-normal.png", stem))
    let lobePath   = Path.combine(output, Format.toString("%-height-roughness.png", stem))
    let colors: [4] Vector3 = [{0.39, 0.45, 0.23}, {0.52, 0.43, 0.32}, {0.44, 0.42, 0.39}, {0.82, 0.86, 0.90}]
    let rough:  [4] f32 = [0.93, 0.82, 0.69, 0.62]
    let relief: [4] f32 = [1.35, 2.45, 1.77, 0.49]
    if not File.exists(colorPath) or not File.exists(normalPath) or not File.exists(lobePath)
    {
        var albedo, normals, lobes: Array!{u8}
        for row in Side
        {
            let z = cast(f32, row)
            for column in Side
            {
                let x = cast(f32, column)
                let g = flightGrain(x, z, layer)
                let tint  = colors[layer] * (layer == 3 ? blend(0.85, 1.14, g) : blend(0.57, 1.37, g))
                let nx    = relief[layer] * (flightGrain(x - 1, z, layer) - flightGrain(x + 1, z, layer))
                let nz    = relief[layer] * (flightGrain(x, z - 1, layer) - flightGrain(x, z + 1, layer))
                let n     = Vector3{nx, nz, 1}.normalized()
                albedo.add([flightByte(tint.x), flightByte(tint.y), flightByte(tint.z), 255_u8])
                normals.add([flightByte(0.5 + 0.5 * n.x), flightByte(0.5 + 0.5 * n.y), flightByte(0.5 + 0.5 * n.z), 255_u8])
                lobes.add([flightByte(g), flightByte(rough[layer] + 0.23 * (0.5 - g)), 0_u8, 255_u8])
            }
        }

        try Pixel.Image.create(Side, Side, .RGBA8, albedo.toSlice()).save(colorPath)
        try Pixel.Image.create(Side, Side, .RGBA8, normals.toSlice()).save(normalPath)
        try Pixel.Image.create(Side, Side, .RGBA8, lobes.toSlice()).save(lobePath)
    }

    let paths: [3] string = [colorPath, normalPath, lobePath]
    let slots: [3] TextureSlot = [.BaseColor, .Normal, .MetallicRoughness]
    let repeats: [4] f32 = [4, 4, 1, 2]
    var material = Material{metallic: 0, roughness: 1}
    for path, i in paths
    {
        let image = cast(u32, scene.images.count)
        let file  = try File.info(path)
        let scale = repeats[layer]
        material.setTexture(slots[i], {texture: cast(u32, scene.textures.count), transform: {scale: {scale, scale}}})
        scene.images.add(Pixel.Image{})
        scene.imageFiles.add(ImageFile{path: String.from(path), size: file.size})
        scene.textures.add(Texture{image: image})
    }

    scene.materials.add(material)
}

private func flightCamera(t: f32)->OrbitCamera
{
    let travel = ramp(0, 1, t)
    let x      = blend(685, 533.3, travel)
    let z      = blend(1204, 836.5, travel)
    let height = 1.55 + 258 * (1 - travel) * (1 - travel)
    let near   = ramp(0.02, 0.94, t)
    let dx     = blend(-220, -8.5, near)
    let dz     = blend(-550, -16.8, near)
    let eye    = Vector3{x, flightHeight(x, z) + height, z}
    let look   = Vector3{x + dx, flightHeight(x + dx, z + dz) + blend(138, 0.1, near), z + dz}
    let back   = eye - look
    let length = back.length()
    return {target: look, distance: length, yaw: Angle.fromRadians(Math.atan2(back.x, back.z)),
            pitch: Angle.fromRadians(Math.asin(back.y / length)), verticalFov: Angle.fromDegrees(52),
            sceneRadius: 2300, nearClip: blend(3.0, 0.22, near)}
}

private func flightFocus(camera: OrbitCamera)->WorldCell
{
    let eye = camera.position()
    return {FlightOrigin.x + cast(s32, Math.floor(eye.x / FlightCell)),
            FlightOrigin.z + cast(s32, Math.floor(eye.z / FlightCell))}
}

private struct FlightScatterCell
{
    coordinate: WorldCell
    placements: Array!{StreamCellPlacement}
    requested:  bool
    proxy:      bool
    proxySlot:  u32
    proxyView:  u32
    pendingView: u32 = Swag.U32.Max
}

private struct FlightImpostor
{
    asset: Impostor
    firstMesh: u32
}

private func bakeFlightImpostors(gpu: IDevice, source: *const Scene, output: string)->Array!{FlightImpostor} fail
{
    var result: #returntype
    for mesh in 4_u32
    {
        let path = Path.combine(output, Format.toString("flight-impostor-%.pack", mesh))
        if not File.exists(path)
        {
            try Impostor.bake(gpu, source, mesh, path, {resolution: 64, azimuths: 4, elevations: 3})
        }

        result.add({try Impostor.open(path)})
    }

    return result
}

private func flightGroundCover(scene: *const Scene, region: *const TerrainRegion, cells: *Array!{FlightScatterCell}) fail
{
    let origin = region.cellOrigin()
    let level  = region.rootLevel()
    let stones: [3] Scatter.Prototype = [{mesh: 0, minScale: 0.06, maxScale: 0.26, weight: 5, alignToNormal: true},
                                         {mesh: 1, minScale: 0.14, maxScale: 0.40, weight: 2, alignToNormal: true},
                                         {mesh: 2, minScale: 0.24, maxScale: 0.75, alignToNormal: true}]
    let grass: [1] Scatter.Prototype = [{mesh: 3, minScale: 0.44, maxScale: 0.83}]
    for row in 22_s32 to 28_s32
    {
        for column in 14_s32 to 18_s32
        {
            let cell = WorldCell{FlightOrigin.x + column, FlightOrigin.z + row}
            if (cell.x >> level) != (origin.x >> level) or (cell.z >> level) != (origin.z >> level)
            {
                continue
            }

            let seed = cast(u32, 1229 + column * 23 + row * 37)
            let rockSurface = try region.scatterSurface(cell, 0b0111)
            var placements = try Scatter.cellPlacements(scene, rockSurface.toSlice(), stones,
                                                         {density: 0.13, seed: seed, maxInstances: 132, minUpDot: 0.65})
            let grassSurface = try region.scatterSurface(cell, 1)
            let blades = try Scatter.cellPlacements(scene, grassSurface.toSlice(), grass,
                                                    {density: 0.16, seed: seed ^ 71219, maxInstances: 108, minUpDot: 0.78})
            placements.add(blades.toSlice())
            cells.add({cell, #move placements})
        }
    }
}

private struct FlightScatterStats
{
    placed: u32
    proxies: u32
    covered: u32
    ready: u32
    eligible: u32     // Cells both covered by terrain and ready to show detail.
    waiting: u32      // Eligible cells whose detailed placements are still hidden.
    selectTicks, alignTicks, coverageTicks, handoffTicks: u64
    handoffMaxTicks: u64
    handoffMaxCell: WorldCell
    handoffMaxPlacements, handoffMaxKind: u32
}

// Kinds: 1 direct visibility, 2 hide both, 3 detail transition and retirement.
private func recordFlightHandoff(stats: *FlightScatterStats, cell: *const FlightScatterCell, start: u64, kind: u32)
{
    let elapsed = Time.monotonicTicks() - start
    stats.handoffTicks += elapsed
    if elapsed > stats.handoffMaxTicks
    {
        stats.handoffMaxTicks = elapsed
        stats.handoffMaxCell = cell.coordinate
        stats.handoffMaxPlacements = cast(u32, cell.placements.count)
        stats.handoffMaxKind = kind
    }
}

private func flightProxyId(cell: WorldCell, slot: u32)->u64 => cell.id() ^ (1_u64 << 63) ^ (cast(u64, slot) << 62)

private func prefetchFlightProxy(stream: *WorldStreaming, cell: *const FlightScatterCell, impostors: [..] const FlightImpostor,
                                 id: u64, eyeInCell: Vector3) fail
{
    var proxies: Array!{StreamCellPlacement}
    proxies.reserve(cell.placements.count)
    for ref placement in cell.placements
    {
        let source = ref impostors[placement.mesh]
        let view = source.asset.selectEye(eyeInCell, placement.transform.inverted())
        proxies.add({source.firstMesh + view, placement.transform})
    }

    try stream.prefetchCell(id, cell.coordinate, #move proxies)
}

private func updateFlightGroundCover(terrain: *const TerrainStreaming, stream: *WorldStreaming, cells: [..] FlightScatterCell,
                                    impostors: [..] const FlightImpostor, focus: WorldCell, eye: Vector3, trace = false, budgetPipelines = false)->FlightScatterStats fail
{
    var result: FlightScatterStats
    var pipelineBudget: WorldCellActivationBudget
    for ref cell in cells
    {
        var stage = trace ? Time.monotonicTicks() : 0_u64
        let distance = Math.max(Math.abs(cell.coordinate.x - focus.x), Math.abs(cell.coordinate.z - focus.z))
        let id = cell.coordinate.id()
        var proxyId = flightProxyId(cell.coordinate, cell.proxySlot)
        let nextProxyId = flightProxyId(cell.coordinate, cell.proxySlot ^ 1)
        let hasImpostors = impostors.count != 0
        if distance > (hasImpostors ? 8 : 4)
        {
            if cell.requested
            {
                stream.remove(id)
            }
            if cell.proxy
            {
                stream.remove(proxyId)
            }
            if cell.pendingView != Swag.U32.Max
            {
                stream.remove(nextProxyId)
            }

            cell.requested = false
            cell.proxy     = false
            cell.pendingView = Swag.U32.Max
            if trace
            {
                result.selectTicks += Time.monotonicTicks() - stage
            }
            continue
        }

        if distance <= 3 and not cell.requested
        {
            try stream.prefetchCell(cell.coordinate, cell.placements.toSlice())
            cell.requested = true
        }

        if hasImpostors
        {
            let offset = Vector3{cast(f32, cell.coordinate.x - FlightOrigin.x) * FlightCell,
                                 0, cast(f32, cell.coordinate.z - FlightOrigin.z) * FlightCell}
            let eyeInCell = eye - offset
            let groundY = cell.placements.isEmpty() ? 0 : cell.placements[0].transform.transformPoint(Vector3.Zero).y
            let heading = impostors[0].asset.select(eyeInCell - Vector3{FlightCell * 0.5, groundY, FlightCell * 0.5})
            if not cell.proxy
            {
                try prefetchFlightProxy(stream, cell, impostors, proxyId, eyeInCell)
                cell.proxy     = true
                cell.proxyView = heading
            }
            else if distance > 3 and stream.isVisible(proxyId) and not stream.isVisible(id)
            {
                if cell.pendingView == Swag.U32.Max and heading != cell.proxyView
                {
                    try prefetchFlightProxy(stream, cell, impostors, nextProxyId, eyeInCell)
                    cell.pendingView = heading
                }

                if cell.pendingView != Swag.U32.Max and stream.isReady(nextProxyId, .SecondaryTextureFallbacks)
                {
                    try terrain.alignScatterCell(stream, nextProxyId)
                    stream.setVisible(nextProxyId, true)
                    stream.remove(proxyId)
                    proxyId = nextProxyId
                    cell.proxySlot  ^= 1
                    cell.proxyView   = cell.pendingView
                    cell.pendingView = Swag.U32.Max
                }
            }
        }

        if trace
        {
            let now = Time.monotonicTicks()
            result.selectTicks += now - stage
            stage = now
        }
        try terrain.alignScatterCell(stream, id)
        if hasImpostors
        {
            try terrain.alignScatterCell(stream, proxyId)
            if cell.pendingView != Swag.U32.Max
            {
                try terrain.alignScatterCell(stream, nextProxyId)
            }
        }

        if trace
        {
            let now = Time.monotonicTicks()
            result.alignTicks += now - stage
            stage = now
        }
        let covered = distance <= 3 and terrain.hasCoverage(cell.coordinate, 2, 0.65)
        let ready   = cell.requested and stream.isReady(id, .SecondaryTextureFallbacks)
        let detailed = covered and ready
        result.covered += cast(u32, covered)
        result.ready   += cast(u32, ready)
        result.eligible += cast(u32, detailed)
        let coarse = hasImpostors and terrain.hasCoverage(cell.coordinate, 4, distance > 3 ? 5 : 1)
        if trace
        {
            let now = Time.monotonicTicks()
            result.coverageTicks += now - stage
            stage = now
        }
        if not hasImpostors
        {
            stream.setVisible(id, detailed)
            if detailed
            {
                result.placed += cast(u32, cell.placements.count)
            }
            if trace
            {
                recordFlightHandoff(ref result, cell, stage, 1)
            }
            continue
        }

        if not coarse and not detailed
        {
            stream.setVisible(id, false)
            stream.setVisible(proxyId, false)
            if trace
            {
                recordFlightHandoff(ref result, cell, stage, 2)
            }
            continue
        }

        let children: [1] u64 = [id]
        let finished = stream.advanceDetail(proxyId, children, detailed, 1.0 / 24,
                                            pipelineBudget: budgetPipelines ? ref pipelineBudget : null)
        if stream.isVisible(id)
        {
            result.placed += cast(u32, cell.placements.count)
        }
        else if detailed
        {
            result.waiting += 1
        }
        if stream.isVisible(proxyId)
        {
            result.proxies += cast(u32, cell.placements.count)
        }
        if not detailed and finished and distance > 4 and cell.requested
        {
            stream.remove(id)
            cell.requested = false
        }
        if trace
        {
            recordFlightHandoff(ref result, cell, stage, 3)
        }
    }

    return result
}

private const FlightTerrainJob = "Flight terrain update"
private const FlightScatterJob = "Flight scatter update"

private struct FlightTiming
{
    frame:     u64
    frameMs:   f64
    cpuMs:     f64
    waitMs:    f64
    gpuMs:     f64
    gpuTimed:  bool
    terrainMs: f64 = -1
    scatterMs: f64
}

// Copies the profiler's records while its names remain alive in the renderer.
private struct FlightTraceFrame
{
    frame:    u64
    startNs:  u64
    submitNs: u64
    gpuTimed: bool
    droppedJobs: u32
    jobs:     Array!{JobTiming}
    passes:   Array!{PassTiming}
}

private func captureFlightTrace(frames: *Array!{FlightTraceFrame}, stats: *const FrameStats)
{
    var frame = FlightTraceFrame{frame: stats.frameIndex, startNs: stats.startNs, submitNs: stats.submitNs,
                                 gpuTimed: stats.gpuTimed, droppedJobs: stats.droppedJobs}
    frame.jobs.add(stats.jobs.toSlice())
    frame.passes.add(stats.passes.toSlice())
    frames.add(#move frame)
}

private func printFlightTrace(frames: [..] const FlightTraceFrame)
{
    for ref frame in frames
    {
        Console.printf("flight-trace-frame frame=% start_ns=% submit_ns=% gpu_timed=% dropped_jobs=%\n",
                       frame.frame, frame.startNs, frame.submitNs, frame.gpuTimed, frame.droppedJobs)
        for ref job in frame.jobs
        {
            Console.printf("flight-job frame=% thread=% parent=% wait=% critical=% ready_ns=% start_ms=% end_ms=% cpu_ms=% name=%\n",
                           frame.frame, job.thread, job.parent, job.waits, job.critical, job.readyNs, job.startMs, job.endMs, job.cpuMs, job.name)
        }

        for ref pass in frame.passes
        {
            Console.printf("flight-pass frame=% queue=% start_ms=% end_ms=% gpu_ms=% name=%\n",
                           frame.frame, pass.queue, pass.startMs, pass.endMs, pass.gpuMs, pass.name)
        }
    }
}

private struct FlightDeviceTrace
{
    step:   u32
    before: VulkanDeviceStats
    after:  VulkanDeviceStats
}

private func printFlightDevices(samples: [..] const FlightDeviceTrace, timings: [..] const FlightTiming)
{
    for ref sample in samples
    {
        let known = sample.step < timings.count
        let frame = known ? timings[sample.step].frame : 0_u64
        Console.printf("flight-device step=% frame=% frame_known=% variant_misses=% blocking_compiles=% shader_compiles=% prepared=% adopted=% awaited=% swapped=% pending=% allocated_bytes=% used_bytes=% budget_denials=%\n",
                       sample.step, frame, known,
                       sample.after.variantMisses - sample.before.variantMisses,
                       sample.after.blockingCompiles - sample.before.blockingCompiles,
                       sample.after.shaderCompiles - sample.before.shaderCompiles,
                       sample.after.preparedPipelines - sample.before.preparedPipelines,
                       sample.after.adoptedPipelines - sample.before.adoptedPipelines,
                       sample.after.awaitedPipelines - sample.before.awaitedPipelines,
                       sample.after.swappedPipelines - sample.before.swappedPipelines,
                       sample.after.pendingPipelines, sample.after.allocatedBytes, sample.after.usedBytes,
                       sample.after.budgetDenials - sample.before.budgetDenials)
    }
}

#test
{
    var stats = FrameStats{frameIndex: 7, startNs: 10, submitNs: 20, gpuTimed: true, droppedJobs: 2}
    stats.jobs.add(JobTiming{name: "streaming demand", thread: 3, parent: 2, waits: true, critical: true, readyNs: 12, startMs: 1, endMs: 3, cpuMs: 2})
    stats.jobs.add(JobTiming{name: FlightTerrainJob, cpuMs: 0.25})
    stats.passes.add(PassTiming{name: "opaque", queue: .Graphics, startMs: 4, endMs: 9, gpuMs: 5})
    var timings: Array!{FlightTiming}
    var frames: Array!{FlightTraceFrame}
    recordFlightTiming(ref timings, ref frames, true, ref stats)
    recordFlightTiming(ref timings, ref frames, false, ref stats)
    stats.jobs.clear()
    stats.passes.clear()
    recordFlightTiming(ref timings, ref frames, true, ref stats)
    Swag.require(timings.count == 2 and timings[0].terrainMs == 0.25)
    Swag.require(frames.count == 1 and frames[0].frame == 7 and frames[0].startNs == 10 and frames[0].submitNs == 20 and
                 frames[0].gpuTimed and frames[0].droppedJobs == 2)
    Swag.require(frames[0].jobs.count == 2 and frames[0].jobs[0].name == "streaming demand" and
                 frames[0].jobs[0].parent == 2 and frames[0].jobs[0].waits and frames[0].jobs[0].critical and frames[0].jobs[0].cpuMs == 2)
    Swag.require(frames[0].passes.count == 1 and frames[0].passes[0].name == "opaque" and frames[0].passes[0].gpuMs == 5)
    printFlightTrace(frames.toSlice())
    let device = FlightDeviceTrace{before: {variantMisses: 3, blockingCompiles: 4}, after: {variantMisses: 5, blockingCompiles: 7}}
    printFlightDevices(Swag.makeSlice(ref device, 1), timings.toSlice())
}

// The benchmark observer receives the renderer's real frame jobs, not just constructed records.
#test
{
    let device = expect Prism.openCpuDevice()
    let gpu: IDevice = device
    defer closeDevice(gpu)
    var scene: Scene
    var mesh: Mesh
    var primitive: Primitive
    primitive.positions.add([Vector3{0, 0, 0}, {0, 0, 1}, {1, 0, 0}])
    primitive.indices.add([0_u32, 1, 2])
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    var timings: Array!{FlightTiming}
    var trace: Array!{FlightTraceFrame}
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.shadows.enabled = false
    renderer.settings.screenSpace.enabled = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let profiler = renderer.profiler()
    profiler.setEnabled(true)
    profiler.setFrameObserver(func|ref timings, ref trace|(stats) { recordFlightTiming(ref timings, ref trace, true, stats) })
    defer profiler.setFrameObserver(null)
    for _ in 4
    {
        let job = profiler.beginJob(FlightTerrainJob)
        profiler.endJob(job)
        expect renderer.render(ref world, camera, target, {})
    }

    Swag.require(not timings.isEmpty() and trace.count == timings.count and not trace[0].jobs.isEmpty())
}

private func addFlightTiming(timings: *Array!{FlightTiming}, stats: *const FrameStats)
{
    var timing = FlightTiming{frame: stats.frameIndex, frameMs: stats.frameMs, cpuMs: stats.cpuMs,
                              waitMs: stats.waitMs, gpuMs: stats.gpuMs, gpuTimed: stats.gpuTimed}
    for ref job in stats.jobs
    {
        if job.name == FlightTerrainJob
        {
            timing.terrainMs = job.cpuMs
        }
        else if job.name == FlightScatterJob
        {
            timing.scatterMs = job.cpuMs
        }
    }

    if timing.terrainMs >= 0
    {
        timings.add(timing)
    }
}

private func recordFlightTiming(timings: *Array!{FlightTiming}, trace: *Array!{FlightTraceFrame}, tracing: bool, stats: *const FrameStats)
{
    let before = timings.count
    addFlightTiming(timings, stats)
    if tracing and timings.count != before
    {
        captureFlightTrace(trace, stats)
    }
}

private struct ColdFlightSample
{
    elapsedMicros, terrainMicros, scatterMicros, renderMicros: u64
    requested, newRequests, meshResident, meshActive, meshFailed: u32
    imageDrawable, imageActive, imageMissing, imageFailed: u32
    triangles, shadowTriangles: u64
    pendingPipelines: u32
    blockingCompiles: u64
}

// A stationary opening view, measured before the normal fixture's warm-up. These samples
// describe calls and renderer counters; they do not prove presentation or pixel coverage.
private func captureColdFlight(gpu: IDevice, renderer: *Renderer, terrain: *TerrainStreaming, world: *RenderWorld,
                               scatter: *WorldStreaming, cells: [..] FlightScatterCell, impostors: [..] FlightImpostor,
                               camera: OrbitCamera, width, height, frames: u32, startup: *const Time.Stopwatch,
                               vulkan: maybe *VulkanDevice) fail
{
    let target = try gpu.createTarget({width: width, height: height})
    defer gpu.destroyTarget(target)
    let focus = flightFocus(camera)
    let eye = camera.position()
    var samples: Array!{ColdFlightSample}
    var timings: Array!{FlightTiming}
    var trace: Array!{FlightTraceFrame}
    let tracing = Env.variable("SWAG_PRISM_TERRAIN_TRACE") == "1"
    let budgetPipelines = Env.variable("SWAG_PRISM_TERRAIN_BUDGET_PIPELINES") == "1"
    let profiler = renderer.profiler()
    if tracing
    {
        profiler.setEnabled(true)
        profiler.setFrameObserver(func|ref timings, ref trace|(stats) { recordFlightTiming(ref timings, ref trace, true, stats) })
    }
    defer profiler.setFrameObserver(null)
    defer printFlightTrace(trace.toSlice())
    defer
    {
        Console.printf("flight-cold-start viewport=%x% vulkan=% shadows=% fog=%\n", width, height, vulkan != null,
                       renderer.settings.shadows.enabled, renderer.settings.volumetricFog.enabled)
        for ref sample, step in samples
        {
            Console.printf("flight-cold-step step=% elapsed_us=% terrain_us=% scatter_us=% render_us=% requested=% new=% mesh_resident=% mesh_active=% mesh_failed=% image_drawable=% image_active=% image_missing=% image_failed=% triangles=% shadow_triangles=% pending_shader_cooks=% blocking_compiles=%\n",
                           step, sample.elapsedMicros, sample.terrainMicros, sample.scatterMicros, sample.renderMicros,
                           sample.requested, sample.newRequests, sample.meshResident, sample.meshActive, sample.meshFailed,
                           sample.imageDrawable, sample.imageActive, sample.imageMissing, sample.imageFailed, sample.triangles,
                           sample.shadowTriangles, sample.pendingPipelines, sample.blockingCompiles)
        }
    }

    for _ in frames
    {
        var timer: Time.Stopwatch
        timer.start()
        let terrainJob = tracing ? profiler.beginJob(FlightTerrainJob) : ProfileJob{}
        let cut = try terrain.updateView(camera, height, 1.0 / 24, viewportWidth: width)
        profiler.endJob(terrainJob)
        let terrainMicros = timer.elapsedMicroseconds()
        timer.restart()
        let scatterJob = tracing ? profiler.beginJob(FlightScatterJob) : ProfileJob{}
        discard try updateFlightGroundCover(terrain, scatter, cells, impostors, focus, eye, budgetPipelines: budgetPipelines)
        profiler.endJob(scatterJob)
        let scatterMicros = timer.elapsedMicroseconds()
        timer.restart()
        try renderer.render(world, camera, target, {})
        let renderMicros = timer.elapsedMicroseconds()
        let mesh = renderer.meshStreamingStats()
        let images = renderer.imageStreamingStats()
        var native: VulkanDeviceStats
        if vulkan
        {
            native = vulkan.stats()
        }
        samples.add({startup.elapsedMicroseconds(), terrainMicros, scatterMicros, renderMicros,
                     cut.requested, cut.newRequests, mesh.resident, mesh.active, mesh.failed,
                     images.drawable, images.active, images.visibleMissing, images.failed, mesh.drawnTriangles,
                     mesh.shadowTriangles, native.pendingPipelines, native.blockingCompiles})
    }
}

func captureFlight(gpu: IDevice, output: string, width, frames: u32, startup: *const Time.Stopwatch, vulkan: maybe *VulkanDevice = null) fail
{
    if frames < 12 or frames > 360
    {
        fail Errors.BadParameterError{"flight requires 12 to 360 frames"}
    }

    let rasterMode = Env.variable("SWAG_PRISM_TERRAIN_RASTER")
    let tracing = Env.variable("SWAG_PRISM_TERRAIN_TRACE") == "1"
    let budgetPipelines = Env.variable("SWAG_PRISM_TERRAIN_BUDGET_PIPELINES") == "1"
    let timing = tracing or Env.variable("SWAG_PRISM_TERRAIN_TIMING") == "1"
    let realtime = Env.variable("SWAG_PRISM_TERRAIN_REALTIME") == "1"
    let roundTrip = Env.variable("SWAG_PRISM_TERRAIN_ROUNDTRIP") == "1"
    if rasterMode != "" and rasterMode != "forward" and rasterMode != "hardware" and rasterMode != "compute"
    {
        fail Errors.BadParameterError{"flight raster mode must be forward, hardware or compute"}
    }

    var scene: Scene
    for i in 4_s32
    {
        try addFlightLayer(ref scene, output, cast(s32, i))
    }

    let macro = Env.variable("SWAG_PRISM_TERRAIN_MACRO") != "0"
    scene.materials.add(Material{metallic: 0, terrain: {layers: [0, 1, 2, 3], heightBlend: 1.8, triplanarPeriod: 8, macroVariation: macro ? 0.35 : 0}})
    scene.materials.add(Material{baseColor: {0.28, 0.25, 0.20, 1}, metallic: 0, roughness: 0.84})
    scene.materials.add(Material{baseColor: {0.19, 0.23, 0.049, 1}, metallic: 0, roughness: 0.92, doubleSided: true, emissive: {0.019, 0.024, 0.003}, visibleEmissionOnly: true})
    for seed in 3_s32
    {
        scene.meshes.add(try stoneMesh(cast(s32, seed) + 41, gpu, 5))
    }

    scene.meshes.add(grassMesh(6))
    var impostors: Array!{FlightImpostor}
    if Env.variable("SWAG_PRISM_TERRAIN_IMPOSTORS") != "0"
    {
        impostors = try bakeFlightImpostors(gpu, ref scene, output)
    }

    var timings: Array!{FlightTiming}
    var trace: Array!{FlightTraceFrame}
    var deviceTrace: Array!{FlightDeviceTrace}
    let asyncPipelines = vulkan != null and Env.variable("SWAG_PRISM_TERRAIN_ASYNC_PIPELINES") == "1"
    var renderer = try Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, brdfTableSize: 32, brdfTableSamples: 64,
                                             deferMaterialPipelines: asyncPipelines})
    renderer.settings = renderSettings(.Alpine)
    let features   = gpu.features()
    let visibility = rasterMode != "forward" and features.primitiveIds and features.storageBuffers
    let canCompute = visibility and features.compute and features.indirect and features.fragmentInt64Atomics
    let compute    = canCompute and (rasterMode == "" or rasterMode == "compute")
    if (rasterMode == "compute" and not canCompute) or (rasterMode == "hardware" and not visibility)
    {
        fail Errors.BadParameterError{"the device cannot use the requested flight raster mode"}
    }

    renderer.settings.visibilityBuffer = visibility
    renderer.settings.softwareRaster   = compute
    let shadows = Env.variable("SWAG_PRISM_TERRAIN_SHADOWS") != "0"
    renderer.settings.shadows.enabled = shadows
    Console.printf("flight raster=%\n", compute ? "compute" : visibility ? "hardware" : "forward")
    Console.printf("flight async_material_pipelines=%\n", asyncPipelines)
    Console.printf("flight realtime=%\n", realtime)
    renderer.settings.solarSky.hour                   = 11.35
    renderer.settings.shadows.atlasSize               = 1024
    renderer.settings.shadows.cascadeSize             = 256
    renderer.settings.shadows.cascadeSplit            = 0.99
    renderer.settings.shadows.cascadeDistance         = 1600
    renderer.settings.shadows.normalOffset            = 0.45
    renderer.settings.globalIllumination.probeSpacing = 18
    renderer.settings.globalIllumination.rayBudget     = 896
    renderer.settings.volumetricFog.density            = 0.000099
    renderer.settings.volumetricFog.baseHeight         = 38
    renderer.settings.volumetricFog.heightFalloff      = 0.0045
    renderer.settings.volumetricFog.maxDistance        = 2150
    renderer.setMeshMemoryBudget(FlightGeometry)
    renderer.setImageMemoryBudget(FlightTextures)
    try renderer.upload(ref scene)
    if compute
    {
        try renderer.setVisibilityRasterCounting(true, FlightTerrainMaterial)
    }

    let eagerGeometry = renderer.meshStreamingStats().residentBytes
    var world: RenderWorld
    world.extract(ref scene)
    let geomorph = features.compute and features.storageBuffers and Env.variable("SWAG_PRISM_TERRAIN_GEOMORPH") != "0"
    var terrain = try TerrainStreaming.create(ref renderer, ref world, FlightOrigin, FlightCell, FlightRoot,
                                              {maxTiles: FlightTiles, refineDistance: 1.2, requestsPerFrame: 16, pixelError: 1.5,
                                               geomorphSeconds: geomorph ? 0.16 : 0,
                                               tessellation: {radius: 56, relief: 0.14, maxPatches: 6}})
    let mounts: [2] WorldCell = [FlightOrigin, {FlightOrigin.x, FlightOrigin.z + (1_s32 << FlightRoot)}]
    var scatterCells: Array!{FlightScatterCell}
    for origin, i in mounts
    {
        let path = Path.combine(output, Format.toString("flight-%-%.terrain", macro ? "macro" : "projected", i))
        if not File.exists(path)
        {
            try scene.writeTerrain(path, origin, FlightRoot, ref flightSample, {cellSize: FlightCell, quads: 32, material: FlightTerrainMaterial,
                                   texturePeriod: 8, skirtDepth: 0.08, displacement: ref flightDisplacement})
        }

        var region = try TerrainRegion.open(path, FlightCell)
        try flightGroundCover(ref scene, ref region, ref scatterCells)
        try terrain.mount(ref region)
    }

    var scatter = try WorldStreaming.create(ref renderer, ref world)
    try terrain.setScatterOrigin(ref scatter, FlightCell)
    for ref impostor in impostors
    {
        let mount = try impostor.asset.mount(ref scatter)
        impostor.firstMesh = mount.firstMesh
    }

    let initial = flightCamera(0)
    let height = width * 9 / 16
    if Env.variable("SWAG_PRISM_TERRAIN_COLD_START") == "1"
    {
        try captureColdFlight(gpu, ref renderer, ref terrain, ref world, ref scatter, scatterCells.toSlice(), impostors.toSlice(), initial, width, height, frames, startup, vulkan)
        return
    }
    try warmCamera(gpu, ref renderer, ref terrain, ref world, initial, flightFocus(initial), viewportHeight: height, viewportWidth: width,
                   trace: tracing, vulkan: vulkan, waitCoverage: asyncPipelines)
    let target = try gpu.createTarget({width: width, height: height})
    defer gpu.destroyTarget(target)

    let profiler = renderer.profiler()
    if timing
    {
        timings.reserve(frames)
        profiler.setEnabled(true)
        profiler.setFrameObserver(func|ref timings, ref trace, tracing|(stats)
        {
            recordFlightTiming(ref timings, ref trace, tracing, stats)
        })
    }

    defer profiler.setFrameObserver(null)
    defer printFlightTrace(trace.toSlice())
    defer printFlightDevices(deviceTrace.toSlice(), timings.toSlice())
    var low, high: s32
    low = Swag.S32.Max
    high = Swag.S32.Min
    let start   = flightFocus(initial)
    let warm    = terrain.streamingStats()
    var peakMorphs: u32
    var worstMesh, worstTexture: u64
    var refined: u32
    var peakPatchBytes: u64
    var peakPatchTriangles: u64
    var terrainRaster: VisibilityRasterStats
    var peakRaster: u64
    var scatterStats: FlightScatterStats
    var peakPlaced: u32
    var peakImpostors: u32
    var peakEligible, peakWaiting: u32
    var scatterSteps: u32
    var flightClock: Time.Stopwatch
    flightClock.start()
    var flightMicros: u64
    var scatterTrace: Array!{FlightScatterStats}
    if tracing
    {
        scatterTrace.reserve(frames)
    }
    defer
    {
        let elapsed = flightMicros ? flightMicros : flightClock.elapsedMicroseconds()
        Console.printf("flight-scatter-summary steps=% peak_placed=% peak_impostors=% final_placed=% final_impostors=% final_covered=% final_ready=% peak_eligible=% peak_waiting=% flight_us=%\n",
                       scatterSteps, peakPlaced, peakImpostors, scatterStats.placed, scatterStats.proxies, scatterStats.covered, scatterStats.ready,
                       peakEligible, peakWaiting, elapsed)
        for ref sample, step in scatterTrace
        {
            Console.printf("flight-scatter-step step=% placed=% impostors=% covered=% ready=% eligible=% waiting=% select_us=% align_us=% coverage_us=% handoff_us=% handoff_max_us=% handoff_kind=% handoff_cell_x=% handoff_cell_z=% handoff_placements=%\n",
                           step, sample.placed, sample.proxies, sample.covered, sample.ready, sample.eligible, sample.waiting,
                           Gpu.monotonicTicksToNanoseconds(sample.selectTicks) / 1000, Gpu.monotonicTicksToNanoseconds(sample.alignTicks) / 1000,
                           Gpu.monotonicTicksToNanoseconds(sample.coverageTicks) / 1000, Gpu.monotonicTicksToNanoseconds(sample.handoffTicks) / 1000,
                           Gpu.monotonicTicksToNanoseconds(sample.handoffMaxTicks) / 1000, sample.handoffMaxKind,
                           sample.handoffMaxCell.x, sample.handoffMaxCell.z, sample.handoffMaxPlacements)
        }
    }
    var missingGeometryFrames, missingShadowFrames: u32
    var missingGeometry, missingShadows: bool
    var missingGeometrySteps, missingShadowSteps: Array!{u32}
    if asyncPipelines
    {
        missingGeometrySteps.reserve(frames)
        missingShadowSteps.reserve(frames)
    }
    for i in frames
    {
        var before: VulkanDeviceStats
        if let native = vulkan where tracing
        {
            before = native.stats()
        }
        let hold   = Math.min(12, frames / 2)
        let travel = Math.clamp(cast(f32, i) / cast(f32, frames - 1 - hold), 0, 1)
        let t = roundTrip ? Math.clamp(1.5 - Math.abs(3 * travel - 1.5), 0, 1) : travel
        let camera = flightCamera(t)
        let focus  = flightFocus(camera)
        let eye    = camera.position()
        if camera.depthRange().nearPlane >= (eye.y - flightHeight(eye.x, eye.z)) * 0.75
        {
            fail Errors.BadParameterError{"the flight camera clips the nearby ground"}
        }

        low  = Math.min(low, focus.z >> FlightRoot)
        high = Math.max(high, focus.z >> FlightRoot)
        let terrainJob = timing ? profiler.beginJob(FlightTerrainJob) : ProfileJob{}
        let cut = try terrain.updateView(camera, height, 1.0 / 24, viewportWidth: width)
        profiler.endJob(terrainJob)
        peakMorphs = Math.max(peakMorphs, cut.morphingGroups)
        let scatterJob = timing ? profiler.beginJob(FlightScatterJob) : ProfileJob{}
        scatterStats = try updateFlightGroundCover(ref terrain, ref scatter, scatterCells.toSlice(), impostors.toSlice(), focus, eye, tracing, budgetPipelines)
        profiler.endJob(scatterJob)
        scatterSteps += 1
        if tracing
        {
            scatterTrace.add(scatterStats)
        }
        peakPlaced = Math.max(scatterStats.placed, peakPlaced)
        peakImpostors = Math.max(scatterStats.proxies, peakImpostors)
        peakEligible = Math.max(scatterStats.eligible, peakEligible)
        peakWaiting = Math.max(scatterStats.waiting, peakWaiting)
        try renderer.render(ref world, camera, target, {})
        if let native = vulkan where tracing
        {
            deviceTrace.add({step: i, before: before, after: native.stats()})
        }
        let meshes = renderer.meshStreamingStats()
        let images = renderer.imageStreamingStats()
        worstMesh    = Math.max(worstMesh, meshes.residentBytes)
        worstTexture = Math.max(worstTexture, images.resident)
        refined      = Math.max(refined, cut.refinedPatches)
        peakPatchBytes = Math.max(peakPatchBytes, cut.refinedBytes)
        peakPatchTriangles = Math.max(peakPatchTriangles, cut.refinedTriangles)
        missingGeometry = meshes.drawnTriangles == 0
        missingShadows  = shadows and meshes.shadowTriangles == 0
        missingGeometryFrames += cast(u32, missingGeometry)
        missingShadowFrames   += cast(u32, missingShadows)
        if asyncPipelines and missingGeometry
        {
            missingGeometrySteps.add(i)
        }
        if asyncPipelines and missingShadows
        {
            missingShadowSteps.add(i)
        }
        if cut.refinedPatches > 6 or cut.requested > FlightTiles or cut.newRequests > 16 or meshes.failed or images.failed or
           ((missingGeometry or missingShadows) and not asyncPipelines) or meshes.proxies == 0 or
           images.drawable < 12 or meshes.residentBytes > FlightGeometry or images.resident > FlightTextures
        {
            Console.printf("flight-coverage step=% patches=% requested=% new=% mesh_failed=% image_failed=% triangles=% shadow_triangles=% proxies=% images_drawable=% geometry_bytes=% texture_bytes=%\n",
                           i, cut.refinedPatches, cut.requested, cut.newRequests, meshes.failed, images.failed, meshes.drawnTriangles,
                           meshes.shadowTriangles, meshes.proxies, images.drawable, meshes.residentBytes, images.resident)
            fail Errors.BadParameterError{"flight lost material or terrain coverage or exceeded its streaming budget"}
        }

        if not timing
        {
            let image = try Prism.readTarget(gpu, target)
            if compute
            {
                terrainRaster = try renderer.visibilityRasterStats()
                peakRaster = Math.max(peakRaster, terrainRaster.computeTriangles)
            }

            try image.save(Path.combine(output, Format.toString("frame-%.png", i)))
            if i % 8 == 0 or i + 1 == frames
            {
                Console.printf("flight %/% cell=%/% tiles=% patches=% scatter=% impostors=% scatter_covered=% scatter_ready=% morphs=% splits=% merges=% triangles=% shadow_triangles=% proxies=% terrain_compute=% terrain_samples=% terrain_tail=%\n",
                               i + 1, frames, focus.x - start.x, focus.z - start.z, cut.requested, cut.refinedPatches,
                               scatterStats.placed, scatterStats.proxies, scatterStats.covered, scatterStats.ready, cut.morphingGroups, cut.morphedSplits, cut.morphedMerges, meshes.drawnTriangles, meshes.shadowTriangles, meshes.proxies,
                               terrainRaster.computeTriangles, terrainRaster.computeSamples, terrainRaster.hardwareTail)
            }
        }
        if realtime
        {
            // The path advances at 24 simulated steps per second. Let background work have the
            // corresponding wall time; do not make a late frame wait for a new deadline.
            let due = (cast(u64, i) + 1) * 1_000_000 / 24
            let elapsed = flightClock.elapsedMicroseconds()
            if due > elapsed
            {
                Threading.Thread.sleep(Time.Duration.fromSeconds(cast(f64, due - elapsed) / 1_000_000))
            }
        }
    }

    flightMicros = flightClock.elapsedMicroseconds()
    if asyncPipelines
    {
        Console.printf("flight-coverage-summary frames=% missing_geometry=% missing_shadows=%\n", frames, missingGeometryFrames, missingShadowFrames)
        for step in missingGeometrySteps
        {
            Console.printf("flight-coverage-missing step=% kind=geometry\n", step)
        }
        for step in missingShadowSteps
        {
            Console.printf("flight-coverage-missing step=% kind=shadows\n", step)
        }
        if missingGeometry or missingShadows
        {
            fail Errors.BadParameterError{"the flight ended without its geometry or shadow coverage"}
        }
    }

    if timing
    {
        // Collect the last timestamp queries on an unmeasured frame after readback.
        discard try Prism.readTarget(gpu, target)
        if compute
        {
            terrainRaster = try renderer.visibilityRasterStats()
        }
        try renderer.render(ref world, flightCamera(roundTrip ? 0 : 1), target, {})

        if timings.count != frames
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("flight submitted % frames and collected % timing samples", frames, timings.count))}
        }

        let size = renderer.renderSize(width, height)
        Console.printf("flight-timing output=%x% render=%x% device=%\n", width, height, size.width, size.height, features.name)
        for ref sample in timings
        {
            Console.printf("flight-timing frame=% frame_ms=% cpu_ms=% wait_ms=% gpu_ms=% gpu_timed=% terrain_ms=% scatter_ms=%\n",
                           sample.frame, sample.frameMs, sample.cpuMs, sample.waitMs, sample.gpuMs, sample.gpuTimed, sample.terrainMs, sample.scatterMs)
        }
    }

    if low == high
    {
        fail Errors.BadParameterError{"flight did not cross a terrain region boundary"}
    }

    let publishedPatches = roundTrip ? refined : terrain.streamingStats().refinedPatches
    if not publishedPatches and features.compute and features.storageBuffers
    {
        fail Errors.BadParameterError{"flight did not publish near-field terrain patches"}
    }

    if compute and (not terrainRaster.computeTriangles or not terrainRaster.computeSamples)
    {
        fail Errors.BadParameterError{"the flight's landing did not rasterize terrain samples in compute"}
    }

    let wrongEnd = roundTrip ? (scatterStats.placed or scatterStats.proxies) : not scatterStats.placed
    if not peakPlaced or (not impostors.isEmpty() and not peakImpostors) or wrongEnd
    {
        fail Errors.BadParameterError{"failed to publish or retire the flight's scatter at the expected coverage"}
    }

    let flightCut = terrain.streamingStats()
    let splits = flightCut.morphedSplits - warm.morphedSplits
    let merges = flightCut.morphedMerges - warm.morphedMerges
    if geomorph and (not peakMorphs or not splits or (roundTrip and not merges))
    {
        fail Errors.BadParameterError{"flight did not exercise the requested terrain geomorphs"}
    }

    scatter.clear()
    terrain.clear()
    if renderer.meshStreamingStats().residentBytes != eagerGeometry
    {
        fail Errors.BadParameterError{"flight retained terrain geometry after clearing the cut"}
    }

    Console.printf("flight-topology builds=% generated_index_bytes=%\n",
                   flightCut.refinementTopologyBuilds - warm.refinementTopologyBuilds,
                   flightCut.refinementTopologyBytes - warm.refinementTopologyBytes)
    let rasterLabel = timing ? "final_terrain_compute" : "peak_terrain_compute"
    let rasterTriangles = timing ? terrainRaster.computeTriangles : peakRaster
    Console.printf("flight frames=% peak_geometry_bytes=% peak_texture_bytes=% peak_patches=% peak_patch_bytes=% peak_patch_triangles=% %=% peak_scatter=% peak_impostors=% peak_morphs=% splits=% merges=%\n",
                   frames, worstMesh, worstTexture, refined, peakPatchBytes, peakPatchTriangles, rasterLabel, rasterTriangles, peakPlaced, peakImpostors, peakMorphs, splits, merges)
}
