#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func verifyVulkanFill(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let color = Color.fromArgb(129_u8, 176_u8, 13_u8, 55_u8)
    for format in PackedRearrangeTestFormats
    {
        var image = rearrangeInput(format, 13, 7)
        var expected = image
        expected.fill(color)
        if hardware
        {
            Swag.require((try image.fill(color, .Gpu, device)) == .Gpu)
        }
        else
        {
            try image.fillGpu(color, device)
        }
        assertRearrangedImage(ref image, ref expected)
        expected.clear()
        if hardware
        {
            Swag.require((try image.clear(.Gpu, device)) == .Gpu)
        }
        else
        {
            try image.clearGpu(device)
        }
        assertRearrangedImage(ref image, ref expected)
    }
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanFill(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanFill(false)
}
