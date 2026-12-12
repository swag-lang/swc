#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Draws `count` frames of the uploaded `scene` seen through `camera` into `target`, and reads
// the last one.
func drawFrames(gpu: Prism.IDevice, renderer: *Prism.Renderer, scene: *const Prism.Scene, camera: Prism.OrbitCamera, target: Prism.TargetHandle, count: u32)->Pixel.Image
{
    var world: Prism.RenderWorld
    world.extract(scene)
    for count
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    return expect gpu.readTarget(target)
}

// Requires every pixel of `image` to be black: nothing but the background was drawn.
func requireBackground(image: Pixel.Image)
{
    for y in image.height
    {
        for x in image.width
        {
            let pixel = image.pixelColor(x, y)
            Swag.require(pixel.r == 0 and pixel.g == 0 and pixel.b == 0, "a primitive not resident was drawn")
        }
    }
}

// Requires two frames to hold the same pixels.
func requireSameFrame(a, b: Pixel.Image)
{
    Swag.require(a.width == b.width and a.height == b.height and a.pixelFormat == b.pixelFormat)
    Swag.require(a.pixels.toSlice() == b.pixels.toSlice(), "the streamed frame differs from the synchronous one")
}

// A scene whose primitives stream from their files draws none of them while they are paused,
// gains at most one per frame under a budget of one byte, and once all are resident draws the
// frame of the same scene read at import, pixel for pixel: plain buffer views of a GLB file,
// meshopt views decoded on loader workers, and a Draco primitive.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.toneMapper = .Clamp
    renderer.settings.screenSpace.enabled = false
    renderer.setMeshUploadBudget(1)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    var files = documentFiles()
    let paths: [3] String = [testFixturePath("khronos/texture-coordinate-test.glb"), writeMeshoptCube(ref files), writeDracoAvocado(ref files)]
    for path in paths
    {
        var plain    = expect Prism.Scene.load(path.toString())
        var deferred = expect Prism.Scene.load(path.toString(), {deferMeshBuffers: true})
        var camera: Prism.OrbitCamera
        camera.fit(plain.bounds())

        var primitiveCount = 0_u32
        for mesh in plain.meshes
        {
            primitiveCount += cast(u32, mesh.primitives.count)
        }

        expect renderer.upload(ref deferred)
        var stats = renderer.meshStreamingStats()
        Swag.require(stats.primitives == primitiveCount and stats.resident == 0)

        // Paused, the primitives are not drawn, whatever their loads had reached.
        for mesh in deferred.meshes.count
        {
            renderer.setMeshPriority(cast(u32, mesh), 0)
        }

        requireBackground(drawFrames(gpu, ref renderer, ref deferred, camera, target, 2))
        Swag.require(renderer.meshStreamingStats().resident == 0)
        for mesh in deferred.meshes.count
        {
            renderer.setMeshPriority(cast(u32, mesh), 1)
        }

        // One primitive a frame arrives under the budget, until all are resident.
        var resident = 0_u32
        for 10000
        {
            discard drawFrames(gpu, ref renderer, ref deferred, camera, target, 1)
            stats = renderer.meshStreamingStats()
            Swag.require(stats.failed == 0 and stats.resident <= resident + 1)
            resident = stats.resident
            if resident == primitiveCount
            {
                break
            }

            Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
        }

        Swag.require(resident == primitiveCount, "the streamed primitives did not arrive")
        Swag.require(stats.loader.stagingBytes == 0 and stats.bytes > 0)
        let streamed = drawFrames(gpu, ref renderer, ref deferred, camera, target, 2)

        expect renderer.upload(ref plain)
        Swag.require(renderer.meshStreamingStats().primitives == 0)
        requireSameFrame(streamed, drawFrames(gpu, ref renderer, ref plain, camera, target, 2))
    }
}

// A primitive cooked into levels of detail draws the same frame as the synchronous upload once
// no error is allowed, whether the renderer cooked it in this run or streams it from its pack:
// from afar the warm renderer reads and draws a coarse level, then reads the finer ones the
// closer view needs, level zero last. A sphere and the Draco avocado, with its seams.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    var files = documentFiles()
    let paths: [2] String = [writeSpheresDocument(ref files, 1, 4), writeDracoAvocado(ref files)]
    for path in paths
    {
        let directory = cookDirectory()
        defer catch Directory.delete(directory, true)
        var plain    = expect Prism.Scene.load(path.toString())
        var deferred = expect Prism.Scene.load(path.toString(), {deferMeshBuffers: true})
        var near: Prism.OrbitCamera
        near.fit(plain.bounds())
        var far = near
        far.distance    *= 200
        far.sceneRadius *= 200

        var reference = expect Prism.Renderer.create(gpu)
        reference.settings.toneMapper = .Clamp
        reference.settings.screenSpace.enabled = false
        expect reference.upload(ref plain)
        let expected = drawFrames(gpu, ref reference, ref plain, near, target, 2)

        var world: Prism.RenderWorld
        world.extract(ref deferred)
        for run in 2
        {
            var renderer = expect Prism.Renderer.create(gpu, {cook: {directory: directory, racyWindow: 0}})
            renderer.settings.toneMapper = .Clamp
            renderer.settings.screenSpace.enabled = false
            expect renderer.upload(ref deferred)
            drawMeshesUntil(ref renderer, ref world, far, target, func(renderer: *Prism.Renderer)->bool => renderer.meshStreamingStats().resident == 1)
            var stats = renderer.meshStreamingStats()
            Swag.require(stats.cooked == 1 and stats.levels > 1 and stats.failed == 0)
            if run == 1
            {
                // The warm renderer holds the coarse levels alone from afar.
                Swag.require(stats.residentLevels < stats.levels and stats.drawnTriangles < cast(u64, deferred.meshes[0].primitives[0].deferred.indexCount / 3))
            }

            renderer.setMeshLevelError(0)
            drawMeshesUntil(ref renderer, ref world, near, target, func(renderer: *Prism.Renderer)->bool => renderer.meshStreamingStats().residentLevels == renderer.meshStreamingStats().levels)
            requireSameFrame(drawFrames(gpu, ref renderer, ref deferred, near, target, 2), expected)
        }
    }
}
