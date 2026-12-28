#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyPackedYuvGpu(device, device)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyPackedYuvGpu(device)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
