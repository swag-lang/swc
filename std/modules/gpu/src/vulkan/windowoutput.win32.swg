#global if #os == Swag.TargetOs.Windows
#global public

using Core, Vulkan, Win32

private const WindowBufferCount = 3

private struct CompositionWindowImage
{
    storage:  CompositionStorageBuffer
    texture:  TextureHandle
    graphics: SubmitTicket
}

// Presents a Vulkan color image through an app-owned D3D11 composition swapchain buffer.
//
// Open the application device for the first native window. Use the same device and graphics
// queue for each window. Close the output before closing the HWND or the device, on the owning
// thread.
#[Swag.NoCopy,
  Swag.Opaque]
struct VulkanWindow
{
    gpu:           maybe *VulkanDevice
    native:        CompositionStorageWindow
    images:        Array!{CompositionWindowImage}
    width, height: u32
    acquired:      u32     // Image index plus one, zero between frames.
    failed:        bool
}

impl VulkanWindow
{
    // Attaches premultiplied content to the Win32 window when transparency is requested.
    mtd open(gpu: *VulkanDevice, window: HWND, transparent = false) fail
        where .gpu keeps gpu
    {
        if .gpu or not window
        {
            fail Errors.BadParameterError{"a new Vulkan window output needs a live Win32 window"}
        }

        let storage = gpu.windowComposition
        if not storage
        {
            fail Errors.BadParameterError{"a Win32 output needs a Vulkan device opened for composition"}
        }

        var native = try CompositionStorageWindow.create(storage, window, transparent)
        .native = #move native
        .gpu    = gpu
    }

    // Acquires a compositable image without blocking and adds its first transition to `list`.
    //
    // An empty frame indicates no buffer is available or the window has zero extent. The output
    // borrows the graphics queue for the frame. The caller presents or cancels an acquired frame
    // before acquiring a new one.
    mtd beginFrame(list: *CommandList, width, height: u32)->WindowFrame fail
    {
        let gpu = .gpu
        if not gpu or .acquired
        {
            fail Errors.BadParameterError{"acquiring a window frame needs an open output with no acquired image"}
        }

        if .failed or try .native.isLost()
        {
            fail Swag.SystemError{"the DirectComposition output needs to be reopened"}
        }

        if not width or not height
        {
            return {}
        }

        if .width != width or .height != height
        {
            try .resize(width, height)
        }

        for image, index in .images
        {
            if not (try image.storage.isAvailable()) or
               not (try gpu.waitQueueFor(0, image.graphics.value, 0))
            {
                continue
            }

            let before = (try gpu.texture(image.texture)).image.states[0]
            list.barrier(Barrier.ofTexture(image.texture, before, .ColorTarget))
            .acquired = cast(u32, index + 1)
            return {color: {texture: image.texture}, width: .width, height: .height, format: .Bgra8}
        }

        return {}
    }

    // Submits the frame on the shared Vulkan graphics queue, then presents with a D3D11 GPU wait.
    mtd present(list: *CommandList, waits: [..] const SubmitTicket = [])->SubmitTicket fail
    {
        let gpu = .gpu
        if not gpu or not .acquired
        {
            fail Errors.BadParameterError{"presenting a window needs an acquired frame"}
        }

        try gpu.checkWaits(waits)
        defer #fail
        {
            .acquired = 0
            .failed   = true
        }

        let image = ref .images[.acquired - 1]
        list.barrier(Barrier.ofTexture(image.texture, .ColorTarget, .Present))
        let ticket = try gpu.submitForPresentation({lists: [list], waits: waits},
                                                   cast(VkSemaphore, 0),
                                                   gpu.windowCompositionFence,
                                                   presentTimeline: true)
        image.graphics = ticket
        .acquired      = 0
        try .native.present(ref image.storage, ticket.value)
        return ticket
    }

    // Cancels the frame before any window draw commands are submitted.
    mtd cancelFrame() fail
    {
        // Selecting an available DComp buffer does not consume an event or reserve native work.
        .acquired = 0
    }

    // Retires window resources and detaches the DirectComposition visual.
    mtd close()
    {
        if let gpu = .gpu
        {
            .retireImages(gpu, ref .images)
            .native.close()
            .acquired = 0
            .width    = 0
            .height   = 0
            .failed   = false
            .gpu      = null
        }
    }

    mtd opDrop()->void => .close()
}

private impl VulkanWindow
{
    mtd retireImages(gpu: *VulkanDevice, images: *Array!{CompositionWindowImage})
    {
        // Vulkan keeps its own reference to the imported memory until the queue retires. The
        // presentation manager separately retains buffers that it still presents or displays.
        for image in images
        {
            gpu.retireWindowsCompositionTexture(image.texture)
        }

        images.clear()
    }

    mtd resize(width, height: u32) fail
    {
        let gpu = unwrap .gpu
        var replacement: Array!{CompositionWindowImage}
        replacement.reserve(WindowBufferCount)
        defer #fail .retireImages(gpu, ref replacement)
        for _ in WindowBufferCount
        {
            var storage = try .native.createBuffer(width, height)
            let texture = try gpu.importWindowsCompositionTexture(storage.memoryHandle, width, height)
            replacement.add({storage: #move storage, texture: texture})
        }

        .retireImages(gpu, ref .images)
        .images = #move replacement
        .width  = width
        .height = height
    }
}
