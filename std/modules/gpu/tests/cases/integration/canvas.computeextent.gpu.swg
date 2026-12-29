#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

func verifyVulkanCanvasExtent(hardware: bool) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: hardware, validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    try verifyCanvasComputeExtent(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanCanvasExtent(false)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    expect verifyVulkanCanvasExtent(true)
}
