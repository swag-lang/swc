#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func verifyVulkanImageBatch(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    var batch: ImageBatch
    batch.gamma(0.35)
    batch.crop(2, 1, 12, 7)
    batch.resize(19, 11)
    batch.gamma(2.2)

    let input = colorTableInput(.BGRA8)
    let options = ImageHistogramOptions{thresholds: {0.25, 0.75}}
    let actual = hardware ? try batch.runWithHistogram(ref input, options, .Gpu, device) :
                            try batch.evaluateOnComputeDevice(ref input, device, ref options)
    let reference = try batch.runWithHistogram(ref input, options, .Cpu)
    Swag.require(actual.placement == .Gpu)
    Swag.require(actual.image.width == 19 and actual.image.height == 11)
    Swag.require(Slice.equals(actual.image.pixels.toSlice(), reference.image.pixels.toSlice()))
    assertHistogramsMatch(ref actual.histogram, ref reference.histogram)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanImageBatch(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanImageBatch(false)
}
