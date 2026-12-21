#global private

using Core, Core.Math

// Two controllers can request the same ordinary deferred mesh and BaseColor image.
// Removing one cell keeps both assets requested until the other cell leaves.
#test
{
    var files  = documentFiles()
    let path   = writeSpheresDocument(ref files, 1, 0)
    var scene  = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let bounds = scene.bounds()
    scene.roots.clear()

    var pixels = Pixel.Image.create(4, 4, .RGBA8)
    pixels.fill(Pixel.Color.fromRgb(200, 80, 60))
    var png = expect pixels.encode("sphere.png")
    addImageFile(ref scene, files.write("sphere.png", unwrap png.toSlice()))
    scene.textures.add(Texture{image: 0})
    var material: Material
    material.setTexture(.BaseColor, {texture: 0})
    scene.meshes[0].primitives[0].material = cast(u32, scene.materials.count)
    scene.materials.add(material)

    for resident in [false, true]
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        var first    = expect WorldStreaming.create(ref renderer, ref world)
        let identity = Matrix4x4.createIdentity()
        expect first.prefetch(1, [{mesh: 0, transform: identity}])
        Swag.require(first.setVisible(1, true))

        // Creating another controller must preserve the references already owned by the first.
        var second = expect WorldStreaming.create(ref renderer, ref world)
        expect second.prefetch(1, [{mesh: 0, transform: identity}])
        Swag.require(second.setVisible(1, true) and world.instanceCount() == 2)

        let target = expect gpu.createTarget({width: 16, height: 16})
        defer gpu.destroyTarget(target)
        var camera: OrbitCamera
        camera.fit(bounds)
        let arrived = func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1 and renderer.imageStreamingStats().drawable == 1
        if resident
        {
            drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, arrived)
            Swag.require(first.isReady(1) and second.isReady(1))
        }

        if resident
        {
            first.clear()
        }
        else
        {
            Swag.require(first.remove(1))
        }

        Swag.require(not first.contains(1) and world.instanceCount() == 1)
        let active = renderer.meshStreamingStats().active == 1 and renderer.imageStreamingStats().active == 1
        Swag.check(active)
        if active
        {
            if not resident
            {
                drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, arrived)
            }

            Swag.check(second.isReady(1))
        }

        second.clear()
        Swag.check(world.instanceCount() == 0)
        Swag.check(renderer.meshStreamingStats().active == 0 and renderer.imageStreamingStats().active == 0)
        Swag.check(renderer.meshStreamingStats().resident == 0 and renderer.imageStreamingStats().drawable == 0)
    }
}
