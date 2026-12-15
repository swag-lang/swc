#global private

using Core, Core.Math

// Probes above the roof must not light the ceiling. Opening the well still lights the room.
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

    var sky = Pixel.Image.create(16, 8, .RGBF32)
    let texels = cast([*] f32, sky.pixels.storage())
    for channel in 16 * 8 * 3
    {
        texels[channel] = 0.5
    }

    let target = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(target)
    var means: [2] f32
    for name, index in ["light-well-blackout.glb", "light-well-oculus.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        var camera: OrbitCamera
        Swag.require(camera.fitScene(ref scene, 0))
        var world: RenderWorld
        world.extract(ref scene)
        var renderer = expect Renderer.create(gpu)
        with ref renderer.settings
        {
            .samples                    = 1
            .toneMapper                 = .Clamp
            .headlight                  = 0
            .solarSky.enabled           = false
            .screenSpace.enabled        = false
            .globalIllumination.enabled = true
        }

        expect renderer.setEnvironment(sky, {cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16,
                                             irradianceSize: 8, sheenSize: 8, sheenSamples: 8})
        expect renderer.upload(ref scene)
        for 48
        {
            expect renderer.render(ref world, camera, target, {})
        }

        let image = expect gpu.readTarget(target)
        for y in 96_u32
        {
            for x in 128_u32
            {
                means[index] += cast(f32, image.pixelColor(x, y).g)
            }
        }

        means[index] /= 128 * 96
    }

    Console.printf("light well: sealed %, open %\n", means[0], means[1])
    Swag.require(means[1] > 10 and means[0] < means[1] * 0.05)
}
