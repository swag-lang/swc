#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let binds = device.stats().pipelineBinds
    expect verifyWideHistogramDevice(device)
    if not supportsWideColorHistogram(device)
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
    expect verifyWideHistogramDevice(device, device)

    let input = wideHistogramInput(.RGB16, 17, 9)
    var accumulated = input.histogram({thresholds: {0.2, 0.8}})
    let before = accumulated
    let binds = device.stats().pipelineBinds
    if supportsWideColorHistogram(device)
    {
        // Uploading the small input succeeds, then the normalization lookup
        // cannot be bound. No part of that count may be published.
        let limit = device.features().maxStorageBufferBytes
        Gpu.Diagnostics.setStorageBufferLimit(device, 64 * 1024)
        defer Gpu.Diagnostics.setStorageBufferLimit(device, limit)
        requireError(try accumulated.add(ref input, {}, .Gpu, device), Errors.BadParameterError)
    }
    else
    {
        requireError(try accumulated.add(ref input, {}, .Gpu, device), ImageProcessingError)
    }

    assertHistogramsMatch(ref accumulated, ref before)
    Swag.require(device.stats().pipelineBinds == binds)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
