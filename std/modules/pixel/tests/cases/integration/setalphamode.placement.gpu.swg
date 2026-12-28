#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

func verifyVulkanAlphaConversion(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    for format in [PixelFormat.RGBA8, .BGRA8, .GrayAlpha8]
    {
        var image = rearrangeInput(format, 17, 9)
        for association in [AlphaMode.Straight, .Premultiplied]
        {
            let reference = image.convertedAlphaTo(association)
            if hardware
            {
                let copy = try image.convertedAlphaTo(association, .Gpu, device)
                Swag.require(copy.placement == .Gpu)
                assertRearrangedImage(ref copy.image, ref reference)
                Swag.require((try image.convertAlphaTo(association, .Gpu, device)) == .Gpu)
            }
            else
            {
                try image.convertAlphaGpu(association, device)
            }
            assertRearrangedImage(ref image, ref reference)
        }
    }
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanAlphaConversion(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanAlphaConversion(false)
}
