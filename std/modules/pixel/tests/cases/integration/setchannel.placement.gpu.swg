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
        var image = colorTableInput(format)
        var reference = image
        reference.setAlpha(35)
        reference.setChannel(.Blue | .Red, .MeanRGB)
        Swag.require((expect image.setAlpha(35, .Gpu, device)) == .Gpu)
        Swag.require((expect image.setChannel(.Blue | .Red, .MeanRGB, 0, .Gpu, device)) == .Gpu)
        Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
    }
    expect verifyPackedChannelWrites(device, device)
    expect verifyFloatChannelWrites(device, device)
    expect verifyAssociatedAlphaWrites(device, device)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyPackedChannelWrites(device)
    expect verifyFloatChannelWrites(device)
    expect verifyAssociatedAlphaWrites(device)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
