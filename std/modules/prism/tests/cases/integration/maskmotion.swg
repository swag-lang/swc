#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Every 2x2 tile covers a quarter of its surface. Each coarser box filter
// yields the same alpha in every texel. Pan and zoom through several mip levels.
func requireMotionCoverage(gpu: IDevice, sampler: Sampler, stream = false)
{
    const Size = 128_u32
    let target = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)

    var scene = texturedSquares(1, sampler)
    var chart = Pixel.Image.create(512, 512, .RGBA8)
    let pixels = chart.pixels.toSlice()
    for i in pixels.count / 4
    {
        pixels[i * 4]     = 255
        pixels[i * 4 + 1] = 255
        pixels[i * 4 + 2] = 255
        pixels[i * 4 + 3] = i % 2 == 0 and i / 512 % 2 == 0 ? 255 : 0
    }

    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    if stream
    {
        let path = Path.combine(directory, "mask.png")
        discard expect File.writeAllBytes(path.toString(), expect chart.encode("mask.png"))
        addImageFile(ref scene, path)
    }
    else
    {
        scene.images.add(#move chart)
    }

    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.5
    var renderer = expect Renderer.create(gpu, {cook: {directory: directory}, brdfTableSize: 16, brdfTableSamples: 16})
    renderer.settings = cpuRenderSettings()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    if stream
    {
        drawViewUntil(ref renderer, ref world, {distance: 4, halfHeight: 0.43}, target, Swag.U64.Max,
                      func(r: *Renderer)->bool => r.imageStreamingStats().complete == 1)
    }

    var first: Pixel.Image
    var worst = 0.0_f32
    var worstFrame = 0_u32
    for frame in 17_u32
    {
        let step = frame == 16 ? 0.0_f32 : cast(f32, frame) / 15
        let camera = OrbitCamera{target: {step * 0.10, step * -0.07, 0}, distance: 4, halfHeight: 0.43 + step * 0.44}
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let draw = expect readTarget(gpu, target)
        let samples = draw.pixels.toSlice()
        var covered = 0_u32
        for i in Size * Size where samples[i * 4] > 127
        {
            covered += 1
        }

        let fraction = cast(f32, covered) / (Size * Size)
        let error = Math.abs(fraction - 0.25)
        if error > worst
        {
            worst = error
            worstFrame = frame
        }
        if frame == 0
        {
            first = draw
        }
        else if frame == 16
        {
            Swag.require(draw.pixels.toSlice() == first.pixels.toSlice())
        }
    }

    Swag.require(worst < 0.02, Format.toString("Largest cutout coverage drift: % at frame %", worst, worstFrame).toString())
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    requireMotionCoverage(device, {minFilter: .Nearest, magFilter: .Nearest, mipmapFilter: .Nearest})
    requireMotionCoverage(device, {minFilter: .Nearest, magFilter: .Nearest, mipmapFilter: .Linear})
    requireMotionCoverage(device, {minFilter: .Nearest, magFilter: .Nearest, mipmapFilter: .Linear}, stream: true)
    Swag.require(device.stats().stateMismatches == 0)
}
