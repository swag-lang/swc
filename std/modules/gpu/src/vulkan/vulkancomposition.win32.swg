#global if #os == Swag.TargetOs.Windows
#global internal

using Core, Vulkan, Win32

private const CompositionMemoryType = VkExternalMemoryHandleTypeFlagBits.VK_EXTERNAL_MEMORY_HANDLE_TYPE_D3D11_TEXTURE_BIT
private const CompositionFenceType  = VkExternalSemaphoreHandleTypeFlagBits.VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_D3D12_FENCE_BIT

private func compositionImageInfo(width, height: u32)->VkImageCreateInfo
{
    return {imageType: .VK_IMAGE_TYPE_2D, format: .VK_FORMAT_B8G8R8A8_UNORM, extent: {width, height, 1},
            mipLevels: 1, arrayLayers: 1, samples: .VK_SAMPLE_COUNT_1_BIT, tiling: .VK_IMAGE_TILING_OPTIMAL,
            usage: .VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | .VK_IMAGE_USAGE_SAMPLED_BIT,
            sharingMode: .VK_SHARING_MODE_EXCLUSIVE, initialLayout: .VK_IMAGE_LAYOUT_UNDEFINED}
}

// Creates the D3D11 side of the composition on a worker while the caller creates the Vulkan device.
//
// Nothing else uses the D3D11 device before `finish` hands it to the owner thread.
#[Swag.NoCopy]
struct WindowsCompositionOpening
{
    storage: CompositionStorageDevice
    failure: Swag.Error
    work:    Swag.Work
}

impl WindowsCompositionOpening
{
    // The worker writes the other fields, so it ends before they are dropped.
    mtd opDrop()
    {
        .work.wait()
    }

    mtd start(luid: LUID)
    {
        .work.submit(func|opening = me, luid|()
        {
            catch
            {
                opening.storage = try CompositionStorageDevice.create(luid)
            }
                     as error
            {
                opening.failure.capture(error)
            }
        })
    }

    // Waits for the worker, then returns what it created or fails with its error.
    mtd finish()->CompositionStorageDevice fail
    {
        .work.wait()
        try .failure.raise()
        return #move .storage
    }
}

impl VulkanDevice
{
    // Returns the adapter that Direct3D must open to share images with the selected device.
    mtd compositionLuid()->LUID
    {
        let adapter = .compositionAdapterId(.physical)
        var result: #returntype
        Memory.copy(ref result, adapter.deviceLUID.buffer, #sizeof(LUID))
        return result
    }

    mtd compositionAdapterId(physical: VkPhysicalDevice)->VkPhysicalDeviceIDProperties
    {
        var result: VkPhysicalDeviceIDProperties
        var info = VkPhysicalDeviceProperties2{pNext: ref result}
        .vki.vkGetPhysicalDeviceProperties2(physical, ref info)
        return result
    }

    mtd windowsCompositionRequirement(physical: VkPhysicalDevice, extensions: Array!{VkExtensionProperties})->string
    {
        if not hasExtension(extensions, VK_KHR_EXTERNAL_MEMORY_WIN32_EXTENSION_NAME)
        {
            return VK_KHR_EXTERNAL_MEMORY_WIN32_EXTENSION_NAME
        }

        if not hasExtension(extensions, VK_KHR_EXTERNAL_SEMAPHORE_WIN32_EXTENSION_NAME)
        {
            return VK_KHR_EXTERNAL_SEMAPHORE_WIN32_EXTENSION_NAME
        }

        // D3D11 creates textures on the adapter's primary node.
        let id = .compositionAdapterId(physical)
        if not id.deviceLUIDValid or id.deviceNodeMask != 1
        {
            return "a primary Vulkan device node with a DXGI adapter LUID for DirectComposition"
        }

        let image   = compositionImageInfo(1, 1)
        let memory  = VkPhysicalDeviceExternalImageFormatInfo{handleType: CompositionMemoryType}
        let request = VkPhysicalDeviceImageFormatInfo2{pNext: ref memory, format: image.format, type: image.imageType,
                                                       tiling: image.tiling, usage: image.usage, flags: image.flags}
        var external: VkExternalImageFormatProperties
        var properties = VkImageFormatProperties2{pNext: ref external}
        if .vki.vkGetPhysicalDeviceImageFormatProperties2(physical, ref request, ref properties) != .VK_SUCCESS or
           not (external.externalMemoryProperties.externalMemoryFeatures & .VK_EXTERNAL_MEMORY_FEATURE_IMPORTABLE_BIT) or
           not (external.externalMemoryProperties.compatibleHandleTypes & CompositionMemoryType)
        {
            return "importable BGRA8 D3D11 textures for DirectComposition"
        }

        let timeline = VkSemaphoreTypeCreateInfo{semaphoreType: .VK_SEMAPHORE_TYPE_TIMELINE}
        let fence    = VkPhysicalDeviceExternalSemaphoreInfo{pNext: ref timeline, handleType: CompositionFenceType}
        var fenceProperties: VkExternalSemaphoreProperties
        .vki.vkGetPhysicalDeviceExternalSemaphoreProperties(physical, ref fence, ref fenceProperties)
        if not (fenceProperties.externalSemaphoreFeatures & .VK_EXTERNAL_SEMAPHORE_FEATURE_IMPORTABLE_BIT) or
           not (fenceProperties.compatibleHandleTypes & CompositionFenceType)
        {
            return "an importable D3D11 timeline fence for DirectComposition"
        }

        return ""
    }

    // One imported fence is signaled with the actual graphics ticket of each presented frame.
    mtd openWindowsComposition(storage: #move CompositionStorageDevice) fail
    {
        let timeline = VkSemaphoreTypeCreateInfo{semaphoreType: .VK_SEMAPHORE_TYPE_TIMELINE}
        let create   = VkSemaphoreCreateInfo{pNext: ref timeline}
        var semaphore: VkSemaphore
        try check(.vkd.vkCreateSemaphore(.device, ref create, null, ref semaphore), "vkCreateSemaphore (DirectComposition fence)")
        defer #fail .vkd.vkDestroySemaphore(.device, semaphore, null)

        let import = VkImportSemaphoreWin32HandleInfoKHR{semaphore: semaphore, handleType: CompositionFenceType,
                                                         handle: cast #unconst(maybe *void, storage.fenceHandle)}
        try check(.vkd.vkImportSemaphoreWin32HandleKHR!(.device, ref import), "vkImportSemaphoreWin32HandleKHR (DirectComposition fence)")
        let state = Memory.new!{CompositionStorageDevice}()
        deref state             = #move storage
        .windowComposition      = state
        .windowCompositionFence = semaphore
    }

    // Releases the imported timeline after the Vulkan device has gone idle.
    mtd closeWindowsComposition()
    {
        if let storage = .windowComposition
        {
            .vkd.vkDestroySemaphore(.device, .windowCompositionFence, null)
            .windowCompositionFence = cast(VkSemaphore, 0)
            Memory.delete(storage)
            .windowComposition = null
        }
    }

    // Registers the imported D3D11 image as a color-only window texture.
    mtd importWindowsCompositionTexture(handle: HANDLE, width, height: u32)->TextureHandle fail
        where ends .textures
        where ends .freeTextures
    {
        var texture  = VulkanTexture{format: .Bgra8, dimension: .Texture2D, renderable: true, windowOwned: true, live: true}
        let external = VkExternalMemoryImageCreateInfo{handleTypes: CompositionMemoryType}
        var create   = compositionImageInfo(width, height)
        create.pNext = ref external
        try check(.vkd.vkCreateImage(.device, ref create, null, ref texture.image.image), "vkCreateImage (DirectComposition buffer)")
        defer #fail .destroyImage(ref texture.image)

        var requirements: VkMemoryRequirements
        .vkd.vkGetImageMemoryRequirements(.device, texture.image.image, ref requirements)
        var handleProperties: VkMemoryWin32HandlePropertiesKHR
        let native = cast #unconst(maybe *void, handle)
        try check(.vkd.vkGetMemoryWin32HandlePropertiesKHR!(.device, CompositionMemoryType, native, ref handleProperties),
                  "vkGetMemoryWin32HandlePropertiesKHR (DirectComposition buffer)")
        let typeBits   = requirements.memoryTypeBits & handleProperties.memoryTypeBits
        let memoryKind = try .memory.findType(typeBits, cast(VkMemoryPropertyFlags, 0), .VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)
        let dedicated  = VkMemoryDedicatedAllocateInfo{image: texture.image.image}
        let import     = VkImportMemoryWin32HandleInfoKHR{pNext: ref dedicated, handleType: CompositionMemoryType, handle: native}
        let info       = VkMemoryAllocateInfo{pNext: ref import, allocationSize: requirements.size, memoryTypeIndex: memoryKind}
        try .memory.checkBudget(requirements.size)
        try check(.vkd.vkAllocateMemory(.device, ref info, null, ref texture.image.allocation.memory), "vkAllocateMemory (DirectComposition buffer)")
        texture.image.allocation.size = requirements.size
        .memory.accountAllocation(ref texture.image.allocation, memoryKind)
        .memory.accountRange(ref texture.image.allocation)
        try check(.vkd.vkBindImageMemory(.device, texture.image.image, texture.image.allocation.memory, 0), "vkBindImageMemory (DirectComposition buffer)")

        texture.image.describe(create, .VK_IMAGE_ASPECT_COLOR_BIT)
        texture.image.presentExternal = true
        texture.passViews.add(try .createView(texture.image, .VK_IMAGE_VIEW_TYPE_2D, 0, 1, 0, 1))
        defer #fail .vkd.vkDestroyImageView(.device, texture.passViews[0], null)
        let id = try allocate(ref .textures, ref .freeTextures)
        texture.handleId = id
        .textures[resourceSlot(id) - 1] = #move texture
        return {id}
    }

    // Keep the imported resource alive through its submitted graphics work.
    mtd retireWindowsCompositionTexture(handle: TextureHandle)
    {
        let texture = catch .texture(handle)
        {
            return
        }
        Swag.assert(texture.windowOwned and texture.image.presentExternal)
        texture.windowOwned = false
        let device: IDevice = me
        device.destroyTexture(handle)
    }
}

private func validateVulkanWindow(window: HWND) fail
{
    if not window
    {
        fail Errors.BadParameterError{"Vulkan presentation needs a live Win32 window"}
    }
}

public impl VulkanDevice
{
    // Reports which adapters support presenting to this window before opening a logical device.
    // An empty `presentationRequirement` on a checked adapter means it meets the startup checks.
    func adaptersForWindow(window: HWND, requiredQueues: VulkanQueueRequirements = .None,
                          requiredCoreFeatures: VulkanCoreRequirements = .None)->Array!{VulkanAdapter} fail
        => try adaptersForWindow(window, options: {requiredQueues: requiredQueues, requiredCoreFeatures: requiredCoreFeatures})

    // Checks every adapter against the window, hardware, queue and core requirements in `options`.
    // Use the same options with [[Gpu.VulkanDevice.openForWindow]].
    func adaptersForWindow(window: HWND, options: VulkanDeviceOptions)->Array!{VulkanAdapter} fail
    {
        try validateVulkanWindow(window)
        return try inspectAdapters(options, cast(maybe *const void, window))
    }

    // Opens the shared device for a Win32 composition window.
    func openForWindow(window: HWND, options: VulkanDeviceOptions = {}, services: maybe WindowDeviceServicesFactory = null)->*VulkanDevice fail
    {
        try validateVulkanWindow(window)
        let stores = services ? try services(options) : WindowDeviceServices{}
        return try openWithPresentation(options,
                                        stores.shaders,
                                        stores.directory,
                                        stores.profile,
                                        pipelineStore: stores.pipelines,
                                        presentation: cast(maybe *const void, window))
    }
}
