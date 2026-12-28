#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

private func verifyVulkanPremultipliedMix(hardware: bool) fail
    where waits
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let adapter = hardware ? device : null
    try verifyPremultipliedAlphaPairs(device, adapter)
    try verifyPremultipliedMix(device, adapter)

    var base = premultipliedMixInput(.RGBA8, 17, 9, 0x7AC12D01)
    let overlay = premultipliedMixInput(.BGRA8, 7, 5, 0x190E47B)
    let before = base
    let overlayBefore = overlay
    let storage = base.pixels.buffer
    let binds = device.stats().pipelineBinds
    let limit = device.features().maxStorageBufferBytes
    Gpu.Diagnostics.setStorageBufferLimit(device, 256)
    defer Gpu.Diagnostics.setStorageBufferLimit(device, limit)
    // The overlay fits in storage. Binding the larger destination snapshot
    // fails before any transformed pixels can be published.
    if hardware
    {
        requireError(try base.mix(overlay, -2, 1, .SourceOver, .Gpu, device), Errors.BadParameterError)
    }
    else
    {
        requireError(try base.mixedByteGpu(ref overlay, -2, 1, .SourceOver, device), Errors.BadParameterError)
    }

    assertExpandedStorage(ref base, ref before)
    assertExpandedStorage(ref overlay, ref overlayBefore)
    Swag.require(base.pixels.buffer == storage and device.stats().pipelineBinds == binds)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanPremultipliedMix(false)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanPremultipliedMix(true)
}
