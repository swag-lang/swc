#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: true})
    defer Gpu.VulkanDevice.close(device)
    expect verifyPackedHistogram(device)
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer Gpu.VulkanDevice.close(device)
    expect verifyPackedHistogram(device, device)
    Swag.require(device.stats().validationMessages == 0)
}
