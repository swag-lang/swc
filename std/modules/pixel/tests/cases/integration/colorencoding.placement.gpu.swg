#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

func verifyVulkanEncoding(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    if not device.hasHardwareCompute()
    {
        var attempt = halfEncodingInput(.RGBAF16, .Linear, 7)
        let before  = attempt
        var error: Swag.Error
        discard catch attempt.convertColorEncoding(.Linear, .Gpu, device) into error
        Swag.require(error.value() is ImageProcessingError)
        assertRearrangedImage(ref attempt, ref before)
    }

    for format in HalfEncodingFormats
    {
        for encoding in [ColorEncoding.Linear, .Srgb]
        {
            var reference = halfEncodingInput(format, encoding)
            var actual    = reference
            reference.convertColorEncoding(encoding)
            if hardware
            {
                Swag.require(try actual.convertColorEncoding(encoding, .Gpu, device) == .Gpu)
            }
            else
            {
                try actual.convertColorEncodingGpu(encoding, device)
            }

            assertRearrangedImage(ref actual, ref reference)
        }
    }

    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanEncoding(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanEncoding(false)
}
