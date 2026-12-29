#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

func verifyVulkanSignedMap(hardware: bool) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: hardware, validation: true})
    defer VulkanDevice.close(device)
    verifySignedMap(device)
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanSignedMap(false)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    expect verifyVulkanSignedMap(true)
}
