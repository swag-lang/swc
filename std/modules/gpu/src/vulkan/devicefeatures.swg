#global public
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Core

impl VulkanDevice
{
    // Returns the capabilities of the open device.
    mtd const features()->DeviceFeatures
        where result from .caps => .caps

    // Returns the Vulkan UUID of the physical adapter selected for this device.
    mtd const adapterId()->Guid128 => .selectedAdapterId

    // Returns the names passed as device extensions when creating this logical device.
    //
    // Compare with [[Gpu.VulkanAdapter.deviceExtensions]] for the physical adapter's advertised list.
    // [[Gpu.VulkanDevice.features]] reports usable capabilities, including promoted core features.
    // The returned slice is valid until the device is closed.
    mtd const enabledDeviceExtensions()->[..] const string
        where result from .enabledExtensionNames.buffer
            => .enabledExtensionNames.toSlice()

    // Returns the extension feature bits enabled when opening this device.
    mtd const enabledExtensionFeatures()->VulkanExtensionFeatures => .extensionFeatureBits
}
