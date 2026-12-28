#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

private func verifyVulkanPremultipliedGrayscale(device: *Gpu.VulkanDevice, physical: bool) fail
    where waits
{
    let hardware = physical ? device : null
    let binds = device.stats().pipelineBinds
    try verifyPremultipliedGrayscale(device, hardware)
    if supportsGrayscaleFloat32(device)
    {
        let limit = device.features().maxStorageBufferBytes
        defer Gpu.Diagnostics.setStorageBufferLimit(device, limit)
        let submitted = device.stats().pipelineBinds
        for format in PremultipliedGrayscaleFormats
        {
            Gpu.Diagnostics.setStorageBufferLimit(device, premultipliedGrayscaleStorageLimit(format))
            try verifyPremultipliedGrayscaleStorageLimit(format, device, hardware)
        }
        Swag.require(device.stats().pipelineBinds == submitted)
    }
    else
    {
        Swag.require(device.stats().pipelineBinds == binds)
    }

    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyVulkanPremultipliedGrayscale(device, false)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyVulkanPremultipliedGrayscale(device, true)
}
