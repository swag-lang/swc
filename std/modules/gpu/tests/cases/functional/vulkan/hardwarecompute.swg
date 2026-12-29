#global private
#global namespace Vulkan
#global #[Swag.StrictSafety]

// Strict compute selects only adapters identified by their driver as physical GPUs.
#test
{
    Swag.require(isHardwareComputeAdapter(.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU))
    Swag.require(isHardwareComputeAdapter(.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU))
    Swag.require(not isHardwareComputeAdapter(.VK_PHYSICAL_DEVICE_TYPE_CPU))
    Swag.require(not isHardwareComputeAdapter(.VK_PHYSICAL_DEVICE_TYPE_OTHER))
    Swag.require(not isHardwareComputeAdapter(.VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU))
}
