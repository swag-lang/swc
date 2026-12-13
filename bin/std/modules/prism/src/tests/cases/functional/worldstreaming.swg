#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Mounts one pack while another may still be loading. Existing scene instances and catalog
// indices survive while both packs deliver geometry and images from their own file ranges.
#test
{
    var files = documentFiles()
    let first = expect WorldPack.open(writeWorldPack(ref files, "first.swagpack", 4, 30).toString())
    let other = writeWorldPack(ref files, "second.swagpack", 8, 220)
    let scene = texturedSquares(1, {})
    var world: RenderWorld
    world.extract(ref scene)
    let original        = world.instanceOf(0)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {streamOnUpload: false})
    renderer.settings.screenSpace.enabled = false
    renderer.settings.emissiveLights      = true
    expect renderer.upload(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)

    let firstMount = expect cells.mountPack(ref first)
    Swag.require(firstMount.firstMesh == 1 and firstMount.meshCount == 1)
    let origin = Matrix4x4.createIdentity()
    let firstCell: [1] StreamCellPlacement = [{firstMount.firstMesh, origin}]
    expect cells.prefetch(1, firstCell)
    cells.setVisible(1, true)
    var commands: Commands.Catalog
    expect cells.registerCommands(ref commands, "world", "Test World")
    Swag.require(commands.entries("world").count == 2)
    var invalid: Swag.Error
    catch commands.run("world", WorldStreaming.MountPack.name, ["--path="]) into invalid
    Swag.require(not invalid.isEmpty())
    var secondMount: WorldPackMount
    let argument = Format.toString("--path=%", other)
    expect commands.run("world", WorldStreaming.MountPack.name, [argument.toString()], func|ref secondMount|(value) fail
    {
        if value is WorldPackMount as result
        {
            secondMount = deref result
        }
    })
    Swag.require(secondMount.firstMesh == 2 and secondMount.meshCount == 1)
    let secondCell: [1] StreamCellPlacement = [{secondMount.firstMesh, origin}]
    expect cells.prefetch(2, secondCell)
    cells.setVisible(2, true)
    Swag.require(world.contains(original) and world.instanceCount() == 3)

    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 2 and renderer.meshStreamingStats().resident == 2)
    Swag.require(cells.isReady(1) and cells.isReady(2))
    Swag.require(renderer.imageStreamingStats().resident == 4 * 4 * 4 + 8 * 8 * 4)
    Swag.require(renderer.meshStreamingStats().proxies == 2)
    cells.remove(1)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(world.contains(original) and cells.isReady(2) and world.instanceCount() == 2)
    Swag.require(renderer.imageStreamingStats().resident == 8 * 8 * 4)
    Swag.require(renderer.meshStreamingStats().proxies == 1)
}

// Prefetches two cells sharing a mesh and texture. Leaving one releases only its instances and
// unique geometry. Leaving both frees every level and tracing proxy, and the same catalog can
// then accept a cell again without growing its geometry slot arrays.
#test
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 2, 2)
    let image = writeLevelsFile()
    defer catch File.delete(image.toString())
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    scene.roots.clear()
    addImageFile(ref scene, image)
    scene.textures.add(Texture{image: 0})
    var material: Material
    material.setTexture(.BaseColor, {texture: 0})
    scene.materials.add(material)
    scene.meshes[0].primitives[0].material = 0
    scene.meshes[1].primitives[0].material = 0

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var world:  RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {streamOnUpload: false, cook: {directory: cache, racyWindow: 0}})
    renderer.settings.screenSpace.enabled = false
    renderer.settings.emissiveLights      = true
    expect renderer.upload(ref scene)
    let images = unwrap renderer.imageStreaming
    let meshes = unwrap renderer.meshStreaming
    Swag.require(images.loader.isIdle() and meshes.loader.isIdle())
    Swag.require(renderer.imageStreamingStats().images == 1 and renderer.imageStreamingStats().active == 0)
    Swag.require(renderer.meshStreamingStats().primitives == 2 and renderer.meshStreamingStats().active == 0)

    var cells                           = expect WorldStreaming.create(ref renderer, ref world)
    let origin                          = Matrix4x4.createIdentity()
    let first:  [2] StreamCellPlacement = [{0, origin}, {1, origin}]
    let second: [2] StreamCellPlacement = [{0, origin}, {0, origin}]
    expect cells.prefetch(10, first)
    expect cells.prefetch(20, second)
    var duplicate: Swag.Error
    catch cells.prefetch(10, []) into duplicate
    Swag.require(not duplicate.isEmpty())
    Swag.require(world.instanceCount() == 0 and not cells.isReady(10))

    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    for 1000
    {
        expect renderer.render(ref world, camera, target, {})
        if cells.isReady(10) and cells.isReady(20)
        {
            break
        }

        Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
    }

    Swag.require(cells.isReady(10) and cells.isReady(20))
    Swag.require(renderer.imageStreamingStats().resident == 87_380)
    Swag.require(renderer.meshStreamingStats().cooked == 2)
    let slots = renderer.meshLevels.count
    Swag.require(cells.setVisible(10, true) and cells.setVisible(20, true))
    Swag.require(cells.setVisible(20, true) and world.instanceCount() == 4)

    Swag.require(cells.remove(10))
    Swag.require(world.instanceCount() == 2 and cells.isReady(20))
    Swag.require(renderer.meshStreamingStats().active == 1 and renderer.meshStreamingStats().resident == 1)
    Swag.require(renderer.imageStreamingStats().active == 1)
    Swag.require(cells.setVisible(20, false) and world.instanceCount() == 0 and cells.isReady(20))
    cells.clear()
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.meshStreamingStats().residentBytes == 0 and renderer.meshStreamingStats().proxies == 0)
    Swag.require(renderer.imageStreamingStats().resident == 0)

    expect cells.prefetch(10, second)
    Swag.require(cells.setVisible(10, true))
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1)
    Swag.require(renderer.meshLevels.count == slots and world.instanceCount() == 2)
}

// Two images sharing the white placeholder can use different maps in the same traced material.
// Cancelling one stream leaves its slot on the placeholder, including after the other arrives.
#test
{
    let path = writeLevelsFile()
    defer catch File.delete(path.toString())
    var scene = texturedSquares(2, {})
    addImageFile(ref scene, path)
    addImageFile(ref scene, path)
    scene.materials[0].setTexture(.Emissive, {texture: 1})
    scene.roots.clear()
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {streamOnUpload: false})
    renderer.settings.emissiveLights = true
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    let placeholder = renderer.colorEntries[0].index
    Swag.require(placeholder == renderer.colorEntries[1].index)

    renderer.setImageStreamingActive(1, true)
    renderer.setImageStreamingActive(1, false)
    renderer.setImageStreamingActive(0, true)
    let streaming = unwrap renderer.imageStreaming
    Swag.helpUntil(func|streaming|()->bool => streaming.loader.isIdle())
    expect renderer.render(ref world, camera, target, {})
    Swag.helpUntil(func|streaming|()->bool => streaming.loader.isIdle())
    expect renderer.render(ref world, camera, target, {})
    let resident = renderer.rayScene.materials[0].textures
    Swag.require(resident[0] != placeholder and resident[3] == placeholder)
    Swag.require(renderer.imageStreamingStats().drawable == 1)

    renderer.setImageStreamingActive(0, false)
    expect renderer.render(ref world, camera, target, {})
    let neutral = renderer.rayScene.materials[0].textures
    Swag.require(neutral[0] == placeholder and neutral[3] == placeholder)
    Swag.require(renderer.imageStreamingStats().resident == 0)
}
