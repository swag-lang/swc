#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

private func verifyVulkanResidentMips(hardware: bool) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: hardware, validation: true})
    defer VulkanDevice.close(device)
    try verifyResidentMipDevice(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    expect verifyVulkanResidentMips(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanResidentMips(false)
}
