#global private

using Core, Core.Math

// Opening a scene with manual probe spacing must retain the scene fit for a
// later switch to Auto, as when resetting a Scope view without reloading it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu)
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("courtyard-porch.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu)
    renderer.settings.setQuality(.High)
    renderer.settings.globalIllumination.probeSpacing = 1
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.globalIllumination.volume.spacing[1] == 2)

    renderer.settings.globalIllumination.probeSpacing = 0
    camera.target.x += 5.98
    expect renderer.render(ref world, camera, target, {})
    let middle = renderer.globalIllumination.volume.spacing[1]
    Swag.check(middle == 1.5, Format.toString("Courtyard middle probe spacing after switching to Auto: %", middle))
}

// Panning from the authored camera into the arcade keeps the far wall lit.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu)
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("courtyard-porch.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    with ref renderer.settings
    {
        .setQuality(.High)
        .samples = 1
        .autoExposure.enabled = false
        .screenSpace.enabled  = false
        .solarSky.enabled     = false
    }

    var sky    = Pixel.Image.create(16, 8, .RGBF32)
    let texels = cast([*] f32, sky.pixels.storage())
    for channel in 16 * 8 * 3
    {
        texels[channel] = 0.5
    }

    expect renderer.setEnvironment(sky, {cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16,
                                         irradianceSize: 8, sheenSize: 8, sheenSamples: 8})
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 192, height: 128})
    defer gpu.destroyTarget(target)
    for 40
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let start = camera.target.x
    for frame in 36
    {
        camera.target.x = start - 5.98 * cast(f32, frame + 1) / 36
        expect renderer.render(ref world, camera, target, {})
    }

    for 48
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let image = expect gpu.readTarget(target)

    func meanRed(image: Pixel.Image, x0, x1, y0, y1: u32)->f32
    {
        var sum = 0_f32
        for y in y0 until y1
        {
            for x in x0 until x1
            {
                sum += cast(f32, image.pixelColor(x, y).r)
            }
        }

        return sum / cast(f32, (x1 - x0) * (y1 - y0))
    }

    // Both patches have the same red material. The back wall should still
    // receive daylight through the open side, like the nearer panels.
    let backWall = meanRed(image, 89, 92, 57, 69)
    let panel    = meanRed(image, 48, 53, 58, 76)
    Swag.check(panel > 20 and backWall > panel * 0.6,
               Format.toString("arcade indirect light: back wall %, near panel %", backWall, panel))

    // At the foot of the same wall, the open side of the arcade still supplies indirect light.
    camera.target.z -= 11
    let detail = expect gpu.createTarget({width: 640, height: 272})
    defer gpu.destroyTarget(detail)
    for 80
    {
        expect renderer.render(ref world, camera, detail, {})
    }

    let closeView = expect gpu.readTarget(detail)
    let seam      = meanRed(closeView, 303, 360, 173, 174)
    let wall      = meanRed(closeView, 303, 360, 165, 170)
    Swag.check(seam > wall * 0.35, Format.toString("Courtyard wall above the floor: seam %, wall %", seam, wall))
}
