#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

func verifyVulkanHslAxes(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let color = Color.fromArgb(139, 17, 107, 213)
    for format in PackedRearrangeTestFormats
    {
        for alpha in [AlphaMode.Straight, .Premultiplied] where alpha == .Straight or format.hasAlpha()
        {
            let input = expandTestImage(format, alpha, 17, 19)
            for mode in HslGpuTestModes where not (hslRgbPlane(mode) and format.isGrayscale())
            {
                var reference = input
                reference.fillHsl(mode, color)
                var actual = input
                if hardware
                {
                    let placement = try actual.fillHsl(mode, .Gpu, color, device)
                    Swag.require(placement == .Gpu)
                }
                else
                {
                    try actual.fillHslAxesGpu(mode, color, device)
                }
                assertRearrangedImage(ref actual, ref reference)
            }
        }
    }
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanHslAxes(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanHslAxes(false)
}
