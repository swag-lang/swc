#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyVp8ColorKernel(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    for name in Vp8ColorFixtures
    {
        let bytes = expect File.readAllBytes(getTestFixturePath(name))
        let cpu = expect Image.decode("colors.webp", bytes.toSlice(), {yuvPlacement: .Cpu})
        let gpu = expect Image.decode("colors.webp", bytes.toSlice(), {yuvPlacement: .Gpu})
        assertExpandedStorage(ref gpu, ref cpu)

        var reader = expect ImageReader.decode("colors.webp", bytes.toSlice(), {yuvPlacement: .Gpu})
        let frame = expect reader.read(0)
        assertExpandedStorage(ref frame, ref cpu)
    }
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let first = vp8PlacementImage()
    var next = first
    next.pixels[98] ^= 57
    next.pixels[121] ^= 127

    let path = makeTempImagePath(".webp", prefix: "vp8-placement-")
    defer discard catch File.delete(path)
    var writer = expect Webp.AnimationWriter.create(path, first.width, first.height, {
        webp: {compression: .Lossy}, cropChangedFrames: true})
    expect writer.addFrame(first, 17)
    expect writer.addFrame(next, 21)
    expect writer.end()

    var cpu = expect ImageReader.load(path, {yuvPlacement: .Cpu})
    var gpu = expect ImageReader.load(path, {yuvPlacement: .Gpu})
    Swag.require(gpu.info.frames.count == 2)
    for index in [1_u32, 0, 1]
    {
        let native = expect cpu.read(index)
        let actual = expect gpu.read(index)
        assertExpandedStorage(ref actual, ref native)
    }
}
