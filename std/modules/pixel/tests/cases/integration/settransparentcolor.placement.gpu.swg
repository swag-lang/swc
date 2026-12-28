#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

func verifyVulkanTransparentColor(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let replacement = Color.fromArgb(19, 231, 7, 149)
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        for mode in [AlphaMode.Straight, .Premultiplied]
        {
            let input = transparentColorTestImage(format, mode, 17, 19)
            var reference = input
            reference.setTransparentColor(replacement)

            var actual = input
            if hardware
            {
                let placement = try actual.setTransparentColor(replacement, .Gpu, device)
                Swag.require(placement == .Gpu)
            }
            else
            {
                try actual.setTransparentColorGpu(replacement, device)
            }
            Swag.require(actual.alphaMode == .Straight)
            assertRearrangedImage(ref actual, ref reference)
        }
    }
    try verifyPackedTransparentColor(device, hardware ? device : null)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanTransparentColor(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanTransparentColor(false)
}
