#global public

using Core

// Options of [[Prism.openDevice]].
struct DeviceOptions
{
    public
    {
        validation: bool     // Whether the device runs under the Khronos validation layer, which must be installed.
    }
}

// Opens the Vulkan device of the platform, the one backend of Prism.
//
// Fails with the reason when the system has no Vulkan loader or no Vulkan 1.3 device with the
// features Prism needs. The device may move between threads but is used from one at a time;
// release it with [[Prism.closeDevice]].
func openDevice(options: DeviceOptions = {})->IDevice fail
{
    let device: IDevice = try VulkanDevice.open({validation: options.validation})
    return device
}

// Releases a device opened by [[Prism.openDevice]] and every resource it owns.
func closeDevice(device: IDevice)
{
    switch device
    {
    case VulkanDevice as vulkan: VulkanDevice.close(vulkan)
    }
}
