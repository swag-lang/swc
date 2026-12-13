#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Repeated boundary crossings and jumps keep only the current corridor active. The catalog
// would exceed the geometry budget if every cell kept its first drawable geometry.
#[Swag.TestTag("stress")]
#test
{
    const Meshes     = 384
    const Ahead      = 4_u64
    const MeshBudget = 32 * 1024_u64
    const TailBytes  = 87_380_u64
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, Meshes, 1)
    let image = writeLevelsFile()
    defer catch File.delete(image.toString())
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    scene.roots.clear()
    addImageFile(ref scene, image)
    scene.textures.add(Texture{image: 0})
    var material: Material
    material.setTexture(.BaseColor, {texture: 0})
    scene.materials.add(material)
    for ref mesh in scene.meshes
    {
        mesh.primitives[0].material = 0
    }

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu, {streamOnUpload: false, cook: {enabled: false}})
    renderer.settings.screenSpace.enabled = false
    renderer.setMeshMemoryBudget(MeshBudget)
    renderer.setImageMemoryBudget(TailBytes)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells  = expect WorldStreaming.create(ref renderer, ref world)
    let origin = Matrix4x4.createIdentity()
    var camera: OrbitCamera
    camera.fit(squareBounds(0))

    var previous = cast(u64, Meshes)
    for step in 48_u64
    {
        let next = step / 12 * 96 + step % 12
        for id in previous until previous + Ahead where id < next or id >= next + Ahead
        {
            cells.remove(id)
        }

        for id in next until next + Ahead
        {
            if id < previous or id >= previous + Ahead
            {
                let placement: [1] StreamCellPlacement = [{cast(u32, id), origin}]
                expect cells.prefetch(id, placement)
            }

            cells.setVisible(id, id != next + Ahead - 1)
        }

        expect renderer.render(ref world, camera, target, {})
        let geometry = renderer.meshStreamingStats()
        let textures = renderer.imageStreamingStats()
        Swag.require(geometry.primitives == Meshes and geometry.active == Ahead and geometry.resident <= Ahead)
        Swag.require(geometry.residentBytes <= MeshBudget and
                     textures.resident <= TailBytes and
                     textures.active == 1)
        Swag.require(world.instanceCount() == Ahead - 1 and world.slotCount() == Ahead - 1)
        previous = next
    }

    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == Ahead)
    let last = renderer.meshStreamingStats()
    Swag.require(last.residentBytes * Meshes / Ahead > MeshBudget)
    cells.clear()
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.meshStreamingStats().residentBytes == 0 and renderer.imageStreamingStats().resident == 0)
}
