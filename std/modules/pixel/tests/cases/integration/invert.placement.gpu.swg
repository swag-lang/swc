#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func verifyVulkanInversion(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    for format in InvertIntegerFormats
    {
        for mode in [AlphaMode.Straight, .Premultiplied] where mode == .Straight or format.hasAlpha()
        {
            var image = packedInvertTestImage(format, mode, 17, 9)
            image.setColorEncoding(.Srgb)
            image.metadata.add({signature: 13_u32})
            var reference = image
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
            Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
            Swag.require(image.pixelFormat == format and image.alphaMode == mode)
            Swag.require(image.colorEncoding == .Srgb)
            Swag.require(image.metadata.count == 1 and image.metadata[0].signature == 13)
        }
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanInversion(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanInversion(false)
}
