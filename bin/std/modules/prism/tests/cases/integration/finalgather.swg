#global private

// Keep one renderer and one target while switching between the two diffuse estimators
// and the diagnostic images. The odd viewport leaves partial tiles on both axes.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or not GlobalIllumination.isSupported(gpu)
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("courtyard-porch.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .High})
    Swag.require(renderer.settings.screenSpace.diffuse.finalGather == .Adaptive)
    renderer.settings.autoExposure.enabled = false
    renderer.settings.solarSky.enabled     = false
    expect renderer.setEnvironment(giSky(), GiSkyOptions)
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 193, height: 145})
    defer gpu.destroyTarget(target)

    const Modes: [5] FinalGatherMode = [.Adaptive, .Confidence, .VisibilityError, .Adaptive, .Off]
    for mode in Modes
    {
        renderer.settings.screenSpace.diffuse.finalGather = mode
        for 4
        {
            expect renderer.render(ref world, camera, target, {})
        }

        let diagnostic = mode == .Confidence or mode == .VisibilityError
        Swag.check((livePasses(ref renderer, "adaptive final gather") > 0) == (mode == .Adaptive))
        Swag.check((livePasses(ref renderer, "probe visibility diagnostics") > 0) == diagnostic)

        // The middle of the floor has a clear view of several world probes.
        // In the verification image, the traced visibility is carried by blue.
        let image = expect gpu.readTarget(target)
        var red, blue: u32
        for y in 112 until 132
        {
            for x in 76 until 116
            {
                let color = image.pixelColor(x, y)
                red  += color.r
                blue += color.b
            }
        }

        if mode == .VisibilityError
        {
            Swag.check(blue > red)
            renderer.settings.screenSpace.diffuse.resolution = .Full
        }
        else
        {
            Swag.check(red > 800 * 20)
        }
    }
}
