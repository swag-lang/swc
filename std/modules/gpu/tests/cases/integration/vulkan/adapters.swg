#global private
#global namespace Vulkan

using Core

// A discovered adapter can be selected by identity, independent of the process's name filter.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let adapters = expect Gpu.VulkanDevice.adapters()
    var selected: maybe *const Gpu.VulkanAdapter
    let missing  = expect Guid128.parse("ffffffff-ffff-ffff-ffff-ffffffffffff")
    for ref adapter in adapters
    {
        Swag.require(adapter.name.count != 0 and adapter.id != missing)
        if adapter.headlessRequirement.isEmpty() and not adapter.id.isNull()
        {
            Swag.require(adapter.apiVersion >= VK_API_VERSION_1_3)
            if not selected
            {
                selected = adapter
            }
        }
    }

    let adapter = unwrap selected
    let device  = expect Gpu.VulkanDevice.open({adapterId: adapter.id, compileShaders: false})
    defer Gpu.VulkanDevice.close(device)
    Swag.require(device.adapterId() == adapter.id)
    var native: VkPhysicalDeviceIDProperties
    var properties = VkPhysicalDeviceProperties2{pNext: ref native}
    device.vki.vkGetPhysicalDeviceProperties2(device.physical, ref properties)
    Swag.require(Guid128.fromBytes(native.deviceUUID) == adapter.id)
    Swag.require(properties.properties.deviceType == adapter.kind)

    var reason: Gpu.VulkanStartupFailure
    catch
    {
        let unexpected = try Gpu.VulkanDevice.open({adapterId: missing, compileShaders: false})
        Gpu.VulkanDevice.close(unexpected)
    } as error
    {
        if error is Gpu.VulkanStartupError as startup
        {
            reason = startup.reason
        }
    }

    Swag.require(reason == .NoAdapterId)
}
