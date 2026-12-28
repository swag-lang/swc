#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

private func verifyVulkanFloatHalf(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    if supportsHalfFloatDevice(device)
    {
        try verifyFloatHalfDevice(device, hardware ? device : null)
        try verifyFloatHalfDomain(device, hardware ? device : null)
    }
    else
    {
        let input = floatingHalfTestImage(.RGBF16, 7, 5)
        let before = device.stats().peakAllocatedBytes
        requireError(try input.halveOnDevice(device), ImageProcessingError)
        if hardware
        {
            var same = input
            requireError(try same.halve(.Gpu, device), ImageProcessingError)
            Swag.require(Slice.equals(same.pixels.toSlice(), input.pixels.toSlice()))
        }
        Swag.require(device.stats().peakAllocatedBytes == before)
    }
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanFloatHalf(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanFloatHalf(false)
}
