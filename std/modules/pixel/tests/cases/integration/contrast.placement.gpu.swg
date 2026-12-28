#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = colorTableInput(format)
        for level in ContrastTestFactors
        {
            var image = input
            var reference = input
            reference.contrast(level)
            let actual = expect image.contrast(level, .Gpu, device)
            Swag.require(actual == .Gpu)
            Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
        }
    }

    Swag.require(device.stats().validationMessages == 0)
}
