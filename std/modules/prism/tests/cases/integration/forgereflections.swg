#global private

using Core, Core.Math, Gpu.Vulkan

// Enabling traced reflections must not expose the walls to the sky through the roof.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    let scene = expect Scene.load(testFixturePath("forge-mirror.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    var sky    = Pixel.Image.create(16, 8, .RGBF32)
    let texels = cast([*] f32, sky.pixels.storage())
    for channel in 16 * 8 * 3
    {
        texels[channel] = 0.5
    }

    let target = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(target)
    var wall: [2] f32
    for traced in 2
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference})
        with ref renderer.settings
        {
            .samples                    = 1
            .toneMapper                 = .Clamp
            .headlight                  = 0
            .solarSky.enabled           = false
            .screenSpace.enabled        = true
            .globalIllumination.enabled = true
            .tracedReflections.enabled  = traced == 1
        }

        expect renderer.setEnvironment(sky, {cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16,
                                             irradianceSize: 8, sheenSize: 8, sheenSamples: 8})
        expect renderer.upload(ref scene)
        for _ in 48
        {
            expect renderer.render(ref world, camera, target, {})
        }

        // The band above the panels sees indirect light in both views.
        let image = expect Prism.readTarget(gpu, target)
        for y in 24_u32 to 30_u32
        {
            for x in 44_u32 to 84_u32
            {
                wall[traced] += cast(f32, image.pixelColor(x, y).r)
            }
        }

        wall[traced] /= 40 * 6
    }

    Console.printf("forge wall: screen %, traced %\n", wall[0], wall[1])
    Swag.require(wall[0] > 1 and wall[1] > 1 and Math.abs(wall[1] - wall[0]) < 12)
}
