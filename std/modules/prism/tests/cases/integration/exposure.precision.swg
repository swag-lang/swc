#global private

using Core, Core.Math

// Stepping just across a histogram bin must not make a brighter flat field display darker.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not PostProcess.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.exposure             = {1}
    renderer.settings.environmentIntensity = 0
    renderer.settings.autoExposure         = {enabled: true, localStrength: 0, adaptationSpeed: 0}

    var scene  = texturedSquares(1, {})
    let target = expect gpu.createTarget({width: 131, height: 131})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{distance: 1.5, sceneRadius: 2}

    var previous: u8
    for brightness, index in [1.186_f32, 1.190, 1.195, 1.200]
    {
        scene.materials[0] = {baseColor: {0, 0, 0, 1}, emissive: {brightness, brightness, brightness}, visibleEmissionOnly: true}
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

        let state  = readFloats(gpu, renderer.post.exposure, 0, 4)
        let actual = (expect Prism.readTarget(gpu, target)).pixelColor(60, 60).r
        Swag.check(Math.abs(state[0] - (Math.log2(brightness) + 3)) < 0.006,
                   "the exposure follows the bin center rather than the measured luminance")
        if index != 0
        {
            Swag.check(Math.abs(cast(s32, actual) - cast(s32, previous)) <= 1,
                       "a small light change caused a visible jump in the metered frame")
        }

        previous = actual
    }
}
