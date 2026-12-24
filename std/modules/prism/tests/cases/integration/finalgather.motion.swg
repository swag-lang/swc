#global private

using Core, Core.Math, Pixel

func wallLuminance(color: Color)->f32
{
    return 0.2126 * cast(f32, color.r) + 0.7152 * cast(f32, color.g) + 0.0722 * cast(f32, color.b)
}

// Pan and strafe to the authored view. The walls should keep their light while the
// gather settles on the newly visible surfaces. Compare the same pixels after settling.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice({shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or
       not GlobalIllumination.isSupported(gpu) or
       not Upscaler.supports(gpu.features())
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("arcade-glow.glb"))
    var endCamera: OrbitCamera
    Swag.require(endCamera.fitScene(ref scene, 0))
    let eye   = endCamera.position()
    let right = endCamera.axes().right
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .High})
    renderer.settings.resolution.targetMs  = 0
    renderer.settings.autoExposure.enabled = false
    expect renderer.upload(ref scene)

    const Width          = 640_u32
    const Height         = 376_u32
    const FirstWallRow   = 96_u32
    const WallRows       = 120_u32
    const TurnFrames     = 40_u32
    const StoppedFrame   = 199_u32
    const SettlingFrames = 10_u32
    const TotalFrames    = 384_u32
    const ReferenceCount = 12_u32
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)

    var settling:  Array!{Image}
    var reference: Array!{f32}
    reference.resize(Width * WallRows)
    for frame in TotalFrames
    {
        let remaining = Math.clamp((cast(f32, StoppedFrame) - frame) / TurnFrames, 0.0, 1.0)
        var camera    = endCamera
        camera.orbit(Angle.fromDegrees(-22 * remaining), Angle.fromDegrees(0))
        camera.target = eye - right * (0.50 * remaining) - camera.axes().back * camera.distance
        expect renderer.render(ref world, camera, target, {})

        if frame >= StoppedFrame and frame < StoppedFrame + SettlingFrames
        {
            settling.add(expect gpu.readTarget(target))
        }

        if frame >= TotalFrames - ReferenceCount
        {
            let image = expect gpu.readTarget(target)
            for y in WallRows
            {
                for x in Width
                {
                    let color = image.pixelColor(cast(s32, x), cast(s32, y + FirstWallRow))
                    reference[y * Width + x] += wallLuminance(color) / ReferenceCount
                }
            }
        }
    }

    var dark, bright: u64
    for ref image in settling
    {
        for y in WallRows
        {
            for x in Width
            {
                let color = image.pixelColor(cast(s32, x), cast(s32, y + FirstWallRow))
                let error = wallLuminance(color) - reference[y * Width + x]
                dark   += error < -8 ? 1 : 0
                bright += error > 5 ? 1 : 0
            }
        }
    }

    let total      = cast(f32, settling.count * Width * WallRows)
    let darkRate   = 100.0 * cast(f32, dark) / total
    let brightRate = 100.0 * cast(f32, bright) / total
    Console.printf("arcade wall after turn: dark % percent, bright % percent\n", darkRate, brightRate)

    // Runs spread from 1.5 to 1.9 and from 7.2 to 8.5 (std.prism.gi.150).
    Swag.check(darkRate < 2.1, Format.toString("dark patches cover % percent of the measured wall pixels after the turn", darkRate))
    Swag.check(brightRate < 9, Format.toString("bright patches cover % percent of the measured wall pixels after the turn", brightRate))
}

// The left wall enters from the edge during a turn. Compare the same patch
// immediately and after the camera stops. Signed error measures lost light,
// absolute error catches bands that would otherwise cancel one another.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice({shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or
       not GlobalIllumination.isSupported(gpu) or
       not Upscaler.supports(gpu.features())
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("salon-cove.glb"))
    var start: OrbitCamera
    Swag.require(start.fitScene(ref scene, 0))
    let eye = start.position()
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .High})
    renderer.settings.resolution.dynamic  = false
    renderer.settings.resolution.maxScale = 0.5
    renderer.settings.autoExposure.adaptationSpeed = 0
    renderer.setRenderScale(0.5)
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 960, height: 540})
    defer gpu.destroyTarget(target)

    for 76
    {
        expect renderer.render(ref world, start, target, {})
    }

    var camera: OrbitCamera
    for frame in 32
    {
        camera = start
        camera.orbit(Angle.fromDegrees(cast(f32, frame)), Angle.fromDegrees(0))
        camera.target += eye - camera.position()
        expect renderer.render(ref world, camera, target, {})
    }

    let moving = expect gpu.readTarget(target)
    for 80
    {
        expect renderer.render(ref world, camera, target, {})
    }

    // Measure the contrast between columns half a probe tile apart.
    // Thin stripes can be visible even when the average error is low.
    const Columns = 150
    const Rows    = 250
    const Step    = 16
    let settled = expect gpu.readTarget(target)
    var column: [Columns] f32
    var bias, error, contrast: f32
    for x in Columns
    {
        for y in Rows
        {
            let px    = 30 + cast(s32, x)
            let py    = 160 + cast(s32, y)
            let light = wallLuminance(moving.pixelColor(px, py))
            let delta = light - wallLuminance(settled.pixelColor(px, py))
            column[x] += light / Rows
            bias      += delta
            error     += Math.abs(delta)
        }

        if x >= Step
        {
            contrast = Math.max(contrast, Math.abs(column[x] - column[x - Step]))
        }
    }

    const Pixels = Columns * Rows
    bias  /= Pixels
    error /= Pixels
    Swag.check(contrast < 2.5, Format.toString("vertical bands on the salon wall differ by % levels", contrast))
    Swag.check(Math.abs(bias) < 3, Format.toString("the salon wall changes brightness by % levels after the turn", bias))
    Swag.check(error < 4, Format.toString("the salon wall differs from its settled image by % levels", error))
}
