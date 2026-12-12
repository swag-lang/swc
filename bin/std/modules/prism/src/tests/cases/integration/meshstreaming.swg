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
