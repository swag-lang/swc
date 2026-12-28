#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func verifyVulkanFade(requireHardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: requireHardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let target = Color.fromArgb(7_u8, 12_u8, 178_u8, 229_u8)
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        for blend in [0_f32, 0.35, 1]
        {
            var actual = colorTableInput(format)
            var expected = actual
            expected.fade(target, blend)
            if requireHardware
            {
                Swag.require((try actual.fade(target, blend, .Gpu, device)) == .Gpu)
            }
            else
            {
                try actual.fadeGpu(target, blend, device)
            }
            Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
        }
    }
    try verifyPackedFade(device, requireHardware ? device : null)
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanFade(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanFade(false)
}
