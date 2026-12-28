#global private

using Core, Core.Math, Gpu.Vulkan

// Probes above the roof must not light the ceiling. Opening the well still lights the room.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    var sky    = Pixel.Image.create(16, 8, .RGBF32)
    let texels = cast([*] f32, sky.pixels.storage())
    for channel in 16 * 8 * 3
    {
        texels[channel] = 0.5
    }

    let target = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(target)

    func meanGreen(image: Pixel.Image)->f32
    {
        var sum = 0_f32
        for y in 96_u32
        {
            for x in 128_u32
            {
                sum += cast(f32, image.pixelColor(x, y).g)
            }
        }

        return sum / (128 * 96)
    }

    var means: [4] f32
    var startup = 0_f32
    var floor: [3] Pixel.Color
    let scenes  = ["light-well-blackout.glb", "light-well-oculus.glb", "periscope-black.glb", "periscope-silver.glb",
                   "canopy-amberfirst.glb", "canopy-cyanfirst.glb", "canopy-single.glb"]
    for name, index in scenes
    {
        let scene = expect Scene.load(testFixturePath(name))
        var camera: OrbitCamera
        Swag.require(camera.fitScene(ref scene, 0))
        var world: RenderWorld
        world.extract(ref scene)
        var renderer = expect Renderer.create(gpu, {quality: .Reference})
        with ref renderer.settings
        {
            .samples          = 1
            .toneMapper       = .Clamp
            .headlight        = 0
            .solarSky.enabled = false
            .globalIllumination.enabled = true
        }

        expect renderer.setEnvironment(sky, {cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16,
                                             irradianceSize: 8, sheenSize: 8, sheenSamples: 8})
        expect renderer.upload(ref scene)
        for frame in 48
        {
            expect renderer.render(ref world, camera, target, {})
            if index == 0 and frame == 3
            {
                startup = meanGreen(expect Prism.readTarget(gpu, target))
            }
        }

        let image = expect Prism.readTarget(gpu, target)
        if index < 2
        {
            means[index] = meanGreen(image)
        }
        else if index < 4
        {
            // Sample only the matte ceiling above the reflector, outside the mirror itself.
            for y in 8_u32 until 20
            {
                for x in 44_u32 until 84
                {
                    means[index] += cast(f32, image.pixelColor(x, y).g)
                }
            }

            means[index] /= 12 * 40
        }
        else
        {
            floor[index - 4] = image.pixelColor(64, 86)
        }
    }

    Console.printf("light well: startup %, sealed %, open %\n", startup, means[0], means[1])
    Swag.require(startup < means[1] * 0.5, "the sky lights the sealed room while probes warm up")
    Swag.require(means[1] > 10 and means[0] < means[1] * 0.05)
    Console.printf("ceiling above the reflector: black %, silver %\n", means[2], means[3])
    Swag.require(means[3] > means[2] + 8, "polished metal must redirect skylight onto the ceiling")

    // Sample the floor, away from the panes themselves. The amber sheet cuts
    // blue and the cyan sheet cuts red, regardless of which one is nearer.
    for sample in floor
    {
        Console.printf("skylight floor RGB % % %\n", sample.r, sample.g, sample.b)
    }

    for index in 2
    {
        let sample = floor[index]
        Swag.require(sample.g > sample.r + 10 and sample.g > sample.b + 10)
        Swag.require(floor[2].r > sample.r + 10, "both clear panes must filter the sky")
    }
}

// The direct beam and the bounce on the wall both pass through the scaled volume.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    let target = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(target)
    var floor, wall: [6] Pixel.Color
    let panes = ["dye-honey.glb", "dye-ocean.glb", "dye-dense.glb", "duo-amber.glb", "duo-blue.glb", "duo-split.glb"]
    for name, index in panes
    {
        let scene = expect Scene.load(testFixturePath(name))
        var camera: OrbitCamera
        Swag.require(camera.fitScene(ref scene, 0))
        var world: RenderWorld
        world.extract(ref scene)
        var renderer = expect Renderer.create(gpu, {quality: .Reference})
        with ref renderer.settings
        {
            .globalIllumination.enabled = true
            .environmentIntensity       = 0
            .headlight                  = 0
            .solarSky.enabled           = false
            .toneMapper                 = .Clamp
            .samples                    = 1
        }

        expect renderer.upload(ref scene)
        for _ in 48
        {
            expect renderer.render(ref world, camera, target, {})
        }

        let image = expect Prism.readTarget(gpu, target)
        floor[index] = image.pixelColor(91, 86)
        wall[index]  = image.pixelColor(117, 45)
        let a = floor[index]
        let b = wall[index]
        Console.printf("absorbing skylight: floor % % %, wall % % %\n", a.r, a.g, a.b, b.r, b.g, b.b)
        if index == 5
        {
            // The amber filter alone, their intersection, then the blue filter alone.
            let overlap = image.pixelColor(116, 86)
            let blue    = image.pixelColor(125, 86)
            Swag.require(a.r > a.b + 60 and blue.b > blue.r + 60)
            Swag.require(overlap.g > overlap.r + 50 and overlap.g > overlap.b + 50)
        }
    }

    Swag.require(floor[0].r > floor[0].b + 60 and floor[1].b > floor[1].r + 60)
    Swag.require(wall[0].r > wall[0].b + 10 and wall[1].b > wall[1].r + 10)
    Swag.require(floor[2].g + 30 < floor[0].g and wall[2].g + 5 < wall[0].g,
                 "tripling the pane thickness should deepen the amber tint")
    for i in 3 until 5
    {
        Swag.require(floor[i].g > floor[i].r + 50 and floor[i].g > floor[i].b + 50,
                     "both filters must tint the floor in either order")
    }

    Swag.require(Math.abs(cast(s32, floor[3].g) - floor[4].g) <= 3)
}
