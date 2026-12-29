#global private

using Core

// The device ticket can remain pending while the CPU records a view of the
// previous terrain cut. Finishing the CPU frame would not retire this work.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings = cpuRenderSettings()
    renderer.deviceThread = ref executor
    defer
    {
        renderer.finishFrames()
        renderer.deviceThread = null
    }

    var scene: Scene
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {}, 4, 0)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)
    let commands = CommandList{}
    let lists: [1] *const CommandList = [ref commands]
    device.holdQueues = true
    let refine = expect gpu.submit({queue: .Compute, lists: lists})
    let morph = expect gpu.submit({queue: .Compute, lists: lists})
    device.holdQueues = false
    terrain.refinement.ticket = refine
    terrain.morph.ticket = morph

    let camera = OrbitCamera{target: {2, 0, 2}, distance: 4, sceneRadius: 8}
    let finish = func||(failure: maybe any) { Swag.require(not failure) }
    expect renderer.renderPrepared(ref world, func||(_: Threading.TaskJob) fail {},
                                   {camera: camera, target: target, settings: renderer.settings}, finish)
    Swag.require(renderer.hasFrameInFlight())
    expect terrain.refinement.begin(ref terrain.cells, 0.12)
    Swag.require(renderer.hasFrameInFlight() and terrain.refinement.ticket == refine)
    terrain.morph.begin(ref terrain.cells)
    Swag.require(renderer.hasFrameInFlight() and terrain.morph.ticket == morph)

    let queue = cast(u32, morph.queue)
    Swag.atomicStore(ref device.queueDone[queue], morph.value)
    expect terrain.refinement.begin(ref terrain.cells, 0.12)
    terrain.morph.begin(ref terrain.cells)
    Swag.require(not renderer.hasFrameInFlight())
    Swag.require(not terrain.refinement.ticket.isValid() and not terrain.morph.ticket.isValid())
}

struct RefinementFrameGate
{
    reading: Sync.Event
    resume:  Sync.Event
}

impl IRenderOverlay for RefinementFrameGate
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, _: *OverlayGraph) fail
    {
        .reading.signal()
        discard try .resume.waitFor(2_s)
    }

    mtd impl release(_: IDevice) {}
}

// A patch denied by the geometry budget leaves the tile's reader in flight.
// This also applies to an upgrade of a settled patch. More room admits both.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var executor: Swag.Executor
    executor.start("Terrain refinement frame")
    defer executor.close()
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings = cpuRenderSettings()
    var scene: Scene
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {}, 4, 0)
    var files = documentFiles()
    let path = Path.combine(files.directory, "refine-budget.terrain")
    files.names.add("refine-budget.terrain")
    expect scene.writeTerrain(path.toString(), {}, 0, func||(_, _) fail => TerrainSample{}, {cellSize: 4, quads: 4})
    var region = expect TerrainRegion.open(path.toString(), 4)
    expect terrain.mount(ref region)
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {2, 0, 2}, distance: 4, sceneRadius: 8}
    Threading.waitUntil("the coarse terrain is resident", func|renderer = ref renderer, terrain = ref terrain,
                        world = ref world, camera = ref camera, target|()->bool
    {
        discard expect terrain.update({}, 0.1)
        expect renderer.render(world, deref camera, target, {})
        return terrain.hasCoverage({})
    })

    let baseBytes = renderer.meshResidentBytes()
    renderer.setMeshMemoryBudget(baseBytes)
    let options = TerrainTessellationOptions{maxPatches: 1}
    let tree = unwrap terrain.trees.tryFind(0)
    let near = TerrainLodView{eye: {2, 1, 2}, pixelScale: 100, orthographic: true}
    terrain.refinement.consider(ref terrain.cells, tree.value.first, tree.value.firstMesh, {}, {}, ref near, 4, 4, options)
    Swag.require(terrain.refinement.wanted.count == 1 and terrain.refinement.wanted[0].factor == 4)
    let dense = terrain.refinement.wanted[0]

    var gate = RefinementFrameGate{reading: Sync.Event.create(), resume: Sync.Event.create()}
    let overlays: [1] IRenderOverlay = [ref gate]
    renderer.deviceThread = ref executor
    defer
    {
        gate.resume.signal()
        renderer.finishFrames()
        renderer.deviceThread = null
    }

    expect renderer.renderPrepared(ref world, func||(_: Threading.TaskJob) fail {},
                                   {camera: camera, target: target, settings: renderer.settings, overlays: overlays},
                                   func||(failure: maybe any) { Swag.require(not failure, Errors.message(failure)) })
    Swag.require(expect gate.reading.waitFor(30_s))
    var timer: Time.Stopwatch
    timer.start()
    expect terrain.refinement.update(ref terrain.cells, options, 0.1)
    let elapsed = timer.elapsedMicroseconds()
    Swag.require(renderer.hasFrameInFlight() and terrain.refinement.patches.isEmpty(),
                 Format.toString("a budget-denied patch joined its reader after % us", elapsed))
    Console.printf("held CPU frame: budget-denied terrain refinement returned in % us\n", elapsed)
    gate.resume.signal()

    renderer.setMeshMemoryBudget(baseBytes + 32 * 1024)
    expect terrain.refinement.update(ref terrain.cells, options, 0.1)
    Swag.require(not renderer.hasFrameInFlight() and terrain.refinement.ticket.isValid() and terrain.refinement.patches.count == 1)
    Swag.require(terrain.refinement.patches[0].request.factor == 2)

    let coarse = terrain.refinement.patches[0].request
    for _ in 5
    {
        expect terrain.refinement.begin(ref terrain.cells, options.relief)
        terrain.refinement.wanted.add(coarse)
        expect terrain.refinement.update(ref terrain.cells, options, 0.1)
    }

    expect terrain.refinement.begin(ref terrain.cells, options.relief)
    Swag.require(terrain.refinement.patches[0].visible and terrain.refinement.patches[0].blend == 1)
    renderer.setMeshMemoryBudget(renderer.meshResidentBytes())
    gate.reading.reset()
    gate.resume.reset()
    expect renderer.renderPrepared(ref world, func||(_: Threading.TaskJob) fail {},
                                   {camera: camera, target: target, settings: renderer.settings, overlays: overlays},
                                   func||(failure: maybe any) { Swag.require(not failure, Errors.message(failure)) })
    Swag.require(expect gate.reading.waitFor(30_s))
    terrain.refinement.wanted.add(dense)
    timer.restart()
    expect terrain.refinement.update(ref terrain.cells, options, 0.1)
    let upgradeElapsed = timer.elapsedMicroseconds()
    Console.printf("held CPU frame: budget-denied terrain upgrade returned in % us\n", upgradeElapsed)
    Swag.require(renderer.hasFrameInFlight() and not terrain.refinement.ticket.isValid(),
                 Format.toString("a budget-denied upgrade joined its reader after % us", upgradeElapsed))
    Swag.require(terrain.refinement.patches[0].request.factor == 2 and terrain.refinement.patches[0].blend == 1)
    gate.resume.signal()

    renderer.setMeshMemoryBudget(baseBytes + 128 * 1024)
    expect terrain.refinement.update(ref terrain.cells, options, 0.1)
    Swag.require(not renderer.hasFrameInFlight() and terrain.refinement.ticket.isValid())
    for _ in 12
    {
        expect terrain.refinement.begin(ref terrain.cells, options.relief)
        terrain.refinement.wanted.add(dense)
        expect terrain.refinement.update(ref terrain.cells, options, 0.1)
    }

    expect terrain.refinement.begin(ref terrain.cells, options.relief)
    Swag.require(terrain.refinement.patches[0].request.factor == 4 and terrain.refinement.patches[0].blend == 1)
}

// The sampled lift follows the terrain's triangle diagonal, including its
// last vertices on the cell boundary.
#test
{
    let samples: [4] f32 = [0, 1, 0.5, 0]
    let field = TerrainAnchorField{samples, 1, 1, 0.2, 1}
    Swag.require(Core.Math.abs(field.offset(0.25, 0.5) - 0.1) < 1e-6)
    Swag.require(Core.Math.abs(field.offset(0.75, 0.5) - 0.125) < 1e-6)
    Swag.require(field.offset(1, 1) == 0)
}

// The streamed coarse surface anchors scatter even on a device without compute.
#test
{
    var device: RecordingDevice
    device.featureSet.compute = false
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    var scene: Scene
    var mesh: Mesh
    var marker: Primitive
    marker.positions.add([Core.Math.Vector3{}, {1, 0, 0}, {0, 0, 1}])
    marker.indices.add([0_u32, 1, 2])
    mesh.primitives.add(#move marker)
    scene.meshes.add(#move mesh)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let cell = WorldCell{}
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, cell, 4, 1,
                        {regionRadius: 0, maxTiles: 1, tessellation: {maxPatches: 1}})
    var scatter = expect WorldStreaming.create(ref renderer, ref world)
    expect terrain.setScatterOrigin(ref scatter, 4)
    let authored = Core.Math.Matrix4x4.createTranslation({1.25, 0.3, 1.75})
    let placements: [1] StreamCellPlacement = [{0, authored}]
    expect scatter.prefetchCell(cell, placements)
    discard scatter.setVisible(cell.id(), true)
    expect terrain.alignScatterCell(ref scatter, cell.id())

    let placed = unwrap scatter.cells.tryFind(cell.id())
    let instance = placed.value.instances[0]
    Swag.require(world.transforms[instance.slot].m == authored.m)

    var files = documentFiles()
    let path = Path.combine(files.directory, "coarse-anchor.terrain")
    files.names.add("coarse-anchor.terrain")
    expect scene.writeTerrain(path, cell, 1, func||(_, _) fail => TerrainSample{height: 0.3},
                              {cellSize: 4, quads: 4, displacement: func||(_, _, spacing) fail => spacing > 1 ? 0.25_f32 : 0})
    var region = expect TerrainRegion.open(path, 4)
    expect terrain.mount(ref region)
    let camera = OrbitCamera{target: {2, 0, 2}, distance: 4, halfHeight: 1, sceneRadius: 8}
    Threading.waitUntil("the coarse terrain with no compute is drawable", func|renderer = ref renderer, terrain = ref terrain, cell, camera = ref camera|()->bool
    {
        let cut = expect terrain.updateView(deref camera, 32, 0.05)
        discard expect renderer.serviceStreaming()
        Swag.require(cut.refinedBytes == 0 and not terrain.refinement.pipeline.isValid())
        return terrain.hasCoverage(cell, 1)
    })
    expect terrain.alignScatterCell(ref scatter, cell.id())
    Swag.require(Core.Math.abs(world.transforms[instance.slot].m[3, 1] - 0.55) < 1e-5)
    terrain.clear()
    expect terrain.alignScatterCell(ref scatter, cell.id())
    Swag.require(world.transforms[instance.slot].m == authored.m)
}
