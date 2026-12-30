#global if #os == Swag.TargetOs.Linux
#global public

using Core, Vulkan

private struct WindowImage
{
    texture: TextureHandle
    ready:   VkSemaphore     // Reusable after the next acquisition of this same image.
}

private struct WindowAcquisition
{
    ready:  VkSemaphore
    ticket: u64     // Submitting the wait consumes this slot's semaphore.
}

// Presents draw commands on a borrowed XCB window through the application's Vulkan device.
//
// Use the graphics queue and call on the device's owning thread. Close the output before closing
// the window or the device. Opening the device for the first drawable also selects a present
// queue. Each additional drawable must support presentation on that queue.
#[Swag.NoCopy,
  Swag.Opaque]
struct VulkanWindow
{
    gpu:            maybe *VulkanDevice
    surface:        VkSurfaceKHR
    chain:          VkSwapchainKHR
    images:         Array!{WindowImage}
    acquireSlots:   [2] WindowAcquisition
    acquireSlot:    u32
    acquired:       u32     // Image index plus one, zero between frames.
    extent:         VkExtent2D
    format:         TextureFormat
    clientWidth, clientHeight: u32
    resize:         bool
    needQueueDrain: bool
    transparent:    bool
    pendingFences:  Array!{VkFence}
    freeFences:     Array!{VkFence}
}

impl VulkanWindow
{
    // Prepares a window output. The swapchain is created after the window has a nonzero size.
    mtd open(gpu: *VulkanDevice, drawable: Env.XcbDrawable, transparent = false) fail
        where .gpu keeps gpu
    {
        if .gpu or not drawable.connection or not drawable.window
        {
            fail Errors.BadParameterError{"a new Vulkan window output needs a live XCB drawable"}
        }

        if not gpu.windowPresentation
        {
            fail Errors.BadParameterError{"a Vulkan window output needs a device opened for presentation"}
        }

        .gpu         = gpu
        .transparent = transparent
        .resize      = true
        defer #fail .close()

        let info = VkXcbSurfaceCreateInfoKHR{connection: drawable.connection, window: drawable.window}
        try check(gpu.vki.vkCreateXcbSurfaceKHR!(gpu.instance, ref info, null, ref .surface), "vkCreateXcbSurfaceKHR")

        var supported: VkBool32
        try check(gpu.vki.vkGetPhysicalDeviceSurfaceSupportKHR!(gpu.physical, gpu.queues[0].family, .surface, ref supported),
                  "vkGetPhysicalDeviceSurfaceSupportKHR")
        if not supported
        {
            fail Swag.SystemError{"the Vulkan graphics queue cannot present to this XCB window"}
        }

        let create = VkSemaphoreCreateInfo{}
        for ref slot in .acquireSlots
        {
            try check(gpu.vkd.vkCreateSemaphore(gpu.device, ref create, null, ref slot.ready), "vkCreateSemaphore (window acquire)")
        }
    }

    // Acquires a frame without blocking and adds its first transition to `list`.
    //
    // A window with no image available yet returns an empty frame. The host can retry on its
    // next paint. A nonempty frame starts in ColorTarget and must be presented or cancelled.
    mtd beginFrame(list: *CommandList, width, height: u32)->WindowFrame fail
    {
        let gpu = .gpu
        if not gpu or .acquired
        {
            fail Errors.BadParameterError{"acquiring a window frame needs an open output with no acquired image"}
        }

        if not width or not height
        {
            return {}
        }

        if .resize or width != .clientWidth or height != .clientHeight
        {
            if not try .rebuild(width, height)
            {
                return {}
            }
        }

        let slot = ref .acquireSlots[.acquireSlot]
        if not try gpu.waitQueueFor(0, slot.ticket, 0)
        {
            return {}
        }

        var index: u32
        let status = gpu.vkd.vkAcquireNextImageKHR!(gpu.device, .chain, 0, slot.ready, cast(VkFence, 0), ref index)
        switch status
        {
        case .VK_TIMEOUT, .VK_NOT_READY:
            return {}

        case .VK_ERROR_OUT_OF_DATE_KHR:
            .resize = true
            return {}

        case .VK_SUBOPTIMAL_KHR:
            .resize = true

        default:
            try check(status, "vkAcquireNextImageKHR")
        }

        .acquired = index + 1
        let image    = .images[index]
        let previous = (try gpu.texture(image.texture)).image.states[0]
        list.barrier(Barrier.ofTexture(image.texture, previous, .ColorTarget))
        return {color: {texture: image.texture}, width: .extent.width, height: .extent.height, format: .format}
    }

    // Submits the frame on the graphics queue and presents it. The list ends with the frame
    // texture in ColorTarget. If submission fails, cancel the frame before the next acquire.
    mtd present(list: *CommandList, waits: [..] const SubmitTicket = [])->SubmitTicket fail
    {
        if not .gpu or not .acquired
        {
            fail Errors.BadParameterError{"presenting a window needs an acquired frame"}
        }

        let gpu: *VulkanDevice = .gpu
        try gpu.checkWaits(waits)
        let index              = .acquired - 1
        let image              = .images[index]
        let fence              = try .presentFence()
        var fenceSubmitted     = false
        defer
        {
            if fence and not fenceSubmitted
            {
                gpu.vkd.vkDestroyFence(gpu.device, fence, null)
            }
        }

        list.barrier(Barrier.ofTexture(image.texture, .ColorTarget, .Present))
        let slot   = ref .acquireSlots[.acquireSlot]
        let ticket = try gpu.submitForPresentation({lists: [list], waits: waits}, slot.ready, image.ready)
        slot.ticket  = ticket.value
        .acquired    = 0
        .acquireSlot = (.acquireSlot + 1) % cast(u32, .acquireSlots.count)

        let fenceInfo = VkSwapchainPresentFenceInfoEXT{swapchainCount: 1, pFences: ref fence}
        let info      = VkPresentInfoKHR{pNext: fence ? ref fenceInfo : null,
                                         waitSemaphoreCount: 1, pWaitSemaphores: ref image.ready,
                                         swapchainCount: 1, pSwapchains: ref .chain, pImageIndices: ref index}
        let status = gpu.queuePresent(info)
        fenceSubmitted = fence and
                         (status == .VK_SUCCESS or
                          status == .VK_SUBOPTIMAL_KHR or
                          status == .VK_ERROR_OUT_OF_DATE_KHR or
                          status == .VK_ERROR_SURFACE_LOST_KHR)
        if fenceSubmitted
        {
            .pendingFences.add(fence)
        }
        else
        {
            .needQueueDrain = true
        }

        switch status
        {
        case .VK_SUCCESS:
            break

        case .VK_SUBOPTIMAL_KHR, .VK_ERROR_OUT_OF_DATE_KHR:
            .resize = true

        default:
            .resize = true
            try check(status, "vkQueuePresentKHR")
        }

        return ticket
    }

    // Release an acquired image without submitting the application's draw list.
    //
    // This consumes the acquire semaphore and retires the swapchain. The next frame rebuilds it.
    mtd cancelFrame() fail
    {
        if not .acquired
        {
            return
        }

        let gpu  = unwrap .gpu
        let slot = ref .acquireSlots[.acquireSlot]
        try gpu.consumePresentAcquire(slot.ready)
        .needQueueDrain = true
        .acquired       = 0
        .resize         = true
        try .waitPresented()
        .releaseImages()
    }

    // Releases acquired images, swapchain, and surface before the caller destroys the window.
    mtd close()
    {
        let gpu = .gpu
        if not gpu
        {
            return
        }

        catch .cancelFrame()
        catch .waitPresented()
        .releaseImages()
        for fence in .pendingFences
        {
            gpu.vkd.vkDestroyFence(gpu.device, fence, null)
        }

        for fence in .freeFences
        {
            gpu.vkd.vkDestroyFence(gpu.device, fence, null)
        }

        for ref slot in .acquireSlots
        {
            gpu.vkd.vkDestroySemaphore(gpu.device, slot.ready, null)
            deref slot = {}
        }

        if .surface
        {
            gpu.vki.vkDestroySurfaceKHR!(gpu.instance, .surface, null)
        }

        .pendingFences.clear()
        .freeFences.clear()
        .surface        = cast(VkSurfaceKHR, 0)
        .acquired       = 0
        .acquireSlot    = 0
        .needQueueDrain = false
        .gpu            = null
    }

    mtd opDrop()->void => .close()
}

private impl VulkanWindow
{
    mtd presentFence()->VkFence fail
    {
        let gpu = unwrap .gpu
        if not gpu.windowPresentFences
        {
            return cast(VkFence, 0)
        }

        if .freeFences.count
        {
            return .freeFences.popBack()
        }

        // Reclaim previously completed present operations without waiting on the UI thread.
        var index = 0_u64
        while index < .pendingFences.count
        {
            let fence  = .pendingFences[index]
            let status = gpu.vkd.vkGetFenceStatus(gpu.device, fence)
            try check(status, "vkGetFenceStatus (window present)")
            if status == .VK_SUCCESS
            {
                try check(gpu.vkd.vkResetFences(gpu.device, 1, ref fence), "vkResetFences (window present)")
                .pendingFences.removeAt(index)
                return fence
            }

            index += 1
        }

        let create = VkFenceCreateInfo{}
        var result: VkFence
        try check(gpu.vkd.vkCreateFence(gpu.device, ref create, null, ref result), "vkCreateFence (window present)")
        return result
    }

    mtd waitPresented() fail
    {
        let gpu = unwrap .gpu
        if not .chain
        {
            return
        }

        // With present fences, unrelated work on the shared graphics queue can stay in flight.
        if .needQueueDrain
        {
            try gpu.waitPresentQueue()
            .needQueueDrain = false
        }
        else
        {
            for slot in .acquireSlots
            {
                try gpu.waitQueue(0, slot.ticket)
            }
        }

        if .pendingFences.count
        {
            try check(gpu.vkd.vkWaitForFences(gpu.device,
                                              cast(u32, .pendingFences.count),
                                              .pendingFences.buffer,
                                              VK_TRUE,
                                              Swag.U64.Max),
                      "vkWaitForFences (window present)")
            try check(gpu.vkd.vkResetFences(gpu.device, cast(u32, .pendingFences.count), .pendingFences.buffer),
                      "vkResetFences (window present)")
            .freeFences.add(.pendingFences.toSlice())
            .pendingFences.clear()
        }
    }

    mtd releaseImages()
    {
        let gpu = unwrap .gpu
        for image in .images
        {
            gpu.releasePresentTexture(image.texture)
            gpu.vkd.vkDestroySemaphore(gpu.device, image.ready, null)
        }

        .images.clear()
        if .chain
        {
            gpu.vkd.vkDestroySwapchainKHR!(gpu.device, .chain, null)
            .chain = cast(VkSwapchainKHR, 0)
        }
    }

    mtd rebuild(width, height: u32)->bool fail
    {
        let gpu = unwrap .gpu
        var caps: VkSurfaceCapabilitiesKHR
        try check(gpu.vki.vkGetPhysicalDeviceSurfaceCapabilitiesKHR!(gpu.physical, .surface, ref caps),
                  "vkGetPhysicalDeviceSurfaceCapabilitiesKHR")
        let extent = caps.currentExtent.width == Swag.U32.Max ?
                     VkExtent2D{Math.clamp(width, caps.minImageExtent.width, caps.maxImageExtent.width),
                                Math.clamp(height, caps.minImageExtent.height, caps.maxImageExtent.height)} :
                     caps.currentExtent
        if not extent.width or not extent.height
        {
            return false
        }

        if not (caps.supportedUsageFlags & .VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT)
        {
            fail Swag.SystemError{"the XCB swapchain needs color attachment images"}
        }

        let physical = gpu.physical
        let surface  = .surface
        let query    = gpu.vki.vkGetPhysicalDeviceSurfaceFormatsKHR
        let formats  = try enumerate!{VkSurfaceFormatKHR}(func|query, physical, surface|(count: *u32, formats: maybe [*] VkSurfaceFormatKHR)->VkResult
        {
            return query!(physical, surface, count, formats)
        })

        var format = VkFormat.VK_FORMAT_UNDEFINED
        for item in formats where item.colorSpace == .VK_COLOR_SPACE_SRGB_NONLINEAR_KHR
        {
            if item.format == .VK_FORMAT_B8G8R8A8_UNORM or item.format == .VK_FORMAT_R8G8B8A8_UNORM
            {
                format = item.format
                break
            }
        }

        if format == .VK_FORMAT_UNDEFINED
        {
            fail Swag.SystemError{"the XCB window needs a BGRA8 or RGBA8 UNORM surface format"}
        }

        var alpha = VkCompositeAlphaFlagBitsKHR.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR
        if .transparent and (caps.supportedCompositeAlpha & .VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR)
        {
            alpha = .VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR
        }
        else if (.transparent or not (caps.supportedCompositeAlpha & alpha)) and
                (caps.supportedCompositeAlpha & .VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR)
        {
            alpha = .VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR
        }

        if not (caps.supportedCompositeAlpha & alpha)
        {
            fail Swag.SystemError{"the XCB surface has no compatible composite alpha mode"}
        }

        try .waitPresented()
        .releaseImages()
        let count = caps.maxImageCount ? Math.min(caps.minImageCount + 1, caps.maxImageCount) : caps.minImageCount + 1
        let info  = VkSwapchainCreateInfoKHR{surface: surface, minImageCount: count, imageFormat: format,
                                             imageColorSpace: .VK_COLOR_SPACE_SRGB_NONLINEAR_KHR, imageExtent: extent,
                                             imageArrayLayers: 1, imageUsage: .VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT,
                                             imageSharingMode: .VK_SHARING_MODE_EXCLUSIVE, preTransform: caps.currentTransform,
                                             compositeAlpha: alpha, presentMode: .VK_PRESENT_MODE_FIFO_KHR, clipped: VK_TRUE}
        try check(gpu.vkd.vkCreateSwapchainKHR!(gpu.device, ref info, null, ref .chain), "vkCreateSwapchainKHR")
        defer #fail .releaseImages()

        let native = gpu.device
        let chain  = .chain
        let list   = gpu.vkd.vkGetSwapchainImagesKHR
        let images = try enumerate!{VkImage}(func|list, native, chain|(count: *u32, images: maybe [*] VkImage)->VkResult
        {
            return list!(native, chain, count, images)
        })

        .format = format == .VK_FORMAT_B8G8R8A8_UNORM ? .Bgra8 : .Rgba8
        let semaphore = VkSemaphoreCreateInfo{}
        for image in images
        {
            .images.add({texture: try gpu.registerPresentTexture(image, extent, .format)})
            try check(gpu.vkd.vkCreateSemaphore(gpu.device, ref semaphore, null, ref .images.backPtr().ready),
                      "vkCreateSemaphore (window image)")
        }

        .extent       = extent
        .clientWidth  = width
        .clientHeight = height
        .resize       = false
        return true
    }
}
