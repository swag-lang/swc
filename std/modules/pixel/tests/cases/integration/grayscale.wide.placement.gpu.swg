#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

private func verifyVulkanWideGrayscale(device: *Gpu.VulkanDevice, physical: bool) fail
    where waits
{
    let hardware = physical ? device : null
    let binds = device.stats().pipelineBinds
    try verifyGrayscaleIdentity(device, hardware)
    Swag.require(device.stats().pipelineBinds == binds)
    try verifyWideGrayscaleDevice(device, hardware)
    if supportsGrayscaleFloat32(device)
    {
        let limit = device.features().maxStorageBufferBytes
        Gpu.Diagnostics.setStorageBufferLimit(device, 64 * 1024)
        defer Gpu.Diagnostics.setStorageBufferLimit(device, limit)
        let source = wideGrayscaleInput(.RGB16, 17, 5)
        var image = source
        let submitted = device.stats().pipelineBinds
        requireError(try image.grayscaleGpu(device, 0.37), Errors.BadParameterError)
        assertExpandedStorage(ref image, ref source)
        Swag.require(device.stats().pipelineBinds == submitted)
    }

    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyVulkanWideGrayscale(device, false)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyVulkanWideGrayscale(device, true)
}
