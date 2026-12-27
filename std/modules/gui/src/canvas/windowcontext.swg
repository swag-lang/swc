#global internal
#global namespace Canvas

using Core, Core.Math, Gpu

struct WindowContextOptions
{
    software:   bool
    validation: bool
    live:       bool
}

private struct SharedSlot
{
    shared:   VulkanSharedTarget
    texture:  Pixel.Texture
    returned: bool     // Whether OpenGL had the image, so that Vulkan takes it back.
}

// Connects the canvas target to the window's painter, using the application device when available.
#[Swag.NoCopy]
struct WindowContext
{
    drawing:     Gpu.Canvas.Context
    liveMessage: String

    device:             maybe IDevice
    applicationDevice:  maybe *VulkanDevice
    sampled:            Pixel.Texture
    targetInShaderRead: bool
    vulkan:             maybe *VulkanDevice
    cpu:                maybe *CpuDevice
    slots:              [3] SharedSlot
    slot:               u32
    shown:              u32
    isCopied:           bool
    target:             TargetHandle
    current:            TargetHandle
    copy:               Pixel.Texture
    renderer:           maybe Pixel.IRenderer
    width:              u32
    height:             u32
    live:               maybe *LiveShaders
    edited:             Array!{*LiveShader}
}

impl WindowContext
{
    mtd open(options: WindowContextOptions, applicationDevice: maybe *VulkanDevice = null) fail
        where .device keeps applicationDevice
        where .applicationDevice keeps applicationDevice
    {
        Swag.assert(.device == null, "the canvas is already open")
        defer #fail .close()
        if applicationDevice and not options.software
        {
            .applicationDevice = applicationDevice
            .device = applicationDevice
        }
        else if not options.software
        {
            catch
            {
                let opened = try VulkanDevice.open({validation: options.validation, shaderFallbacks: false}, openCanvasPipelineStore())
                .vulkan = opened
                .device = opened
            }
        }

        if .device == null
        {
            let opened = try CpuDevice.open()
            .cpu    = opened
            .device = opened
        }

        .live = options.live ? LiveShaders.openForScript() : null
        var observe: maybe func||(*const Swag.ShaderCode)
        if let live = .live
        {
            let watcher: *LiveShaders = live
            observe = func|watcher|(shader: *const Swag.ShaderCode) { watcher.use(shader) }
        }

        try .drawing.open(.device, observe)
    }

    // Releases Canvas resources and any device it opened. The painter's renderer must still live.
    mtd close()
    {
        if let live = .live
        {
            LiveShaders.close(live)
        }

        if let renderer = .renderer
        {
            if .shown
            {
                catch renderer.releaseExternalImage(.slots[.shown - 1].texture)
            }

            for ref slot in .slots
            {
                renderer.removeTexture(ref slot.texture)
            }

            renderer.removeTexture(ref .copy)
            renderer.removeTexture(ref .sampled)
        }

        .drawing.close()
        if let device = .device
        {
            device.destroyTarget(.target)
        }

        if let vulkan = .vulkan
        {
            for ref slot in .slots
            {
                vulkan.destroySharedTarget(ref slot.shared)
            }

            VulkanDevice.close(vulkan)
        }

        if let cpu = .cpu
        {
            CpuDevice.close(cpu)
        }

        for shader in .edited
        {
            Memory.delete(shader)
        }

        deref me = {}
    }

    mtd begin(renderer: Pixel.IRenderer, width, height: u32, frame: Gpu.Canvas.Frame) fail
        where me keeps renderer
    {
        .takeLive()
        .renderer = renderer
        .width    = Math.max(width, 1)
        .height   = Math.max(height, 1)
        .slot     = 0
        if .applicationDevice
        {
            try .beginSampled()
            try .drawing.begin(.current, frame, fromShaderRead: .targetInShaderRead, toShaderRead: true)
            return
        }

        if .vulkan and not .isCopied and renderer.needsNativeWindow()
        {
            catch .beginShared()
            {
                .isCopied = true
                .slot     = 0
            }
        }

        if not .slot
        {
            try .beginCopied()
        }

        try .drawing.begin(.current, frame)
    }

    mtd present()->Pixel.Texture fail
    {
        let device = unwrap .device
        let lists: [1] *const CommandList = [.drawing.finish()]
        discard try device.submit({lists: lists})
        if .applicationDevice
        {
            .targetInShaderRead = true
            return .sampled
        }

        if .slot
        {
            return try .presentShared()
        }

        var texels = try device.readTargetTexels(.target)
        var image  = Pixel.Image.describe(cast(s32, texels.width), cast(s32, texels.height), .RGBA8)
        image.pixels = #move texels.bytes
        let renderer = unwrap .renderer
        renderer.removeTexture(ref .copy)
        .copy = renderer.addImage(image)
        return .copy
    }
}

private impl WindowContext
{
    mtd takeLive()
    {
        var made: Array!{*LiveShader}
        if not .live or not .live.take(ref made, ref .liveMessage)
        {
            return
        }

        var changed:      Array!{*LiveShader}
        var replacements: Array!{Gpu.Canvas.ShaderReplacement}
        for shader in made
        {
            let source   = unwrap shader.host
            var previous = source
            for known in .edited where known.host == source
            {
                previous = ref known.code
                break
            }

            if Slice.equals(previous.words, shader.code.words)
            {
                Memory.delete(shader)
                continue
            }

            changed.add(shader)
            replacements.add({source, ref shader.code})
        }

        if not replacements.isEmpty()
        {
            catch .drawing.replaceShaders(replacements.toSlice()) as error
            {
                for shader in changed
                {
                    Memory.delete(shader)
                }

                .liveMessage = Errors.message(error)
                Console.println(.liveMessage)
                return
            }
        }

        for shader in changed
        {
            var replaced = false
            for old, index in .edited where old.host == shader.host
            {
                Memory.delete(old)
                .edited[index] = shader
                replaced       = true
                break
            }

            if not replaced
            {
                .edited.add(shader)
            }
        }

        if not .liveMessage.isEmpty()
        {
            Console.println(.liveMessage)
        }
        else if not changed.isEmpty()
        {
            Console.println(Format.toString("canvas: % new shader%", changed.count, changed.count == 1 ? "" : "s"))
        }
    }

    // Takes the next shared image, that neither the window nor the painter still reads.
    mtd beginShared() fail
    {
        let vulkan = unwrap .vulkan
        let device = unwrap .device
        let next   = .shown % .slots.count
        let slot   = ref .slots[next]
        var desc: TargetDesc
        if slot.shared.target.isValid()
        {
            try device.wait(slot.shared.ticket)
            desc = try device.targetDesc(slot.shared.target)
        }

        if desc.width != .width or desc.height != .height
        {
            .renderer!.removeTexture(ref slot.texture)
            vulkan.destroySharedTarget(ref slot.shared)
            slot.returned = false
            slot.shared   = try vulkan.createSharedTarget(.width, .height)

            // The window takes the image before anything is drawn in it: a window that another graphics device
            // draws refuses it, and the canvas then copies. The import takes the handles, even when it fails.
            let image = try vulkan.exportSharedTarget(ref slot.shared)
            #static if #os == Swag.TargetOs.Windows
            {
                const HandleType = Pixel.ExternalImageHandleType.Win32Opaque
            }
            else
            {
                const HandleType = Pixel.ExternalImageHandleType.OpaqueFileDescriptor
            }

            slot.texture = try .renderer.importExternalImage({handleType: HandleType,
                                                              memoryHandle: image.memory, readyHandle: image.ready, reusableHandle: image.reusable,
                                                              memorySize: image.memorySize, deviceUuid: image.deviceUuid, driverUuid: image.driverUuid,
                                                              width: cast(s32, image.width), height: cast(s32, image.height)})
        }
        else if slot.returned
        {
            try vulkan.transferSharedTarget(ref slot.shared, toOpenGl: false)
        }

        .slot    = cast(u32, next + 1)
        .current = slot.shared.target
    }

    // Gives the drawn image to the window, which returns the one it showed.
    mtd presentShared()->Pixel.Texture fail
    {
        let renderer = unwrap .renderer
        let slot     = ref .slots[.slot - 1]
        try .vulkan!.transferSharedTarget(ref slot.shared, toOpenGl: true)
        try renderer.acquireExternalImage(slot.texture, hold: true)
        slot.returned = true
        if .shown
        {
            try renderer.releaseExternalImage(.slots[.shown - 1].texture)
        }

        .shown = .slot
        return slot.texture
    }

    mtd beginSampled() fail
    {
        let device = unwrap .device
        let desc   = .target.isValid() ? try device.targetDesc(.target) : TargetDesc{}
        if desc.width != .width or desc.height != .height
        {
            let renderer = unwrap .renderer
            let gpu      = try cast(*Pixel.RenderGpu, renderer)
            let target   = try device.createTarget({width: .width, height: .height, sampled: true})
            defer #fail device.destroyTarget(target)

            // Canvas stages use bottom-left coordinates, so the painter reverses the sampled rows.
            let sampled = try gpu.borrowTargetColor(target, bottomUp: true)
            renderer.removeTexture(ref .sampled)
            device.destroyTarget(.target)
            .target  = target
            .sampled = sampled
            .targetInShaderRead = false
        }

        .current = .target
    }

    mtd beginCopied() fail
    {
        let device = unwrap .device
        let desc   = .target.isValid() ? try device.targetDesc(.target) : TargetDesc{}
        if desc.width != .width or desc.height != .height
        {
            device.destroyTarget(.target)
            .target = {}
            .target = try device.createTarget({width: .width, height: .height})
        }

        .current = .target
    }
}
