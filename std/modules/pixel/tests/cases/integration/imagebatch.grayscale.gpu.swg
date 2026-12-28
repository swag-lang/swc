#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyResidentBatchGrayscale(device, device)

    let input = imageBatchGrayscaleInput(.BGRA8)
    let before = input
    let storage = input.pixels.storage()
    let batch = imageBatchGrayscalePlan(0.37)
    let expected = eagerImageBatchGrayscale(ref input, 0.37)
    let counts = expected.histogram()
    let profile = imageBatchGrayscaleProfile()
    let limit = device.features().maxStorageBufferBytes
    Gpu.Diagnostics.setStorageBufferLimit(device, 4096)
    defer Gpu.Diagnostics.setStorageBufferLimit(device, limit)
    let submitted = device.stats().pipelineBinds
    var trace: ImageBatchTrace
    let result = expect batch.runWithHistogram(ref input, placement: .Auto, device: device, profile: ref profile, trace: ref trace)
    Swag.require(result.placement == .Cpu and trace.decision.reason == .GpuFailed)
    Swag.require(trace.fallbackError.value() is Errors.BadParameterError)
    Swag.require(trace.submissions == 0 and device.stats().pipelineBinds == submitted)
    assertRearrangedImage(ref result.image, ref expected)
    assertHistogramsMatch(ref result.histogram, ref counts)
    assertRearrangedImage(ref input, ref before)
    Swag.require(input.pixels.storage() == storage)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyResidentBatchGrayscale(device)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
