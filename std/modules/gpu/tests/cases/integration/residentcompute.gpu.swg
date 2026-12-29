#global private
#global #[Swag.StrictSafety]

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    let device = expect VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer VulkanDevice.close(device)
    expect verifyResidentComputeDevice(device)
    expect verifyResidentTypedDevice(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
