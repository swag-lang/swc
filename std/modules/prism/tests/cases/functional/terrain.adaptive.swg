#global private

using Core, Core.Math

func advanceAdaptiveTest(terrain: *TerrainStreaming, camera: OrbitCamera, instance: InstanceHandle)->TerrainStreamingStats
{
    let stats = expect terrain.updateView(camera, 32, 0.075)
    Swag.require(terrain.hasCoverage({0, 0}) and stats.refinedPatches <= 1)
    let world = unwrap terrain.cells.world
    Swag.require(world.instanceCount() == 1 and world.contains(instance))
    return stats
}

// A projected threshold changes the density of the same visible tile. An
// upgrade must fit the budget and an asynchronous draw keeps the old bytes live.
#test
{
    var files = documentFiles()
    let path = Path.combine(files.directory, "adaptive.terrain")
    files.names.add("adaptive.terrain")
    var scene: Scene
    expect scene.writeTerrain(path, {0, 0}, 0, func||(_, _) fail => TerrainSample{}, {cellSize: 4, quads: 4})
    var region = expect TerrainRegion.open(path, 4)
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, brdfTableSize: 16, brdfTableSamples: 16})
    renderer.settings = cpuRenderSettings()
    expect renderer.upload(ref scene)
    let eager = renderer.meshResidentBytes()
    var world: RenderWorld
    world.extract(ref scene)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {0, 0}, 4, 0, {regionRadius: 0, maxTiles: 1})
    expect terrain.mount(ref region)
    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    let far = OrbitCamera{target: {2, 0, 2}, distance: 4, halfHeight: 2, sceneRadius: 8, pitch: Angle.fromDegrees(75)}
    var distant = far
    distant.halfHeight = 8
    Threading.waitUntil("the original tile covers subpixel relief", func|renderer = ref renderer, terrain = ref terrain,
                        world = ref world, distant = ref distant, target|()->bool
    {
        let cut = expect terrain.updateView(deref distant, 32, 0.025)
        expect renderer.render(world, deref distant, target, {})
        Swag.require(cut.refinedBytes == 0 and not terrain.refinement.pipeline.isValid())
        return terrain.hasCoverage({0, 0})
    })
    var near = far
    near.halfHeight = 0.75
    var boundary = far
    boundary.halfHeight = 0.96
    Threading.waitUntil("the adaptive patch becomes drawable", func|renderer = ref renderer, terrain = ref terrain,
                        world = ref world, far = ref far, target|()->bool
    {
        let cut = expect terrain.updateView(deref far, 32, 0.025)
        expect renderer.render(world, deref far, target, {})
        return cut.refinedPatches == 1
    })
    let instance = InstanceHandle{slot: 0, generation: world.generations[0]}
    for _ in 6
    {
        discard advanceAdaptiveTest(ref terrain, far, instance)
    }

    let small = terrain.streamingStats()
    let baseBytes = renderer.meshResidentBytes() - small.refinedBytes
    let budget = renderer.meshMemoryBudget
    Swag.require(small.refinedTriangles == 160 and small.refinedBytes > 0)
    Swag.require(small.refinementTopologyBuilds == 1 and small.refinementTopologyBytes == 1920)
    renderer.setMeshMemoryBudget(baseBytes + small.refinedBytes)
    for _ in 8
    {
        let cut = advanceAdaptiveTest(ref terrain, near, instance)
        Swag.require(cut.refinedPatches == 1 and cut.refinedBytes == small.refinedBytes and cut.refinedTriangles == small.refinedTriangles)
        Swag.require(not terrain.refinement.ticket.isValid() and cut.refinementTopologyBuilds == 1)
    }

    renderer.setMeshMemoryBudget(budget)
    for _ in 12
    {
        discard advanceAdaptiveTest(ref terrain, near, instance)
    }

    let large = terrain.streamingStats()
    Swag.require(large.refinedPatches == 1 and large.refinedTriangles == 544 and large.refinedBytes > small.refinedBytes)
    Swag.require(large.refinementTopologyBuilds == 2 and large.refinementTopologyBytes == 8448)
    for _ in 8
    {
        let cut = advanceAdaptiveTest(ref terrain, boundary, instance)
        Swag.require(cut.refinedPatches == 1 and cut.refinedBytes == large.refinedBytes)
        Swag.require(not terrain.refinement.ticket.isValid())
    }

    let patch = ref terrain.refinement.patches[0]
    let primitive = patch.request.primitive
    let streamed = patch.base.vertices
    for _ in 4
    {
        discard advanceAdaptiveTest(ref terrain, far, instance)
    }

    // The blend has reached zero on the device. Keep an older draw pending on
    // another queue while the renderer restores the original streamed buffers.
    device.holdQueues = true
    let commands = CommandList{}
    let lists: [1] *const CommandList = [ref commands]
    let draw = expect gpu.submit({queue: .Compute, lists: lists})
    renderer.frames.track(draw)
    renderer.setMeshMemoryBudget(baseBytes + large.refinedBytes)
    for _ in 5
    {
        let cut = advanceAdaptiveTest(ref terrain, far, instance)
        Swag.require(cut.refinedPatches == 0 and cut.refinedTriangles == 0 and cut.refinedBytes == large.refinedBytes)
        Swag.require(renderer.primitives[primitive].vertices == streamed and renderer.meshResidentBytes() == renderer.meshMemoryBudget)
        Swag.require(not gpu.isComplete(draw))
    }

    device.holdQueues = false
    let queue = cast(u32, draw.queue)
    device.queueDone[queue] = draw.value
    for _ in 8
    {
        discard advanceAdaptiveTest(ref terrain, far, instance)
    }

    for _ in 8
    {
        let cut = advanceAdaptiveTest(ref terrain, boundary, instance)
        Swag.require(cut.refinedPatches == 1 and cut.refinedBytes == small.refinedBytes and cut.refinedTriangles == small.refinedTriangles)
        Swag.require(not terrain.refinement.ticket.isValid())
    }

    let last = terrain.streamingStats()
    Swag.require(last.refinementTopologyBuilds == 3 and last.refinementTopologyBytes == 10368)
    terrain.clear()
    Swag.require(renderer.meshResidentBytes() == eager and world.instanceCount() == 0)
    Swag.require(terrain.streamingStats().refinementTopologyBuilds == 0 and terrain.streamingStats().refinementTopologyBytes == 0)
}
