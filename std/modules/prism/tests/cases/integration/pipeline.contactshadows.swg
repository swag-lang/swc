#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Contact shadows keep the already drawable image while their first pipeline or a refined
// replacement cooks. Neither frames with a pending variant nor their first adoption wait.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                               deferMaterialPipelines: true, preparePipelines: false})
    with ref renderer.settings
    {
        .samples                          = 1
        .solarSky.enabled                 = false
        .shadows.enabled                  = false
        .bloom.intensity                   = 0
        .screenSpace.enabled              = true
        .screenSpace.occlusion.enabled    = false
        .screenSpace.reflections.enabled  = false
        .screenSpace.diffuse.enabled      = false
        .screenSpace.antiAliasing.enabled = false
        .screenSpace.temporal.jitter      = false
        .contactShadows.enabled           = false
    }

    let scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    discard world.addLight(Light{kind: .Directional, intensity: 3}, Matrix4x4.createIdentity())
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 65, height: 49})
    defer gpu.destroyTarget(target)
    let clear = Vector4{0, 0, 0, 1}
    for _ in 3
    {
        device.waitForShaderCooks()
        expect renderer.render(ref world, camera, target, clear)
    }

    Swag.require(renderer.drawnTriangles > 0 and not renderer.contactShadows.isPrepared())
    var baseline = expect Prism.readTarget(gpu, target)
    renderer.settings.contactShadows.enabled = true
    let lanes = device.pipelineConcurrency()
    for refined in [false, true]
    {
        renderer.settings.contactShadows.refineIntersections = refined
        let variant = cast(u32, refined)
        let before  = device.stats()
        scope
        {
            device.setPipelineConcurrency(0)
            defer device.setPipelineConcurrency(lanes)
            expect renderer.render(ref world, camera, target, clear)
            Swag.require(not renderer.contactShadows.pipelines[variant].isValid(), "the frame built its pending contact-shadow pipeline")
            Swag.require(livePasses(ref renderer, "contact shadows") == variant)
            let pending = expect Prism.readTarget(gpu, target)
            Swag.require(pending.pixels.toSlice() == baseline.pixels.toSlice())
        }

        device.waitForShaderCooks()
        expect renderer.render(ref world, camera, target, clear)
        Swag.require(renderer.contactShadows.pipelines[variant].isValid())
        Swag.require(livePasses(ref renderer, "contact shadows") == 1)
        let after = device.stats()
        Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
        baseline = expect Prism.readTarget(gpu, target)
    }
}
