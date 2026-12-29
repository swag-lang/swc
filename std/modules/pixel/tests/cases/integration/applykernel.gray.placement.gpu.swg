#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let binds = device.stats().pipelineBinds
    expect verifyGrayKernels(device)
    if not supportsGrayKernel(device)
    {
        Swag.require(device.stats().pipelineBinds == binds)
    }

    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyGrayKernels(device, device)
    if supportsGrayKernel(device)
    {
        var image = grayKernelTestImage(.Gray16, 5, 3)
        let before = image
        let storage = image.pixels.buffer
        let limit = device.features().maxStorageBufferBytes
        Gpu.Diagnostics.setStorageBufferLimit(device, 64 * 1024)
        defer Gpu.Diagnostics.setStorageBufferLimit(device, limit)
        let binds = device.stats().pipelineBinds
        // The small input fits. Binding the larger normalization lookup fails.
        requireError(try image.applyKernel(.GaussianBlur5x5, .Gpu, device), Errors.BadParameterError)
        assertExpandedStorage(ref image, ref before)
        Swag.require(image.pixels.buffer == storage and device.stats().pipelineBinds == binds)
    }

    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
