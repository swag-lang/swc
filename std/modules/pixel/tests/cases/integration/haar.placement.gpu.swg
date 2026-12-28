#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core, ImageStatistics

func verifyVulkanHaar(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let caps = device.features()
    if not (caps.float32Rte and caps.float32DenormPreserve and caps.float32SignedZeroInfNanPreserve)
    {
        let source = haarPlacementInput(131, 117, .RGBA8)
        var rejected: Swag.Error
        discard catch extractHaarFeaturesGpu(ref source, 128, device) into rejected
        Swag.require(rejected.value() is ImageProcessingError)
        Console.println("Haar device lacks strict float32 controls. Rejection verified.")
        return
    }

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let source = haarPlacementInput(193, 139, format)
        let native = extractHaarFeatures(source, 128)
        if hardware
        {
            let result = try extractHaarFeatures(source, .Gpu, 128, device)
            Swag.require(result.placement == .Gpu)
            assertHaarPlacement(ref result.features, ref native)
        }
        else
        {
            let features = try extractHaarFeaturesGpu(ref source, 128, device)
            assertHaarPlacement(ref features, ref native)
        }
    }
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
    Console.println("Haar shader parity verified on %.", caps.name)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanHaar(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanHaar(false)
}
