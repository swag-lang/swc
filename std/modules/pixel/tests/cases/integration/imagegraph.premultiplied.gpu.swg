#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyPremultipliedGraph(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyPremultipliedGraph(device, device)

    let input = premultipliedGraphInput(.BGRA8)
    let before = input
    let graph = premultipliedGraphPlan()
    let branches = eagerPremultipliedGraphBranches(ref input)
    let native = branches.base.mixed(branches.overlay, -1, 1, .SourceOver)
    let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000,
                                      uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000}
    var trace: ImageBatchTrace
    let accelerated = expect graph.run(ref input, .Auto, device, ref profile, ref trace)
    Swag.require(accelerated.placement == .Gpu and trace.decision.reason == .GpuCost)
    assertByteMixImage(ref accelerated.image, ref native, ref branches.base, ref branches.overlay, -1, 1, .SourceOver)
    Swag.require(trace.dispatches == 7 and trace.imageUploads == 1 and trace.copies == 1)

    var shared, base, overlay: ImageBatch
    shared.crop(1, 1, 7, 5)
    base.crop(1, 1, 4, 3)
    overlay.resize(19, 11)
    let fallbackGraph = ImageGraph.mix(shared, base, overlay, 1, 0, .SourceOver)
    let fallbackReference = expect fallbackGraph.run(ref input, .Cpu)
    let limit = device.features().maxStorageBufferBytes
    Gpu.Diagnostics.setStorageBufferLimit(device, 640)
    defer Gpu.Diagnostics.setStorageBufferLimit(device, limit)
    // The shared input and base fit. The larger overlay's buffer cannot be
    // bound, so the complete native graph restarts from the source image.
    let binds = device.stats().pipelineBinds
    let recovered = expect fallbackGraph.run(ref input, .Auto, device, ref profile, ref trace)
    Swag.require(recovered.placement == .Cpu and trace.decision.reason == .GpuFailed and trace.submissions == 0)
    Swag.require(trace.fallbackError.value() is Errors.BadParameterError and device.stats().pipelineBinds == binds)
    assertExpandedStorage(ref recovered.image, ref fallbackReference.image)
    assertExpandedStorage(ref input, ref before)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
