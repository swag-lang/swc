#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

const Width = 192_u32
const Height = 108_u32
const ProbeFrames = 240

func displayLuminance(color: Pixel.Color)->f32 => (0.2126 * color.r + 0.7152 * color.g + 0.0722 * color.b) / 255

// Measures a patch in the tone-mapped image in display luminance, with coordinates from the top.
func meanLuminance(image: *const Pixel.Image, x, y, width, height: s32)->f32
{
    var total = 0.0_f32
    for row in y until y + height
    {
        for column in x until x + width
        {
            let color = image.pixelColor(column, row)
            total += displayLuminance(color)
        }
    }

    return total / (width * height)
}

// The fixture's own sun and lamps light the court and arcades. With a black environment,
// only transported light can fill regions outside the direct lights' sight.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let probes = GlobalIllumination.isSupported(gpu)

    let scene = expect Scene.load(testFixturePath("mcguire/crytek-sponza.glb"))
    var world: RenderWorld
    world.extract(ref scene)

    var renderer = expect Renderer.create(gpu)
    renderer.settings.setQuality(.Medium)
    renderer.settings.environmentIntensity = 0
    renderer.settings.autoExposure.enabled = false

    // Isolate the probe contribution from the screen-space bounce in this comparison.
    renderer.settings.screenSpace.diffuse.enabled = false
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)
    let black = Vector4{0, 0, 0, 1}

    var camera: OrbitCamera
    for cameraIndex in 2
    {
        camera.fitScene(ref scene, cast(u32, cameraIndex))
        // The enclosed gallery receives only bounce on this patch. Expose both readings
        // two stops higher there so its signal spans several 8-bit display codes.
        renderer.settings.exposure = Exposure{}.compensated(cameraIndex == 1 ? 2 : 0)
        renderer.settings.globalIllumination.enabled = false
        expect renderer.render(ref world, camera, target, black)
        let direct = expect gpu.readTarget(target)

        // The floor receives the sun and the upper right arch receives a point light.
        if cameraIndex == 0
        {
            let floor = meanLuminance(ref direct, 72, 90, 12, 12)
            let lamp  = meanLuminance(ref direct, 145, 20, 10, 10)
            let shade = meanLuminance(ref direct, 137, 50, 15, 16)
            Console.printf("Sponza direct lighting: floor %, lamp %, arcade %\n", floor, lamp, shade)
            Swag.require(floor > 0.53 and floor < 0.85, "the sunlit floor lost its exposure or shadow")
            Swag.require(lamp > 0.55 and lamp < 0.91, "the east arcade lamp changed brightness")
            Swag.require(shade < 0.035, "the direct lighting leaks into the shaded arcade")
        }

        if not probes
        {
            continue
        }

        renderer.settings.globalIllumination.enabled = true
        for ProbeFrames
        {
            expect renderer.render(ref world, camera, target, black)
        }

        let bounced = expect gpu.readTarget(target)
        if cameraIndex == 0
        {
            let arcade = meanLuminance(ref bounced, 137, 50, 15, 16)
            Console.printf("Sponza arcade with probes %\n", arcade)
            Swag.require(arcade > 0.022 and arcade < 0.16, "the sun's bounce in the arcade is outside the reference range")
        }
        else
        {
            let floor = meanLuminance(ref bounced, 14, 86, 28, 16)
            let directFloor = meanLuminance(ref direct, 14, 86, 28, 16)
            Console.printf("Sponza gallery floor % with probes, % direct only\n", floor, directFloor)
            Swag.require(floor > directFloor + 0.012 and floor < 0.10, "indirect light in the upper gallery is outside the reference range")
        }
    }
}

// Compare the same surfaces at different jitter phases. Leave two pixels around visible
// edges, the support of the temporal resolve's Catmull-Rom filter.
func requireStable(early, settled: *const Pixel.Image)
{
    var total = 0.0_f32
    var samples = 0_u32
    var spikes = 0_u32
    for y in 2 until settled.height - 2
    {
        for x in 2 until settled.width - 2
        {
            var low = 1.0_f32
            var high = 0.0_f32
            for row in y - 2 to y + 2
            {
                for column in x - 2 to x + 2
                {
                    let luminance = displayLuminance(settled.pixelColor(column, row))
                    low = Math.min(low, luminance)
                    high = Math.max(high, luminance)
                }
            }

            if high - low > 0.1
            {
                continue
            }

            let delta = Math.abs(displayLuminance(early.pixelColor(x, y)) - displayLuminance(settled.pixelColor(x, y)))
            total += delta
            samples += 1
            spikes += delta > 0.1 ? 1 : 0
        }
    }

    Swag.require(samples > cast(u32, settled.width * settled.height) / 2)
    let error = total / samples
    let spikeFraction = cast(f32, spikes) / samples
    Console.printf("Sponza temporal error % and spike fraction %\n", error, spikeFraction)
    Swag.require(error < 0.012, "the same Sponza view changes brightness as it settles")
    Swag.require(spikeFraction < 0.001, "too many pixels flash as the same Sponza view settles")
}

// Check the first frame after a mouse-like rotation and after travelling through the atrium.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu) or not ScreenSpaceLighting.supports(gpu.features())
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("mcguire/crytek-sponza.glb"))
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu)
    renderer.settings.setQuality(.High)
    renderer.settings.environmentIntensity = 0
    renderer.settings.autoExposure.lockAfterFrames = 16
    expect renderer.upload(ref scene)

    // At thumbnail sizes a five-pixel neighborhood covers several unrelated pieces of masonry.
    let target = expect gpu.createTarget({width: 960, height: 540})
    defer gpu.destroyTarget(target)
    let black = Vector4{0.04, 0.04, 0.04, 1}
    var start: OrbitCamera
    start.fitScene(ref scene)

    for 64
    {
        expect renderer.render(ref world, start, target, black)
    }

    let resting = expect gpu.readTarget(target)
    // Use a different phase of the eight-frame jitter sequence for the next image.
    for 7
    {
        expect renderer.render(ref world, start, target, black)
    }

    let still = expect gpu.readTarget(target)
    requireStable(ref resting, ref still)

    var camera = start
    for 6
    {
        camera.orbit(Angle.fromDegrees(-0.4), Angle.fromDegrees(0.4))
        expect renderer.render(ref world, camera, target, black)
    }

    let early = expect gpu.readTarget(target)
    for 47
    {
        expect renderer.render(ref world, camera, target, black)
    }

    let settled = expect gpu.readTarget(target)
    requireStable(ref early, ref settled)

    // Move through the atrium while turning. A pure orbit does not exercise probes and
    // shadow cascades as the view approaches a new part of the building.
    let back = (camera.position() - camera.target).normalized()
    let right = Vector3{0, 1, 0}.cross(back).normalized()
    let step = right * 0.06 - back * 0.14
    for 12
    {
        camera.target += step
        camera.orbit(Angle.fromDegrees(0.35), Angle.fromDegrees(-0.2))
        expect renderer.render(ref world, camera, target, black)
    }

    let travelled = expect gpu.readTarget(target)
    let movingExposure = readFloats(gpu, renderer.post.exposure, 0, 4)
    for 47
    {
        expect renderer.render(ref world, camera, target, black)
    }

    let stopped = expect gpu.readTarget(target)
    let stoppedExposure = readFloats(gpu, renderer.post.exposure, 0, 4)
    Swag.require(movingExposure[1] == stoppedExposure[1], "metered exposure changed during inspection")
    requireStable(ref travelled, ref stopped)
}

// At a grazing angle the shaded tiles reflect bright arcades. Check the entire floor patch
// through all eight jitter phases, including bright speckles and their neighbors.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu) or not ScreenSpaceLighting.supports(gpu.features())
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("mcguire/crytek-sponza.glb"))
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fitScene(ref scene)
    camera.yaw = Angle.fromDegrees(-88)
    camera.pitch = Angle.fromDegrees(-11)
    camera.target += Vector3{-13.2, 0.64, -0.05} - camera.position()

    var renderer = expect Renderer.create(gpu)
    renderer.settings.setQuality(.High)
    renderer.settings.environmentIntensity = 0
    renderer.settings.toneMapper = .Agx
    renderer.settings.autoExposure.lowPercentile = 0.30
    renderer.settings.autoExposure.highPercentile = 0.98
    renderer.settings.autoExposure.lockAfterFrames = 16
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 960, height: 540})
    defer gpu.destroyTarget(target)
    let black = Vector4{0.04, 0.04, 0.04, 1}
    for 64
    {
        expect renderer.render(ref world, camera, target, black)
    }

    var previous = expect gpu.readTarget(target)
    var spikes = 0
    var luminance = 0.0_f64
    var total = 0
    for 8
    {
        expect renderer.render(ref world, camera, target, black)
        let current = expect gpu.readTarget(target)
        for y in 440 until 528
        {
            for x in 220 until 760
            {
                let a = displayLuminance(previous.pixelColor(x, y))
                let b = displayLuminance(current.pixelColor(x, y))
                spikes += Math.abs(b - a) > 12.0 / 255.0 ? 1 : 0
                luminance += b
                total += 1
            }
        }

        previous = current
    }

    let percent = 100.0 * spikes / total
    Console.printf("Sponza grazing floor: % percent flicker, mean luminance %\n", percent, luminance / total)
    Swag.require(percent < 1, "the shaded floor flashes between consecutive frames")
}
