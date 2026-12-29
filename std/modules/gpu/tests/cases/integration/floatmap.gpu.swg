#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

using Core

func verifyVulkanFloatMap(hardware: bool) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: hardware, validation: true})
    defer VulkanDevice.close(device)
    if verifyFloatMapDevice(device)
    {
        Console.println("Strict F32x2, F32x3 and F32x4 GPU parity verified.")
    }
    else
    {
        Console.println("Strict F32x2, F32x3 and F32x4 GPU capability rejection verified.")
    }
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanFloatMap(false)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    expect verifyVulkanFloatMap(true)
}
