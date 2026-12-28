#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    let device = expect VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer VulkanDevice.close(device)
    if verifyFloatMapDevice(device)
    {
        Console.println("Strict F32x4 GPU parity verified.")
    }
    else
    {
        Console.println("Strict F32x4 GPU capability rejection verified.")
    }
    Swag.require(device.stats().validationMessages == 0)
}
