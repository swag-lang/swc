#global private

using Core, Core.Math

// The first on-demand pick needs only its picking pipeline. A later full
// render must still prepare the camera passes it draws.
#test
{
    for visibility in [false, true]
    {
        var device: RecordingDevice
        device.featureSet.primitiveIds = visibility
        let gpu: IDevice = ref device
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
        renderer.settings.visibilityBuffer = visibility
        if visibility
        {
            renderer.settings.samples = 1
        }
        let scene = screenCube()
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        // Upload primes the regular front face. A mirrored instance needs a cold variant.
        world.setTransform(world.instanceOf(0), Matrix4x4.createScale({-1, 1, 1}))
        var camera: OrbitCamera
        camera.fit(scene.bounds())

        let before = device.pipelines.count
        discard expect renderer.pickPixel(ref world, camera, 64, 64, 32, 32)
        let picked = device.pipelines.count - before
        Console.printf("on-demand pick created % graphics pipelines\n", picked)
        Swag.require(picked == 1, "the pick prepared a pipeline outside its pass")
        let target = expect gpu.createTarget({width: 64, height: 64})
        defer gpu.destroyTarget(target)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        Swag.require(device.pipelines.count > before + picked)
        Swag.require(renderer.visibilityFrame == visibility)
    }
}
