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
    Swag.require(adapter.limits.maxImageDimension2D == properties.properties.limits.maxImageDimension2D)
    Swag.require(adapter.limits.maxComputeWorkGroupCount == properties.properties.limits.maxComputeWorkGroupCount)

    var familyCount: u32
    device.vki.vkGetPhysicalDeviceQueueFamilyProperties(device.physical, ref familyCount, null)
    Swag.require(familyCount == adapter.queueFamilies.count and familyCount != 0)
    var families: Array!{VkQueueFamilyProperties}
    families.resize(familyCount)
    device.vki.vkGetPhysicalDeviceQueueFamilyProperties(device.physical, ref familyCount, families.buffer)
    for ref family, index in families
    {
        let discovered = ref adapter.queueFamilies[index]
        Swag.require(discovered.queueFlags == family.queueFlags)
        Swag.require(discovered.queueCount == family.queueCount)
        Swag.require(discovered.timestampValidBits == family.timestampValidBits)
    }

    let graphics = device.queueFamily(.Graphics)
    let compute  = device.queueFamily(.Compute)
    let transfer = device.queueFamily(.Transfer)
    let enabled  = device.features()
    Swag.require(enabled.asyncCompute == (graphics != compute))
    Swag.require(enabled.transferQueue == (graphics != transfer))
    let requirements: [3] VkQueueFlagBits = [
        .VK_QUEUE_GRAPHICS_BIT | .VK_QUEUE_COMPUTE_BIT, .VK_QUEUE_COMPUTE_BIT, .VK_QUEUE_TRANSFER_BIT]
    for kind in [Gpu.QueueKind.Graphics, .Compute, .Transfer]
    {
        let family = device.queueFamily(kind)
        let index  = cast(u32, kind)
        Swag.require(family < adapter.queueFamilies.count)
        let props = ref adapter.queueFamilies[family]
        Swag.require(props.queueCount != 0)

        // Vulkan allows transfers implicitly in the graphics and compute families.
        if kind != .Transfer or family != graphics
        {
            Swag.require((props.queueFlags & requirements[index]) == requirements[index])
        }

        var nativeQueue: VkQueue
        device.vkd.vkGetDeviceQueue(device.device, family, 0, ref nativeQueue)
        Swag.require(nativeQueue == device.queues[device.kindQueue[index]].queue)
    }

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
