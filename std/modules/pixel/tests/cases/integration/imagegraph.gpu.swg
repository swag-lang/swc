#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyImageGraph(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyImageGraph(device)

    let input = imageGraphFixture(.RGB8)
    let graph = imageGraphPlan()
    let expected = eagerImageGraph(ref input)
    var trace: ImageBatchTrace
    let gpu = expect graph.run(ref input, .Gpu, device, trace: ref trace)
    Swag.require(gpu.placement == .Gpu and trace.imageUploads == 1 and trace.submissions == 1 and trace.waits == 1)
    assertExpandedStorage(ref gpu.image, ref expected)

    let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000,
                                      uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000}
    let accelerated = expect graph.run(ref input, .Auto, device, ref profile, ref trace)
    Swag.require(accelerated.placement == .Gpu and trace.decision.reason == .GpuCost)
    assertExpandedStorage(ref accelerated.image, ref expected)

    let limit = device.features().maxStorageBufferBytes
    Gpu.Diagnostics.setStorageBufferLimit(device, 64)
    defer Gpu.Diagnostics.setStorageBufferLimit(device, limit)
    let recovered = expect graph.run(ref input, .Auto, device, ref profile, ref trace)
    Swag.require(recovered.placement == .Cpu and trace.decision.reason == .GpuFailed and trace.submissions == 0)
    Swag.require(trace.fallbackError.value() is Errors.BadParameterError)
    assertExpandedStorage(ref recovered.image, ref expected)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
