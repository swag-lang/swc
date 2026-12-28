#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyJpegChromaKernel(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    for name in JpegChromaFixtures
    {
        let bytes = expect File.readAllBytes(getTestFixturePath(name))
        let cpu = expect Image.decode("chroma.jpg", bytes.toSlice(), {yuvPlacement: .Cpu})
        let gpu = expect Image.decode("chroma.jpg", bytes.toSlice(), {yuvPlacement: .Gpu})
        assertExpandedStorage(ref gpu, ref cpu)
        Swag.require(gpu.metadata.count == cpu.metadata.count)

        var reader = expect ImageReader.decode("chroma.jpg", bytes.toSlice(), {yuvPlacement: .Gpu})
        let frame = expect reader.read(0)
        assertExpandedStorage(ref frame, ref cpu)
    }
}
