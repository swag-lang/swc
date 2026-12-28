#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func verifyVulkanColorize(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = colorizeTestImage(format, 17, 19)
        for args in ColorizeTestParameters
        {
            var reference = input
            reference.colorize(args.hue, args.saturation, args.strength)

            var actual = input
            if hardware
            {
                let placement = try actual.colorize(args.hue, args.saturation, .Gpu, args.strength, device)
                Swag.require(placement == .Gpu)
            }
            else
            {
                try actual.colorizeByteGpu(args.hue, args.saturation, args.strength, device)
            }
            Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
            Swag.require(actual.metadata[0].signature == 15 and actual.colorEncoding == .Srgb)
        }
    }
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanColorize(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanColorize(false)
}
