#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func verifyVulkanExpansion(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let color = Color.fromArgb(127_u8, 31_u8, 149_u8, 237_u8)

    for format in PackedRearrangeTestFormats
    {
        for mode in [AlphaMode.Straight, .Premultiplied] where mode == .Straight or format.hasAlpha()
        {
            let input = expandTestImage(format, mode, 17, 9)
            for margin in ExpandTestMargins
            {
                let reference = input.expanded(margin.left, margin.top, margin.right, margin.bottom, color)
                if hardware
                {
                    let copied = try input.expanded(margin.left, margin.top, margin.right, margin.bottom, .Gpu, color, device)
                    Swag.require(copied.placement == .Gpu)
                    assertRearrangedImage(ref copied.image, ref reference)

                    var inPlace = input
                    let placement = try inPlace.expand(margin.left, margin.top, margin.right, margin.bottom, .Gpu, color, device)
                    Swag.require(placement == .Gpu)
                    assertRearrangedImage(ref inPlace, ref reference)
                }
                else
                {
                    let actual = try input.expandedPackedGpu(margin.left, margin.top, margin.right, margin.bottom, color, device)
                    assertExpandedStorage(ref actual, ref reference)
                }
            }
        }
    }
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanExpansion(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanExpansion(false)
}
