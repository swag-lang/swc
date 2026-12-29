#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global #[Swag.StrictSafety]

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    let device = expect VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer VulkanDevice.close(device)
    checkLargeParameterDispatch(device)
}
