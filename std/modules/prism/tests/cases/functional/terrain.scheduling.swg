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
    let finish = func||(failure: string) { Swag.require(failure == "") }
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
