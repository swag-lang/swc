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

// A visible patch first uses the coarse height map, then receives its fine mip with
// a stationary camera. Reusing the already loaded texture must give the same surface.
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
    scene.materials.add(Material{metallic: 0, terrain: {layers: [1, NoMaterial, NoMaterial, NoMaterial]}})
    var layer = Material{metallic: 0}
    layer.setTexture(.MetallicRoughness, {texture: 0})
    scene.materials.add(layer)
    expect scene.writeTerrain(path, {0, 0}, 0, func||(_, _) fail => TerrainSample{}, {cellSize: 4, quads: 4, material: 0, texturePeriod: 512})
    var region = expect TerrainRegion.open(path, 4)

    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings = cpuRenderSettings()
    expect renderer.upload(ref scene)
    renderer.setImageMemoryBudget(1)
    renderer.setImagePriority(0, 1024)
    var world: RenderWorld
    world.extract(ref scene)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {0, 0}, 4, 0, {regionRadius: 0, maxTiles: 1, tessellation: {relief: 0.25, seconds: 0.1, maxPatches: 1, materialHeight: true}})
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
    for 3
    {
        discard expect terrain.updateView(camera, HeightViewSide, 0.025)
        Swag.require(not terrain.refinement.ticket.isValid())
        expect renderer.render(ref world, camera, target, {})
    }

    terrain.clear()
    settleTerrainRelief(ref renderer, ref terrain, ref world, ref camera, target, fineImage: true)
    let warmHeight = terrainCenterHeight(ref renderer, ref world, camera)
    Swag.require(Math.abs(lateHeight - coarseHeight) > 0.002)
    Swag.require(Math.abs(lateHeight - warmHeight) < 1e-4)
}
