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
        for blend in [1.0_f32, 0.37]
        {
            var image = colorTableInput(format)
            var reference = image
            reference.lightness(-0.25)
            reference.grayscale(blend)
            Swag.require((expect image.lightness(-0.25, .Gpu, device)) == .Gpu)
            Swag.require((expect image.grayscale(blend, .Gpu, device)) == .Gpu)
            Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
        }
    }
    expect verifyPackedGrayscaleGpu(device, device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyPackedGrayscaleGpu(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
