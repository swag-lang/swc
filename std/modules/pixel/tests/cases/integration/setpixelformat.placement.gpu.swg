#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

func verifyVulkanByteFormats(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    for source in ByteConversionTestFormats
    {
        for mode in [AlphaMode.Straight, .Premultiplied] where mode == .Straight or source.hasAlpha()
        {
            let input = expandTestImage(source, mode, 17, 19)
            for target in ByteConversionTestFormats where byteConversionTestPair(source, target, mode)
            {
                let reference = input.convertedTo(target)
                if hardware
                {
                    let copy = try input.convertedTo(target, .Gpu, device)
                    Swag.require(copy.placement == .Gpu)
                    assertRearrangedImage(ref copy.image, ref reference)

                    let samples = try input.convertedSamplesTo(target, .Gpu, device)
                    Swag.require(samples.placement == .Gpu)
                    assertRearrangedImage(ref samples.image, ref reference)

                    var inPlace = input
                    let placement = try inPlace.convertTo(target, .Gpu, device)
                    Swag.require(placement == .Gpu)
                    assertRearrangedImage(ref inPlace, ref reference)
                }
                else
                {
                    let actual = try input.convertedIntegerFormatGpu(target, device)
                    assertRearrangedImage(ref actual, ref reference)
                }
            }
        }
    }

    for format in [PixelFormat.RGB8, .BGR8, .RGBA8, .BGRA8]
    {
        let input = grayTieStressImage(format)
        let reference = input.convertedTo(.GrayAlpha8)
        let actual = try input.convertedIntegerFormatGpu(.GrayAlpha8, device)
        assertRearrangedImage(ref actual, ref reference)
    }

    for source in WideConversionFormats
    {
        let input = wideConversionInput(source)
        for target in WideConversionFormats where wideConversionPair(source, target)
        {
            let reference = input.convertedTo(target)
            if hardware
            {
                let gpu = try input.convertedTo(target, .Gpu, device)
                Swag.require(gpu.placement == .Gpu)
                assertRearrangedImage(ref gpu.image, ref reference)
            }
            else
            {
                let gpu = try input.convertedIntegerFormatGpu(target, device)
                assertRearrangedImage(ref gpu, ref reference)
            }
        }
    }

    try verifyWideGrayConversion(device, hardware ? device : null)

    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanByteFormats(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanByteFormats(false)
}
