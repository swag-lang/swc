#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

private func graphWithFinalColorTable()->ImageGraph
{
    var shared, base, overlay: ImageBatch
    shared.crop(1, 1, 5, 3)
    shared.applyKernel(.GaussianBlur3x3Light)
    base.resize(4, 3)
    overlay.invert()
    return ImageGraph.mix(shared, base, overlay, 2, 1)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    discard expect verifyImageGraphPrefix(device)
    expect verifySharedImageGraphSnapshot(device)

    let small = imageGraphPrefixInput(.RGBA8, 7, 5)
    let before = small
    let fallbackGraph = graphWithFinalColorTable()
    let limit = device.features().maxStorageBufferBytes
    Gpu.Diagnostics.setStorageBufferLimit(device, 192)
    defer Gpu.Diagnostics.setStorageBufferLimit(device, limit)
    let binds = device.stats().pipelineBinds
    requireError(try fallbackGraph.runOnComputeDevice(ref small, device), Errors.BadParameterError)
    assertExpandedStorage(ref small, ref before)
    Swag.require(device.stats().pipelineBinds == binds)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    discard expect verifyImageGraphPrefix(device)
    expect verifySharedImageGraphSnapshot(device)
    let input = imageGraphPrefixInput()
    let graph = imageGraphPrefixPlan()
    let expected = eagerImageGraphPrefix(ref input)
    var trace: ImageBatchTrace
    let result = expect graph.run(ref input, .Gpu, device, trace: ref trace)
    Swag.require(result.placement == .Gpu and trace.dispatches == 7 and trace.copies == 1)
    Swag.require(trace.imageUploads == 1 and trace.readbackBytes == result.image.byteCount and trace.waits == 1)
    assertExpandedStorage(ref result.image, ref expected)

    let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000,
                                      uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000}
    let accelerated = expect graph.run(ref input, .Auto, device, ref profile, ref trace)
    Swag.require(accelerated.placement == .Gpu and trace.decision.reason == .GpuCost)
    assertExpandedStorage(ref accelerated.image, ref expected)

    let small = imageGraphPrefixInput(.RGBA8, 7, 5)
    let before = small
    let fallbackGraph = graphWithFinalColorTable()
    let native = expect fallbackGraph.run(ref small, .Cpu)

    // Only the right branch's color table exceeds this limit. Earlier passes
    // can be recorded, but the incomplete list must never be submitted.
    let limit = device.features().maxStorageBufferBytes
    Gpu.Diagnostics.setStorageBufferLimit(device, 192)
    defer Gpu.Diagnostics.setStorageBufferLimit(device, limit)
    let binds = device.stats().pipelineBinds
    let recovered = expect fallbackGraph.run(ref small, .Auto, device, ref profile, ref trace)
    Swag.require(recovered.placement == .Cpu and trace.decision.reason == .GpuFailed and trace.submissions == 0)
    Swag.require(trace.fallbackError.value() is Errors.BadParameterError and device.stats().pipelineBinds == binds)
    assertExpandedStorage(ref recovered.image, ref native.image)
    assertExpandedStorage(ref small, ref before)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
