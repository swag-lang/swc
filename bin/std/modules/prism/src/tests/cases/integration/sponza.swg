#global if #command == Swag.CompilerCommand.Test
#global private

using Core

const Width = 192_u32
const Height = 108_u32
const ProbeFrames = 36

// Measures a patch in the tone-mapped image in display luminance, with coordinates from the top.
func meanLuminance(image: *const Pixel.Image, x, y, width, height: s32)->f32
{
    var total = 0.0_f32
    for row in y until y + height
    {
        for column in x until x + width
        {
            let color = image.pixelColor(column, row)
            total += (0.2126 * color.r + 0.7152 * color.g + 0.0722 * color.b) / 255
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
        renderer.settings.globalIllumination.enabled = false
        expect renderer.render(ref world, camera, target, black)
        let direct = expect gpu.readTarget(target)

        // The floor receives the sun and the upper right arch receives a point light.
        if cameraIndex == 0
        {
            let floor = meanLuminance(ref direct, 72, 90, 12, 12)
            let lamp  = meanLuminance(ref direct, 145, 20, 10, 10)
            let shade = meanLuminance(ref direct, 137, 50, 15, 16)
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
            Swag.require(arcade > 0.022 and arcade < 0.16, "the sun's bounce in the arcade is outside the reference range")
        }
        else
        {
            let floor = meanLuminance(ref bounced, 14, 86, 28, 16)
            let directFloor = meanLuminance(ref direct, 14, 86, 28, 16)
            Swag.require(floor > directFloor + 0.012 and floor < 0.10, "indirect light in the upper gallery is outside the reference range")
        }
    }
}
