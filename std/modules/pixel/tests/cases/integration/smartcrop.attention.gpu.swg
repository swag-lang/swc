#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

private func verifyVulkanAttention(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let caps = device.features()
    var source = Image.create(39, 13, .Gray8)
    source.fill(Color.fromRgb(128, 128, 128))
    var trace: Gpu.ComputeDispatchTrace

    if not (caps.float32Rte and caps.float32DenormPreserve and caps.float32SignedZeroInfNanPreserve)
    {
        var failure: Swag.Error
        if hardware
        {
            discard catch source.smartCropRect(1, .Attention, .Gpu, device, ref trace) into failure
        }
        else
        {
            let window = source.smartCropWindow(1)
            discard catch source.smartAttentionCropGpu(window, device, ref trace) into failure
        }
        Swag.require(failure.value() is ImageProcessingError and trace.stage == .None)
        Console.println("Attention blur device lacks strict float32 controls. Rejection verified.")
    }
    else
    {
        try verifyAttentionSmartCropDevice(device)
        if hardware
        {
            // The native saliency expression can leave a small rounding residual on flat gray.
            let reference = source.smartCropRect(1, .Attention)
            let outcome = try source.smartCropRect(1, .Attention, .Gpu, device, ref trace)
            if outcome.rect != reference
            {
                Console.println("Forced Attention crop on %: native %, GPU %.", caps.name, reference, outcome.rect)
            }
            Swag.require(outcome.placement == .Gpu and outcome.rect == reference)
            Swag.require(trace.stats.recordedDispatches == 1 and trace.stats.waits == 1)
        }
        Console.println("Attention blur bit parity verified on %.", caps.name)
    }
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanAttention(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanAttention(false)
}
