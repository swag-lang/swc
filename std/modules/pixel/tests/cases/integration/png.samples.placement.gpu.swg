#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func verifyPngSamplePlacement(encoded: [..] const u8) fail
    where waits
{
    let cpu = try Image.decode("samples.png", encoded, {samplePlacement: .Cpu})
    let gpu = try Image.decode("samples.png", encoded, {samplePlacement: .Gpu})
    assertExpandedStorage(ref gpu, ref cpu)

    var reader = try ImageReader.decode("samples.png", encoded, {samplePlacement: .Gpu})
    let frame = try reader.read(0)
    assertExpandedStorage(ref frame, ref cpu)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyPngSamplesKernel(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    for format in PngSampleFormats
    {
        let input = pngSampleFixtureImage(format)
        for interlace in [false, true]
        {
            for hasKey in [false, true] where hasKey ? pngSampleHasKey(format) : format.bitDepth() == 16
            {
                let encoded = expect pngSampleFixture(ref input, hasKey, interlace)
                expect verifyPngSamplePlacement(encoded.toSlice())
            }
        }
    }

    for depth in [1_u8, 2, 4]
    {
        let encoded = expect pngPackedKeyFixture(depth)
        expect verifyPngSamplePlacement(encoded.toSlice())
    }
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let bytes = expect pngRgba16Adam7AnimationFixture()
    var cpu = expect ImageReader.decode("samples.apng", bytes.toSlice(), {samplePlacement: .Cpu})
    var gpu = expect ImageReader.decode("samples.apng", bytes.toSlice(), {samplePlacement: .Gpu})
    Swag.require(gpu.info.frames.count == 2)
    for index in [1_u32, 0, 1]
    {
        let native = expect cpu.read(index)
        let actual = expect gpu.read(index)
        assertExpandedStorage(ref actual, ref native)
    }
}
