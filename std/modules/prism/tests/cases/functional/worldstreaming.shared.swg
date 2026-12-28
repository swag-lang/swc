#global private

using Core, Core.Math

func texturedDeferredSphere(files: *DocumentFiles)->Scene
{
    let path  = writeSpheresDocument(files, 1, 0)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})

    var pixels = Pixel.Image.create(4, 4, .RGBA8)
    pixels.fill(Pixel.Color.fromRgb(200, 80, 60))
    var png = expect pixels.encode("sphere.png")
    addImageFile(ref scene, files.write("sphere.png", unwrap png.toSlice()))
    scene.textures.add(Texture{image: 0})
    var material: Material
    material.setTexture(.BaseColor, {texture: 0})
    scene.meshes[0].primitives[0].material = cast(u32, scene.materials.count)
    scene.materials.add(material)
    return scene
}

// Two controllers can request the same ordinary deferred mesh and BaseColor image.
// Removing one cell keeps both assets requested until the other cell leaves.
#test
{
    var files  = documentFiles()
    var scene  = texturedDeferredSphere(ref files)
    let bounds = scene.bounds()
    scene.roots.clear()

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

// The visible scene instance and a hidden cell each keep the same streamed assets active.
#test
{
    var files = documentFiles()
    let scene = texturedDeferredSphere(ref files)

    for removeCellFirst in [true, false]
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)

        // Direct demand can be set before the controller exists or while its cell owns the assets.
        if removeCellFirst
        {
            renderer.setMeshStreamingActive(0, true)
            renderer.setImageStreamingActive(0, true)
        }

        var cells = expect WorldStreaming.create(ref renderer, ref world)
        expect cells.prefetch(1, [{mesh: 0, transform: Matrix4x4.createIdentity()}])
        if not removeCellFirst
        {
            renderer.setMeshStreamingActive(0, true)
            renderer.setImageStreamingActive(0, true)
        }

        let target = expect gpu.createTarget({width: 16, height: 16})
        defer gpu.destroyTarget(target)
        var camera: OrbitCamera
        camera.fit(scene.bounds())
        let arrived = func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1 and renderer.imageStreamingStats().drawable == 1
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, arrived)
        Swag.require(cells.isReady(1) and world.instanceCount() == 1)
        let triangles = renderer.meshStreamingStats().drawnTriangles
        Swag.require(triangles != 0)

        if removeCellFirst
        {
            Swag.require(cells.remove(1))
        }
        else
        {
            renderer.setMeshStreamingActive(0, false)
            renderer.setImageStreamingActive(0, false)
        }

        for _ in 3
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
            Swag.check(renderer.meshStreamingStats().drawnTriangles == triangles)
            Swag.check(renderer.imageStreamingStats().drawable == 1)
        }

        if removeCellFirst
        {
            renderer.setMeshStreamingActive(0, false)
            renderer.setImageStreamingActive(0, false)
        }
        else
        {
            Swag.require(cells.remove(1))
        }

        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        Swag.check(world.instanceCount() == 1 and renderer.meshStreamingStats().drawnTriangles == 0)
        Swag.check(renderer.meshStreamingStats().active == 0 and renderer.imageStreamingStats().active == 0)
        Swag.check(renderer.meshStreamingStats().resident == 0 and renderer.imageStreamingStats().drawable == 0)
    }
}
