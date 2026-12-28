#global private

using Core

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer Gpu.VulkanDevice.close(device)
    expect verifyEntropySmartCropDevice(device)

    var source = Image.create(39, 13, .Gray8)
    source.fill(Color.fromRgb(127, 127, 127))
    var trace: Gpu.ComputeDispatchTrace
    let outcome = expect source.smartCropRect(1, .Entropy, .Gpu, device, ref trace)
    Swag.require(outcome.placement == .Gpu and outcome.rect == Math.Rectangle{12, 0, 13, 13})
    Swag.require(trace.stats.recordedDispatches == 1 and trace.stats.waits == 1)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
