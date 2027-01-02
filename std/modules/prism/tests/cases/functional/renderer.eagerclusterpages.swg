#global private

using Core, Core.Math

// Only the dense static opaque mesh enters the existing page-cook path. All
// single-level meshes draw immediately. A streamed one waits for the base.
func checkEagerClusterCook(rawPages: bool)
{
    let dense = clusterPageShape(16)
    Swag.require(dense.indices.count / 3 >= MeshPageCook.MinTriangles)

    var scene: Scene
    scene.materials.add(Material{alphaMode: .Blend})
    var skin: Skin
    skin.joints.add(5)
    skin.inverseBindMatrices.add(Matrix4x4.createIdentity())
    scene.skins.add(#move skin)

    for index in 5
    {
        var primitive = dense
        var mesh: Mesh
        var node = Node{mesh: cast(u32, index), translation: {cast(f32, index) * 3, 0, 0}}
        switch index
        {
        case 1:
            primitive.material = 0

        case 2:
            var influences: SkinInfluences
            influences.joints.resize(primitive.positions.count * 4)
            influences.weights.resize(primitive.positions.count)
            for ref weights in influences.weights
            {
                deref weights = {1, 0, 0, 0}
            }

            primitive.influences.add(#move influences)
            node.skin = 0

        case 3:
            var target: MorphTarget
            target.positions.resize(primitive.positions.count)
            target.positions[0] = {0, 0.1, 0}
            primitive.targets.add(#move target)
            mesh.weights.add(0.5)

        case 4:
            primitive.indices.resize((MeshPageCook.MinTriangles - 1) * 3)

        default:
            break
        }

        mesh.primitives.add(#move primitive)
        scene.meshes.add(#move mesh)
        scene.nodes.add(#move node)
        scene.roots.add(cast(u32, index))
    }

    scene.nodes.add(Node{translation: {6, 0, 0}})
    scene.roots.add(5)

    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)

    // First miss has no workspace. The second run produces the hierarchy.
    // The third reads it with the original tiny budget, without making a clone.
    // The last run repairs a truncated local pack from the same decoded source.
    var damagedPath: String
    var damagedPack: Array!{u8}
    for pass in 4
    {
        // A renderer keeps the pack that it reads open: it is damaged once that renderer is gone.
        if pass == 3
        {
            discard expect File.writeAllBytes(damagedPath, damagedPack.toSlice()[until Streaming.Pack.Alignment])
        }

        let options = CookOptions{directory: directory, racyWindow: 0, environments: false, rawMeshPages: rawPages,
                                  cookMemoryBudget: pass % 2 ? Cook.DefaultMemoryBudget : 4 * 1024 * 1024}
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: options, brdfTableSize: 8, brdfTableSamples: 4})
        renderer.settings.shadows.enabled = false
        expect renderer.setEnvironment(Pixel.Image.create(8, 4, .RGBF32), {cubeSize: 16, specularSize: 16, sheenSize: 16})
        renderer.setMeshLevelFade(0)
        expect renderer.upload(ref scene)
        for mesh, index in scene.meshes
        {
            Swag.require(mesh.primitives[0].deferred.isEmpty())
            Swag.require(renderer.primitives[index].indexCount == (index ? mesh.primitives[0].indices.count : 0))
        }

        Swag.require(renderer.meshStreamingStats().primitives == 1)
        Swag.require(not renderer.cullPrimitives[0] and renderer.cullPrimitives[4])
        let streaming = unwrap renderer.meshStreaming
        Swag.require(streaming.meshes[0].primitive == 0)
        let cache = unwrap renderer.cookCache
        if not pass
        {
            drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.primitives[0].indexCount != 0)
            Swag.require(renderer.cookStats().meshCookLimited == 1)
            Swag.require(renderer.primitives[0].indexCount < dense.indices.count and cache.stats().published == 0)
            Swag.require(renderer.meshStreamingStats().resident == 1 and renderer.meshStreamingStats().failed == 0)
            continue
        }

        drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.primitives[0].indexCount != 0)
        Swag.require(renderer.primitives[0].indexCount < dense.indices.count)
        drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().regions > 0)
        let stats = renderer.meshStreamingStats()
        Swag.require(stats.failed == 0 and stats.primitives == 1 and stats.drawnTriangles > 0)

        let path = cache.localPath(MeshCook.cooker(), streaming.meshes[0].cook.key)
        let pack = expect File.readAllBytes(path)
        let index = expect Streaming.Pack.Index.parse(pack.toSlice())
        Swag.require(index.find(MeshPageCook.Resource) != Streaming.Pack.NoResource)
        let clusters = readMeshClusters(ref index, cast(u32, dense.indices.count))
        Swag.require(not clusters.isEmpty())
        for ref cluster in clusters.clusters
        {
            Swag.require(cluster.uploadReady == rawPages)
        }
        if pass == 2
        {
            Swag.require(cache.stats().localHits > 0 and cache.stats().published == 0)
            Swag.require(cache.stats().cookMemoryPeak == 0)
            damagedPath = path
            damagedPack = pack
        }
        else
        {
            Swag.require(cache.stats().published == 1)
        }
    }
}

#test
{
    checkEagerClusterCook(false)
    checkEagerClusterCook(true)
}

// The meshes of a scene that fit the cook budget one at a time wait for each other. None of them
// falls back to a coarse level because the others were prepared first.
#test
{
    var scene: Scene
    for index in 4
    {
        var primitive = clusterPageShape(16)
        for ref position in primitive.positions
        {
            position.y *= 1 + cast(f32, index)
        }

        var mesh: Mesh
        mesh.primitives.add(#move primitive)
        scene.meshes.add(#move mesh)
        scene.nodes.add(Node{mesh: cast(u32, index), translation: {cast(f32, index) * 3, 0, 0}})
        scene.roots.add(cast(u32, index))
    }

    let shape     = ref scene.meshes[0].primitives[0]
    let workspace = MeshCook.hierarchyBytes(shape.positions.count, shape.indices.count)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)

    // Half a workspace more holds the four snapshots, and never two cooks.
    let options = CookOptions{directory: directory, racyWindow: 0, environments: false, cookMemoryBudget: workspace + workspace / 2}
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: options, brdfTableSize: 8, brdfTableSamples: 4})
    renderer.settings.shadows.enabled = false
    expect renderer.setEnvironment(Pixel.Image.create(8, 4, .RGBF32), {cubeSize: 16, specularSize: 16, sheenSize: 16})
    expect renderer.upload(ref scene)
    let cache = unwrap renderer.cookCache
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => (unwrap renderer.cookCache).stats().published == 4)
    Swag.check(cache.stats().meshCookLimited == 0 and renderer.meshStreamingStats().failed == 0)
    Swag.check(cache.stats().cookMemoryPeak <= options.cookMemoryBudget)
    for ref mesh in (unwrap renderer.meshStreaming).meshes
    {
        Swag.check(not mesh.limitedCook and not mesh.waitingCook)
    }
}

// A replacement can reserve a cold eager cook before a later allocation fails.
// The aborted snapshot returns that workspace without starting a cache write.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference,
                                               cook: {directory: directory, textures: false, environments: false}})
    let original = texturedSquare({})
    expect renderer.upload(ref original)
    settleUploadedImages(ref renderer)
    let vertices = renderer.primitives[0].vertices
    let live     = device.liveCount()

    var replacement = texturedSquares(2, {})
    replacement.images.add(Pixel.Image.create(4, 4, .RGBA8))
    replacement.images.add(Pixel.Image.create(4, 4, .RGBA8))
    let material = replacement.meshes[0].primitives[0].material
    replacement.meshes[0].primitives[0] = clusterPageShape(16)
    replacement.meshes[0].primitives[0].material = material
    Swag.require(replacement.meshes[0].primitives[0].triangleCount() >= MeshPageCook.MinTriangles)

    device.textureQuota = 0
    requireError(try renderer.upload(ref replacement), message: "the recording device is out of texture memory")
    let stats = renderer.cookStats()
    Swag.require(stats.cookMemoryPeak > 0 and stats.cookMemoryReserved == 0 and stats.published == 0)
    Swag.require(device.liveCount() == live and renderer.primitives[0].vertices == vertices)
}
