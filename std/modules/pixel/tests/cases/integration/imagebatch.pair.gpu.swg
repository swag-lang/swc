#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

private func verifyVulkanImageBatchPair(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    discard try verifyImageBatchPair(device)
    try verifyColorImageBatchPair(device)

    var first, second: ImageBatch
    first.crop(1, 0, 3, 2)
    second.invert()
    var source = Image.create(5, 3, .RGBA8)
    source.fill(Color.fromRgb(35, 75, 120))
    let before = source
    let expected = try first.runPair(ref source, ref second, .Cpu)
    let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000,
                                      uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000}

    var trace: ImageBatchTrace
    if hardware
    {
        let active = try first.runPair(ref source, ref second, .Auto, device, ref profile, ref trace)
        Swag.require(active.placement == .Gpu and trace.decision.reason == .GpuCost)
        Swag.require(trace.imageUploads == 1 and trace.copies == 3 and trace.submissions == 1 and trace.waits == 1)
        Swag.require(Slice.equals(active.first.pixels.toSlice(), expected.first.pixels.toSlice()))
        Swag.require(Slice.equals(active.second.pixels.toSlice(), expected.second.pixels.toSlice()))
    }

    let limit = device.features().maxStorageBufferBytes
    Gpu.Diagnostics.setStorageBufferLimit(device, 64)
    defer Gpu.Diagnostics.setStorageBufferLimit(device, limit)
    let pipelineBinds = device.stats().pipelineBinds
    trace = {}
    var failure: Swag.Error
    discard catch first.evaluatePairOnComputeDevice(ref source, ref second, device, ref trace) into failure
    Swag.require(failure.value() is Errors.BadParameterError and trace.submissions == 0)
    Swag.require(device.stats().pipelineBinds == pipelineBinds)
    if hardware
    {
        let fallback = try first.runPair(ref source, ref second, .Auto, device, ref profile, ref trace)
        Swag.require(fallback.placement == .Cpu and trace.decision.reason == .GpuFailed)
        Swag.require(not trace.fallbackError.isEmpty() and trace.submissions == 0)
        Swag.require(Slice.equals(fallback.first.pixels.toSlice(), expected.first.pixels.toSlice()))
        Swag.require(Slice.equals(fallback.second.pixels.toSlice(), expected.second.pixels.toSlice()))
    }
    Swag.require(Slice.equals(source.pixels.toSlice(), before.pixels.toSlice()))
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanImageBatchPair(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanImageBatchPair(false)
}
