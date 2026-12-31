#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

// The cove hides both luminous strips from the camera. The ceiling must catch their light.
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

    let scene = expect Scene.load(testFixturePath("salon-cove.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(target)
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
    var warm, cool: f32
    for y in 12_u32
    {
        for x in 32_u32
        {
            warm += cast(f32, image.pixelColor(x, y).r)
            cool += cast(f32, image.pixelColor(127 - x, y).b)
        }
    }

    warm /= 32 * 12
    cool /= 32 * 12
    Console.printf("cove ceiling: warm %, cool %\n", warm, cool)
    Swag.require(warm > 40 and cool > 40, "the probe grids miss the hidden ceiling lights")
}

// A sealed area light must reach the aisle through the diffuser alone.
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

    let target = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(target)
    for name, index in ["shade-warm.glb", "shade-cool.glb", "shade-black.glb"]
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
        var red, blue: f32
        for y in 72_u32 until 90_u32
        {
            for x in 52_u32 until 76_u32
            {
                let pixel = image.pixelColor(x, y)
                red  += cast(f32, pixel.r)
                blue += cast(f32, pixel.b)
            }
        }

        red  /= 18 * 24
        blue /= 18 * 24
        let panel = image.pixelColor(20, 6)
        Console.printf("diffuser %: red %, blue %\n", name, red, blue)
        if index == 2
        {
            Swag.require(red < 3 and blue < 3, "the opaque cover leaks light")
            Swag.require(panel.r < 3 and panel.b < 3, "the opaque cover glows")
        }
        else
        {
            Swag.require(index == 0 ? red > blue + 25 : blue > red + 25, "missing transmitted light in the aisle")
            Swag.require(index == 0 ? panel.r > 210 : panel.b > 210, "the lit diffuser is dark")

            // The visibility buffer must find the light stored for the same cover.
            renderer.settings.visibilityBuffer = true
            if renderer.supportsVisibilityBuffer()
            {
                expect renderer.render(ref world, camera, target, {})
                let resolved = expect Prism.readTarget(gpu, target)
                let cover    = resolved.pixelColor(20, 6)
                Console.printf("resolved cover: red %, blue %\n", cover.r, cover.b)
                Swag.require(livePasses(ref renderer, "visibility") == 1)
                Swag.require(index == 0 ? cover.r > 210 : cover.b > 210, "the visibility buffer loses the glow of the diffuser")
            }

            renderer.settings.visibilityBuffer = false
        }

        if index == 0
        {
            // Move the two emitters on the left above the roof. Their covers
            // must lose their glow before the eight-frame history expires.
            for node, slot in scene.nodes where node.mesh == 5
            {
                world.setTransform(world.instanceOf(cast(u32, slot)), Matrix4x4.createTranslation({0, 6, 0}))
            }

            for _ in 4
            {
                expect renderer.render(ref world, camera, target, {})
            }

            let moved = expect Prism.readTarget(gpu, target)
            let left  = moved.pixelColor(20, 6).r
            let right = moved.pixelColor(107, 6).r
            Console.printf("moved emitters: left %, right %\n", left, right)
            Swag.require(left < 100 and right > 210, "the diffuser kept light from a previous placement")
        }
    }
}

// The silver panel must redirect blue light from a visible strip, a spot or a cove.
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

    let target = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(target)
    var blue: [9] f32
    for name, index in ["arcade-glow.glb", "arcade-gold.glb", "arcade-dark.glb",
                        "uplink-silver.glb", "uplink-gold.glb", "uplink-dark.glb",
                        "relay-silver.glb", "relay-gold.glb", "relay-dark.glb"]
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
        for y in 12_u32
        {
            for x in 24_u32
            {
                blue[index] += cast(f32, image.pixelColor(64 + x, y).b)
            }
        }

        blue[index] /= 24 * 12
    }

    Console.printf("arcade ceiling blue: silver %, gold %, black %\n", blue[0], blue[1], blue[2])
    Swag.require(blue[0] > blue[1] + 10 and blue[0] > blue[2] + 10, "missing reflected strip light")
    Console.printf("uplight ceiling blue: silver %, gold %, black %\n", blue[3], blue[4], blue[5])
    Swag.require(blue[3] > blue[4] + 10 and blue[3] > blue[5] + 10, "missing reflected spotlight bounce")
    Console.printf("recessed strip ceiling blue: silver %, gold %, black %\n", blue[6], blue[7], blue[8])
    Swag.require(blue[6] > blue[7] + 10 and blue[6] > blue[8] + 10, "missing bounce from the recessed strip")
}

// The six centimeter panels must light the central aisle evenly.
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

    let scene = expect Scene.load(testFixturePath("hall-pin.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(target)
    for directMesh in [false, true]
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference})
        with ref renderer.settings
        {
            .emissiveLights             = directMesh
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
        var sum, squares: f32
        for y in 72_u32 until 90_u32
        {
            for x in 52_u32 until 76_u32
            {
                let green = cast(f32, image.pixelColor(x, y).g)
                sum     += green
                squares += green * green
            }
        }

        let mean     = sum / (18 * 24)
        let variance = squares / (18 * 24) - mean * mean
        Console.printf("six centimeter panels: direct %, green %, variance %\n", directMesh, mean, variance)
        if directMesh
        {
            Swag.require(mean > 50 and mean < 100, "direct mesh light and its bounce should each reach the aisle once")
        }
        else
        {
            Swag.require(mean > 40 and mean < 90, "small emitters lost energy or were counted twice")
            Swag.require(variance < 120, "isolated bright patches remain on the floor")
        }
    }
}
