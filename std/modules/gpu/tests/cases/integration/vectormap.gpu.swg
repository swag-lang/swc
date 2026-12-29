#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

func verifyVulkanVectorMap(hardware: bool) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: hardware, validation: true})
    defer VulkanDevice.close(device)
    verifyVectorDevice(device)
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanVectorMap(false)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    expect verifyVulkanVectorMap(true)
}
