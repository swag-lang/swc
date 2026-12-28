#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

private func verifyVulkanHdrDisplay(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let gpu: Gpu.IDevice = device
    let caps = gpu.features()
    if caps.float32Rte and caps.float32DenormPreserve and caps.float32SignedZeroInfNanPreserve
    {
        try verifyHdrDisplayDevice(gpu, hardware ? device : null)
    }
    else
    {
        var display: HdrDisplay
        let pixels: [9] u16 = [0, 1, 16, 256, 511, 512, 768, 1022, 1023]
        let frame = try hdrDisplayTestFrame(pixels)
        let memory = device.stats().peakAllocatedBytes
        var destination = Image.create(1, 1, .RGBA8, [1_u8, 2, 3, 4])
        let storage = cast(u64, destination.pixels.storage())
        requireError(try display.convertDisplayImageGpu(ref frame, ref destination, gpu), ImageProcessingError)
        if hardware
        {
            requireError(try display.convertToImage(ref frame, ref destination, .Gpu, device), ImageProcessingError)
        }
        Swag.require(cast(u64, destination.pixels.storage()) == storage)
        Swag.require(Slice.equals(destination.pixels.toSlice(), [1_u8, 2, 3, 4]))
        Swag.require(device.stats().peakAllocatedBytes == memory)
    }
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanHdrDisplay(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanHdrDisplay(false)
}
