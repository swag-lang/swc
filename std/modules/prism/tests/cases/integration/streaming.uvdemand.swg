#global private

using Core

// At one pixel per base texel, UV2 reads the same mip as UV0. UV1 repeats sixteen times,
// so its draw can use the streamed tail until the camera switches to UV2.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let file = writeLevelsFile()
    defer catch File.delete(file.toString())
    var scene = textureDemandSquare({magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .Nearest})
    addImageFile(ref scene, file)

    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.exposure = {1}
    expect renderer.upload(ref scene)
    renderer.setImageStreamingActive(0, true)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: LevelsFileSide, height: LevelsFileSide})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{distance: 3, sceneRadius: 2, halfHeight: 1}
    let drawable = func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 1

    for pair in [(0_u32, 4_u32), (1_u32, 0_u32), (NoVariant, 0_u32)]
    {
        let (variant, level) = pair
        expect renderer.setVariant(ref scene, variant)
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, drawable)
        let image = streamed(ref renderer, 0)
        let base = level == 0 ? 0_u32 : 1_u32
        Swag.require(image.target == base and image.resident == base)

        let frame = expect Prism.readTarget(gpu, target)
        let pixel = frame.pixelColor(128, 128)
        let color = levelColor(level)
        Swag.require(Math.abs(cast(s32, pixel.r) - color[0]) <= 2 and
                     Math.abs(cast(s32, pixel.g) - color[1]) <= 2 and
                     Math.abs(cast(s32, pixel.b) - color[2]) <= 2,
                     Format.toString("sampled RGB (%, %, %) for the expected mip %", pixel.r, pixel.g, pixel.b, level))
    }
}
