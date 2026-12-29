#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

using Core

func verifyVulkanVolumeMap(hardware: bool) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: hardware, validation: true})
    defer VulkanDevice.close(device)
    if verifyVolumeMapDevice(device)
    {
        Console.println("Strict Grid3 f32 GPU parity verified.")
    }
    else
    {
        Console.println("Strict Grid3 f32 GPU capability rejection verified.")
    }
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    expect verifyVulkanVolumeMap(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanVolumeMap(false)
}
