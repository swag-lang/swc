#global private

using Core, Core.Math

// Reflecting one of two instances preserves both silhouettes and their normal-mapped lighting,
// even while the worker that builds material pipelines is busy.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:   IDevice = device
    let features       = gpu.features()
    var scene          = texturedSquare({})
    let texel: [4] u8  = [128, 218, 218, 255]
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, texel))
    scene.materials[0] = lambertian({0.8, 0.6, 0.4})
    scene.materials[0].setTexture(.Normal, {texture: 0})
    for 4
    {
        scene.meshes[0].primitives[0].tangents.add({1, 0, 0, 1})
    }

    scene.nodes[0].translation.x = -1.2
    scene.nodes.add(Node{mesh: 0, translation: {1.2, 0, 0}})
    scene.roots.add(1)
    var world: RenderWorld
    world.extract(scene)
    discard world.addLight({kind: .Directional, intensity: 3}, Matrix4x4.createLookAt({0, 0, 0}, {0, -1, -0.5}, {0, 1, 0}).inverted())
    let instance  = world.instanceOf(1)
    let original  = world.transform(instance)
    var reflected = Matrix4x4.createScale({-1, 1, 1})
    reflected.m[3, 0] = original.m[3, 0]
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    let modes = Renderer.supportsInstanceCulling(features) and features.primitiveIds ? 2 : 1
    for mode in modes
    {
        let culls    = mode == 1
        var renderer = expect Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true})
        renderer.settings.samples              = 1
        renderer.settings.toneMapper           = .Clamp
        renderer.settings.solarSky.enabled     = false
        renderer.settings.environmentIntensity = 0
        renderer.settings.shadows.enabled      = false
        renderer.settings.gpuCulling           = culls
        renderer.settings.gpuOcclusion         = false
        renderer.settings.visibilityBuffer     = culls
        renderer.settings.screenSpace.enabled  = culls
        expect renderer.upload(scene)
        for 4
        {
            device.waitForShaderCooks()
            device.swapCooked()
            expect renderer.render(ref world, camera, target, {})
        }

        Swag.require(renderer.gpuCulling.instanced == culls)
        Swag.require(renderer.visibilityFrame == culls)
        let baseline = expect gpu.readTarget(target)
        Swag.require(baseline.pixelColor(32, 32).r > 80 and baseline.pixelColor(64, 32).r > 80)
        device.waitForShaderCooks()
        device.swapCooked()
        let before = device.stats()
        var gate   = Sync.Event.create()
        var blocked: Swag.Work
        blocked.submit(func|ref gate|() { discard expect gate.waitFor(15_000_ms) }, .Background, ref device.cookDispatcher)
        defer
        {
            gate.signal()
            blocked.wait()
        }

        world.setTransform(instance, reflected)
        expect renderer.render(ref world, camera, target, {})
        let image = expect gpu.readTarget(target)
        Swag.require(blocked.isPending())
        Swag.require(renderer.gpuCulling.instanced == culls)
        Swag.require(image.pixelColor(64, 32).r > 80, "the reflected instance disappeared while the pipeline worker was busy")
        Swag.require(image.pixels.toSlice() == baseline.pixels.toSlice(), "reflection changes the silhouette or the tangent frame")

        world.setTransform(instance, original)
        expect renderer.render(ref world, camera, target, {})
        let restored = expect gpu.readTarget(target)
        Swag.require(restored.pixels.toSlice() == baseline.pixels.toSlice())
        let after = device.stats()
        Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
    }
}
