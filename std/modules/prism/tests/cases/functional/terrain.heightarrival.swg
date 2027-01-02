#global private

using Core, Core.Math

const HeightViewSide = 33_u32

func settleTerrainRelief(renderer: *Renderer, terrain: *TerrainStreaming, world: *RenderWorld, camera: *const OrbitCamera, target: TargetHandle, fineImage = false)
{
    Threading.waitUntil("the stationary terrain relief settles", func|renderer, terrain, world, camera, target, fineImage|()->bool
    {
        let cut = expect terrain.updateView(deref camera, HeightViewSide, 0.025)
        expect renderer.render(world, deref camera, target, {})
        if cut.refinedPatches != 1 or
           terrain.refinement.ticket.isValid() or
           terrain.refinement.patches[0].blend != 1
        {
            return false
        }

        if not fineImage
        {
            return true
        }

        let image = ref renderer.imageStreaming!.images[0]
        return image.levels.levelCount != 0 and
               image.resident == 0 and
               terrain.refinement.heightChanges == renderer.terrainHeightChanges.load()
    })
}

func terrainCenterHeight(renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera)->f32
{
    let center = HeightViewSide / 2
    let hit    = expect renderer.pickPixel(world, camera, HeightViewSide, HeightViewSide, center, center)
    Swag.require(hit.isValid())
    return hit.position.y
}

// A visible patch first uses the painted layer's coarse height map, then receives its
// fine mip with a stationary camera. A newly built patch must give the same surface.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "late-height.terrain")
    files.names.add("late-height.terrain")
    let texture = writeLevelsFile()
    defer catch File.delete(texture.toString())

    var scene: Scene
    addImageFile(ref scene, texture)
    scene.textures.add(Texture{image: 0})
    scene.textures.add(Texture{image: 0})
    scene.materials.add(Material{metallic: 0, terrain: {layers: [1, 2, NoMaterial, NoMaterial]}})
    scene.materials.add(Material{metallic: 0})
    var layer = Material{metallic: 0}
    layer.setTexture(.MetallicRoughness, {texture: 0})
    scene.materials.add(layer)
    expect scene.writeTerrain(path, {0, 0}, 0, func||(_, _) fail => TerrainSample{weights: {0, 1, 0, 0}},
                              {cellSize: 4, quads: 4, material: 0, texturePeriod: 512})
    var region = expect TerrainRegion.open(path, 4)

    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings = cpuRenderSettings()
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    renderer.setImageMemoryBudget(1)
    renderer.setImagePriority(0, 1024)
    var world: RenderWorld
    world.extract(ref scene)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {0, 0}, 4, 0, {regionRadius: 0, maxTiles: 1, tessellation: {relief: 0.25, seconds: 0.1, maxPatches: 1}})
    expect terrain.mount(ref region)
    let target = expect gpu.createTarget({width: HeightViewSide, height: HeightViewSide})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {2, 0, 2}, distance: 4, pitch: Angle.fromDegrees(85), sceneRadius: 8}

    settleTerrainRelief(ref renderer, ref terrain, ref world, ref camera, target)
    let coarseHeight = terrainCenterHeight(ref renderer, ref world, camera)
    let image        = ref renderer.imageStreaming!.images[0]
    Swag.require(image.resident > 0 and image.resident < image.levels.levelCount)

    renderer.setImageStreamingActive(0, true)
    renderer.setImageMemoryBudget(2 * 1024 * 1024)
    settleTerrainRelief(ref renderer, ref terrain, ref world, ref camera, target, fineImage: true)
    let lateHeight = terrainCenterHeight(ref renderer, ref world, camera)
    for _ in 3
    {
        discard expect terrain.updateView(camera, HeightViewSide, 0.025)
        Swag.require(not terrain.refinement.ticket.isValid())
        expect renderer.render(ref world, camera, target, {})
    }

    terrain.clear()
    settleTerrainRelief(ref renderer, ref terrain, ref world, ref camera, target, fineImage: true)
    let warmHeight = terrainCenterHeight(ref renderer, ref world, camera)
    Swag.require(Math.abs(lateHeight - coarseHeight) > 0.002)
    Swag.require(Math.abs(lateHeight - warmHeight) < 1e-4, "rebaking the painted layer changed its geometry")
}

func sampleTerrainAnchor(renderer: *Renderer, terrain: *TerrainStreaming, world: *RenderWorld, camera: OrbitCamera,
                         cell: WorldCell, anchorHeight: f32)->f32
{
    const Tolerance = 0.05_f32
    discard expect terrain.updateView(camera, HeightViewSide, 0.025)
    let offset = terrainCenterHeight(renderer, world, camera) - anchorHeight
    Swag.require(terrain.hasCoverage(cell))
    Swag.require(terrain.hasCoverage(cell, 0, 0.201))
    Swag.require(terrain.hasCoverage(cell, 0, Tolerance) == (offset <= Tolerance))
    return offset
}

func requireDecorationHeight(terrain: *const TerrainStreaming, scatter: *WorldStreaming, ids: [..] const u64, height: f32)
{
    let world = unwrap scatter.world
    for id in ids
    {
        expect terrain.alignScatterCell(scatter, id)
        if scatter.isVisible(id)
        {
            let entry = unwrap scatter.cells.tryFind(id)
            let slot = entry.value.instances[0].slot
            Swag.require(Math.abs(world.transforms[slot].m[3, 1] - height) < 1e-4)
        }
    }
}

// A tight scatter tolerance follows the published geometry through a reversed
// retreat, an origin shift and the final handoff to the cooked receiver.
#test
{
    let cell = WorldCell{301, -200}
    var files = documentFiles()
    let path = Path.combine(files.directory, "anchor-height.terrain")
    files.names.add("anchor-height.terrain")
    var scene: Scene
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, [255_u8, 255, 0, 255]))
    scene.textures.add(Texture{image: 0})
    scene.materials.add(Material{metallic: 0, terrain: {layers: [1, NoMaterial, NoMaterial, NoMaterial]}})
    var layer = Material{metallic: 0}
    layer.setTexture(.MetallicRoughness, {texture: 0})
    scene.materials.add(layer)
    for _ in 2
    {
        var mesh: Mesh
        var marker = Primitive{material: 1}
        marker.positions.add([Vector3{-0.5, 0, 0}, {0, 1, 0}, {0.5, 0, 0}])
        marker.indices.add([0_u32, 1, 2])
        mesh.primitives.add(#move marker)
        scene.meshes.add(#move mesh)
    }
    expect scene.writeTerrain(path, cell, 0, func||(_, _) fail => TerrainSample{}, {cellSize: 4, quads: 4, material: 0})
    var region = expect TerrainRegion.open(path, 4)
    let receivers = expect region.scatterSurface(cell, 1)
    let anchorHeight = receivers[0].a.y

    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings = cpuRenderSettings()
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    var world: RenderWorld
    world.extract(ref scene)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, cell, 4, 0,
                        {regionRadius: 0, maxTiles: 1, tessellation: {relief: 0.2, radius: 8, seconds: 0.1, maxPatches: 1}})
    expect terrain.mount(ref region)
    let target = expect gpu.createTarget({width: HeightViewSide, height: HeightViewSide})
    defer gpu.destroyTarget(target)
    var camera = OrbitCamera{target: {2, 0, 2}, distance: 4, pitch: Angle.fromDegrees(85), halfHeight: 2, sceneRadius: 8}
    settleTerrainRelief(ref renderer, ref terrain, ref world, ref camera, target)
    let full = sampleTerrainAnchor(ref renderer, ref terrain, ref world, camera, cell, anchorHeight)
    Swag.require(Math.abs(full - 0.2) < 1e-4)

    let instance = InstanceHandle{slot: 0, generation: world.generations[0]}
    var scatter = expect WorldStreaming.create(ref renderer, ref world)
    expect terrain.setScatterOrigin(ref scatter, 2)
    let ids: [2] u64 = [11, 12]
    let scatterCell = WorldCell{cell.x * 2, cell.z * 2 + 1}
    let anchor = Matrix4x4.createScale({0.1, 0.1, 0.1}).multiplied(Matrix4x4.createTranslation({1.25, anchorHeight, 0}))
    for id, index in ids
    {
        var placements: Array!{StreamCellPlacement}
        placements.add({cast(u32, index), anchor})
        expect scatter.prefetchCell(id, scatterCell, #move placements)
        expect terrain.alignScatterCell(ref scatter, id)
        discard scatter.setVisible(id, true)
    }

    requireDecorationHeight(ref terrain, ref scatter, ids, anchorHeight + full)
    expect terrain.setGridOrigin({cell.x + 1, cell.z}, [{ref scatter, 2}])
    camera.target.x -= 4
    let rebased = sampleTerrainAnchor(ref renderer, ref terrain, ref world, camera, cell, anchorHeight)
    Swag.require(Math.abs(rebased - full) < 1e-4 and world.contains(instance))
    requireDecorationHeight(ref terrain, ref scatter, ids, anchorHeight + rebased)
    let detail = unwrap scatter.cells.tryFind(ids[0])
    Swag.require(Math.abs(world.transforms[detail.value.instances[0].slot].m[3, 0] + 2.75) < 1e-4)
    let children: [1] u64 = [ids[0]]
    discard scatter.setVisible(ids[0], false)
    discard scatter.advanceDetail(ids[1], children, true, 0.1)
    Swag.require(scatter.isVisible(ids[0]) and scatter.isVisible(ids[1]))

    var far = camera
    far.distance = 20
    discard sampleTerrainAnchor(ref renderer, ref terrain, ref world, far, cell, anchorHeight)
    let falling = sampleTerrainAnchor(ref renderer, ref terrain, ref world, far, cell, anchorHeight)
    Swag.require(falling > 0.05 and falling < full)
    requireDecorationHeight(ref terrain, ref scatter, ids, anchorHeight + falling)
    for _ in 5
    {
        discard sampleTerrainAnchor(ref renderer, ref terrain, ref world, camera, cell, anchorHeight)
    }

    let restored = sampleTerrainAnchor(ref renderer, ref terrain, ref world, camera, cell, anchorHeight)
    Swag.require(Math.abs(restored - full) < 1e-4)
    requireDecorationHeight(ref terrain, ref scatter, ids, anchorHeight + restored)
    for _ in 6
    {
        discard sampleTerrainAnchor(ref renderer, ref terrain, ref world, far, cell, anchorHeight)
    }

    let removed = sampleTerrainAnchor(ref renderer, ref terrain, ref world, far, cell, anchorHeight)
    Swag.require(Math.abs(removed) < 1e-4 and terrain.streamingStats().refinedBytes == 0)
    requireDecorationHeight(ref terrain, ref scatter, ids, anchorHeight)
    Swag.require(world.instanceCount() == 3 and world.contains(instance))
}
