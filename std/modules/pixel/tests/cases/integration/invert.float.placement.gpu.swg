#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func verifyVulkanFloatInversion(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    let strict = supportsInvertFloat(device)
    for format in InvertFloatFormats
    {
        for mode in [AlphaMode.Straight, .Premultiplied] where mode == .Straight or format.hasAlpha()
        {
            let input = floatingInvertTestImage(format, mode, 17, 9)
            var image = input
            if not strict
            {
                var error: Swag.Error
                if hardware
                {
                    discard catch image.invert(.Gpu, device) into error
                }
                else
                {
                    discard catch image.invertGpu(device) into error
                }
                Swag.require(error.value() is ImageProcessingError)
                Swag.require(Slice.equals(image.pixels.toSlice(), input.pixels.toSlice()))
                continue
            }

            var reference = input
            reference.invert()
            if hardware
            {
                let actual = try image.invert(.Gpu, device)
                Swag.require(actual == .Gpu)
            }
            else
            {
                try image.invertGpu(device)
            }
            assertFloatInversionsMatch(ref image, ref reference, ref input)
        }
    }
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanFloatInversion(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanFloatInversion(false)
}
