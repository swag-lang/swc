#global if #os == Swag.TargetOs.Linux
#global internal

using Core, Vulkan

impl VulkanDevice
{
    // Serializes presentation with the engine and streaming submissions which use the queue.
    mtd queuePresent(info: VkPresentInfoKHR)->VkResult
    {
        Sync.scopedLock(ref .submitLock)
        return .vkd.vkQueuePresentKHR!(.queues[0].queue, ref info)
    }

    mtd waitPresentQueue() fail
    {
        Sync.scopedLock(ref .submitLock)
        try check(.vkd.vkQueueWaitIdle(.queues[0].queue), "vkQueueWaitIdle (window present)")
    }

    // Consume an acquire semaphore if the owner abandoned the acquired image. This must also work
    // after an unrelated upload failure, so it does not depend on the stream submission state.
    mtd consumePresentAcquire(semaphore: VkSemaphore) fail
    {
        let wait = VkSemaphoreSubmitInfo{semaphore: semaphore, stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT}
        let info = VkSubmitInfo2{waitSemaphoreInfoCount: 1, pWaitSemaphoreInfos: ref wait}
        Sync.scopedLock(ref .submitLock)
        try check(.vkd.vkQueueSubmit2(.queues[0].queue, 1, ref info, cast(VkFence, 0)), "vkQueueSubmit2 (cancel window frame)")
    }

    // Registers an image owned by the swapchain as a renderable texture. Only the view is owned.
    mtd registerPresentTexture(image: VkImage, extent: VkExtent2D, format: TextureFormat)->TextureHandle fail
        where ends .textures
        where ends .freeTextures
    {
        let info = VkImageCreateInfo{format: vulkanFormat(format), extent: {extent.width, extent.height, 1},
                                     mipLevels: 1, arrayLayers: 1, samples: .VK_SAMPLE_COUNT_1_BIT,
                                     usage: .VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT}
        var texture = VulkanTexture{format: format, dimension: .Texture2D, renderable: true, windowOwned: true, live: true}
        texture.image.image = image
        texture.image.describe(info, .VK_IMAGE_ASPECT_COLOR_BIT)
        texture.passViews.add(try .createView(texture.image, .VK_IMAGE_VIEW_TYPE_2D, 0, 1, 0, 1))
        defer #fail .vkd.vkDestroyImageView(.device, texture.passViews[0], null)
        let id = try allocate(ref .textures, ref .freeTextures)
        texture.handleId = id
        .textures[resourceSlot(id) - 1] = #move texture
        return {id}
    }

    mtd releasePresentTexture(handle: TextureHandle)
        where ends .textures
        where ends .freeTextures
    {
        let texture = catch .texture(handle)
        {
            return
        }
        Swag.assert(texture.windowOwned)
        .vkd.vkDestroyImageView(.device, texture.passViews[0], null)
        deref texture = {}
        .freeTextures.add(resourceSlot(handle.id))
    }
}

private func validateVulkanWindow(drawable: Env.XcbDrawable) fail
{
    if not drawable.connection or not drawable.visual or not drawable.window
    {
        fail Errors.BadParameterError{"Vulkan presentation needs a live XCB drawable"}
    }
}

public impl VulkanDevice
{
    // Reports which adapters support presenting to this window before opening a logical device.
    // An empty `presentationRequirement` on a checked adapter means it meets the startup checks.
    func adaptersForWindow(drawable: Env.XcbDrawable, requiredQueues: VulkanQueueRequirements = .None,
                          requiredCoreFeatures: VulkanCoreRequirements = .None)->Array!{VulkanAdapter} fail
        => try adaptersForWindow(drawable, options: {requiredQueues: requiredQueues, requiredCoreFeatures: requiredCoreFeatures})

    // Checks every adapter against the window, hardware, queue and core requirements in `options`.
    // Use the same options with [[Gpu.VulkanDevice.openForWindow]].
    func adaptersForWindow(drawable: Env.XcbDrawable, options: VulkanDeviceOptions)->Array!{VulkanAdapter} fail
    {
        try validateVulkanWindow(drawable)
        return try inspectAdapters(options, ref drawable)
    }

    // Opens a Vulkan device for an XCB window. The device does not keep the drawable.
    func openForWindow(drawable: Env.XcbDrawable, options: VulkanDeviceOptions = {}, services: maybe WindowDeviceServicesFactory = null)->*VulkanDevice fail
    {
        try validateVulkanWindow(drawable)
        let stores = services ? try services(options) : WindowDeviceServices{}
        return try openWithPresentation(options, stores.shaders, stores.directory, stores.profile, pipelineStore: stores.pipelines, presentation: ref drawable)
    }
}
