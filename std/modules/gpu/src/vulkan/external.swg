#global internal

using Core, Vulkan

#static if #os == Swag.TargetOs.Windows
{
    const ExternalMemoryExtension    = VK_KHR_EXTERNAL_MEMORY_WIN32_EXTENSION_NAME
    const ExternalSemaphoreExtension = VK_KHR_EXTERNAL_SEMAPHORE_WIN32_EXTENSION_NAME
    const ExternalMemoryType         = VkExternalMemoryHandleTypeFlagBits.VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_WIN32_BIT
    const ExternalSemaphoreType      = VkExternalSemaphoreHandleTypeFlagBits.VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_OPAQUE_WIN32_BIT
}
else
{
    const ExternalMemoryExtension    = VK_KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME
    const ExternalSemaphoreExtension = VK_KHR_EXTERNAL_SEMAPHORE_FD_EXTENSION_NAME
    const ExternalMemoryType         = VkExternalMemoryHandleTypeFlagBits.VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_FD_BIT
    const ExternalSemaphoreType      = VkExternalSemaphoreHandleTypeFlagBits.VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_OPAQUE_FD_BIT
}

public struct VulkanSharedTarget
{
    public target:   TargetHandle
    ready:    VkSemaphore
    reusable: VkSemaphore
    public ticket:   SubmitTicket
}

// Exported ownership of the native memory and two semaphore handles of a shared color target.
public struct VulkanExternalImage
{
    public memory:     maybe *void
    public ready:      maybe *void
    public reusable:   maybe *void
    public memorySize: u64
    public deviceUuid: [16] u8
    public driverUuid: [16] u8
    public width:      u32
    public height:     u32
}

private func closeSharedTargetHandle(handle: maybe *void)
{
    if handle
    {
        #static if #os == Swag.TargetOs.Windows
        {
            discard Win32.CloseHandle(cast(Win32.HANDLE, handle))
        }
        else if #os == Swag.TargetOs.Linux
        {
            discard Linux.close(cast(s32, cast(u64, handle) - 1))
        }
    }
}

impl VulkanDevice
{
    mtd checkExternalImage(info: VkImageCreateInfo) fail
    {
        if not .externalImages
        {
            fail Swag.SystemError{"the Vulkan device cannot share images with OpenGL"}
        }

        let external = VkPhysicalDeviceExternalImageFormatInfo{handleType: ExternalMemoryType}
        let format   = VkPhysicalDeviceImageFormatInfo2{pNext: ref external, format: info.format, type: info.imageType, tiling: info.tiling, usage: info.usage, flags: info.flags}
        var props: VkExternalImageFormatProperties
        var result   = VkImageFormatProperties2{pNext: ref props}
        try check(.vki.vkGetPhysicalDeviceImageFormatProperties2(.physical, ref format, ref result), "vkGetPhysicalDeviceImageFormatProperties2")
        if not (props.externalMemoryProperties.externalMemoryFeatures & .VK_EXTERNAL_MEMORY_FEATURE_EXPORTABLE_BIT)
        {
            fail Swag.SystemError{"the Vulkan device cannot export this image format"}
        }
    }

    mtd allocateExternalImage(image: VkImage, requirements: VkMemoryRequirements)->VulkanAllocation fail
    {
        let kind      = try .memory.findType(requirements.memoryTypeBits, cast(VkMemoryPropertyFlags, 0), .VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)
        let dedicated = VkMemoryDedicatedAllocateInfo{image: image}
        let export    = VkExportMemoryAllocateInfo{pNext: ref dedicated, handleTypes: ExternalMemoryType}
        let info      = VkMemoryAllocateInfo{pNext: ref export, allocationSize: requirements.size, memoryTypeIndex: kind}
        var result    = VulkanAllocation{size: requirements.size}
        try .memory.checkBudget(result.size)
        try check(.vkd.vkAllocateMemory(.device, ref info, null, ref result.memory), "vkAllocateMemory")
        .memory.accountAllocation(result.size)
        .memory.usedBytes += result.size
        return result
    }

    public mtd createSharedTarget(width, height: u32)->VulkanSharedTarget fail
    {
        if not .externalImages
        {
            fail Swag.SystemError{"the Vulkan device cannot share images with OpenGL"}
        }

        let external = VkPhysicalDeviceExternalSemaphoreInfo{handleType: ExternalSemaphoreType}
        var props: VkExternalSemaphoreProperties
        .vki.vkGetPhysicalDeviceExternalSemaphoreProperties(.physical, ref external, ref props)
        if not (props.externalSemaphoreFeatures & .VK_EXTERNAL_SEMAPHORE_FEATURE_EXPORTABLE_BIT)
        {
            fail Swag.SystemError{"the Vulkan device cannot export binary semaphores"}
        }

        var result: VulkanSharedTarget
        defer #fail .destroySharedTarget(ref result)
        result.target = try .createTargetImpl({width: width, height: height}, true)
        let export = VkExportSemaphoreCreateInfo{handleTypes: ExternalSemaphoreType}
        let info   = VkSemaphoreCreateInfo{pNext: ref export}
        try check(.vkd.vkCreateSemaphore(.device, ref info, null, ref result.ready), "vkCreateSemaphore")
        try check(.vkd.vkCreateSemaphore(.device, ref info, null, ref result.reusable), "vkCreateSemaphore")
        return result
    }

    public mtd destroySharedTarget(shared: *VulkanSharedTarget)
    {
        let device: IDevice = me
        catch device.wait(shared.ticket)
        if shared.ready != cast(VkSemaphore, 0)
        {
            .vkd.vkDestroySemaphore(.device, shared.ready, null)
        }

        if shared.reusable != cast(VkSemaphore, 0)
        {
            .vkd.vkDestroySemaphore(.device, shared.reusable, null)
        }

        device.destroyTarget(shared.target)
        deref shared = {}
    }

    // Returns handles owned by the caller. A file descriptor is encoded as its value plus one.
    public mtd exportSharedTarget(shared: *const VulkanSharedTarget)->VulkanExternalImage fail
    {
        let target     = try .target(shared.target)
        let allocation = target.colors[0].allocation
        var id: VkPhysicalDeviceIDProperties
        var props      = VkPhysicalDeviceProperties2{pNext: ref id}
        .vki.vkGetPhysicalDeviceProperties2(.physical, ref props)

        var result = VulkanExternalImage{memorySize: allocation.size,
                                         width: target.desc.width, height: target.desc.height,
                                         deviceUuid: id.deviceUUID, driverUuid: id.driverUUID}
        defer #fail
        {
            closeSharedTargetHandle(result.memory)
            closeSharedTargetHandle(result.ready)
            closeSharedTargetHandle(result.reusable)
        }

        #static if #os == Swag.TargetOs.Windows
        {
            let memory = VkMemoryGetWin32HandleInfoKHR{memory: allocation.memory, handleType: ExternalMemoryType}
            try check(.vkd.vkGetMemoryWin32HandleKHR!(.device, ref memory, ref result.memory), "vkGetMemoryWin32HandleKHR")
            let ready = VkSemaphoreGetWin32HandleInfoKHR{semaphore: shared.ready, handleType: ExternalSemaphoreType}
            try check(.vkd.vkGetSemaphoreWin32HandleKHR!(.device, ref ready, ref result.ready), "vkGetSemaphoreWin32HandleKHR")
            let reusable = VkSemaphoreGetWin32HandleInfoKHR{semaphore: shared.reusable, handleType: ExternalSemaphoreType}
            try check(.vkd.vkGetSemaphoreWin32HandleKHR!(.device, ref reusable, ref result.reusable), "vkGetSemaphoreWin32HandleKHR")
        }
        else if #os == Swag.TargetOs.Linux
        {
            var fd: s32
            let memory = VkMemoryGetFdInfoKHR{memory: allocation.memory, handleType: ExternalMemoryType}
            try check(.vkd.vkGetMemoryFdKHR!(.device, ref memory, ref fd), "vkGetMemoryFdKHR")
            result.memory = cast(maybe *void, cast(u64, fd) + 1)
            let ready = VkSemaphoreGetFdInfoKHR{semaphore: shared.ready, handleType: ExternalSemaphoreType}
            try check(.vkd.vkGetSemaphoreFdKHR!(.device, ref ready, ref fd), "vkGetSemaphoreFdKHR")
            result.ready = cast(maybe *void, cast(u64, fd) + 1)
            let reusable = VkSemaphoreGetFdInfoKHR{semaphore: shared.reusable, handleType: ExternalSemaphoreType}
            try check(.vkd.vkGetSemaphoreFdKHR!(.device, ref reusable, ref fd), "vkGetSemaphoreFdKHR")
            result.reusable = cast(maybe *void, cast(u64, fd) + 1)
        }
        else
        {
            fail Swag.SystemError{"this platform cannot export Vulkan images"}
        }

        return result
    }

    // Transfers ownership of color zero between the Vulkan graphics queue and OpenGL.
    public mtd transferSharedTarget(shared: *VulkanSharedTarget, toOpenGl: bool) fail
    {
        try .flushUploads()
        let target   = try .target(shared.target)
        let queue    = ref .queues[0]
        let commands = try .beginCommands(queue)
        defer #fail .recycle(queue, commands, 0)

        with var barrier: VkImageMemoryBarrier2
        {
            .srcStageMask        = toOpenGl ? .VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT : .VK_PIPELINE_STAGE_2_NONE
            .srcAccessMask       = toOpenGl ? .VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT : .VK_ACCESS_2_NONE
            .dstStageMask        = toOpenGl ? .VK_PIPELINE_STAGE_2_NONE : .VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT
            .dstAccessMask       = toOpenGl ? .VK_ACCESS_2_NONE : .VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT
            .oldLayout           = toOpenGl ? .VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL : .VK_IMAGE_LAYOUT_GENERAL
            .newLayout           = toOpenGl ? .VK_IMAGE_LAYOUT_GENERAL : .VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
            .srcQueueFamilyIndex = toOpenGl ? queue.family : VK_QUEUE_FAMILY_EXTERNAL
            .dstQueueFamilyIndex = toOpenGl ? VK_QUEUE_FAMILY_EXTERNAL : queue.family
            .image               = target.colors[0].image
            .subresourceRange    = {aspectMask: .VK_IMAGE_ASPECT_COLOR_BIT, levelCount: 1, layerCount: 1}
        }

        let dependency = VkDependencyInfo{imageMemoryBarrierCount: 1, pImageMemoryBarriers: ref barrier}
        .vkd.vkCmdPipelineBarrier2(commands, ref dependency)
        let value = try .submitCommands(0, [commands], [], waitBinary: toOpenGl ? cast(VkSemaphore, 0) : shared.reusable, signalBinary: toOpenGl ? shared.ready : cast(VkSemaphore, 0))
        shared.ticket = {value: value}
    }
}
