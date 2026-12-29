#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

func verifyVulkanResidentRange(hardware: bool) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: hardware, validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    try verifyResidentRange(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanResidentRange(false)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    expect verifyVulkanResidentRange(true)
}
