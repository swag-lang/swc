#global internal
#global namespace Canvas

using Core, Core.Math, Gpu

struct WindowContextOptions
{
    software: bool
    live:     bool
}

// Connects the canvas target to the window's painter, using the application device when available.
#[Swag.NoCopy]
struct WindowContext
{
    drawing:     Gpu.Canvas.Context
    liveMessage: String

    device:             maybe IDevice
    #[Swag.View]
    applicationDevice:  maybe *VulkanDevice
    sampled:            Pixel.Texture
    targetInShaderRead: bool
    #[Swag.View]
    cpu:                maybe *CpuDevice
    target:             TargetHandle
    softwareTexture:    Pixel.Texture
    renderer:           maybe Pixel.IRenderer
    width:              u32
    height:             u32
    #[Swag.View]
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
        if options.software
        {
            let opened = try CpuDevice.open()
            .cpu    = opened
            .device = opened
        }
        else if applicationDevice
        {
            .applicationDevice = applicationDevice
            .device = applicationDevice
        }
        else
        {
            fail Errors.BadParameterError{"a GPU Canvas needs the application's Vulkan device"}
        }

        .live = options.live ? LiveShaders.openForScript() : null
        var observe: maybe func||(*const Swag.ShaderCode)
        if let live = .live
        {
            let watcher: *LiveShaders = live
            observe = func|watcher|(shader: *const Swag.ShaderCode) { watcher.use(shader) }
        }

        try .drawing.open(unwrap .device, observe)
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
            renderer.removeTexture(ref .softwareTexture)
            renderer.removeTexture(ref .sampled)
        }

        .drawing.close()
        if let device = .device
        {
            device.destroyTarget(.target)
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
        if .applicationDevice
        {
            try .beginSampled()
            try .drawing.begin(.target, frame, fromShaderRead: .targetInShaderRead, toShaderRead: true)
        }
        else
        {
            try .beginSoftware()
            try .drawing.begin(.target, frame)
        }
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

        let software: IDevice = unwrap .cpu
        var texels = try software.readTargetTexels(.target)
        var image  = Pixel.Image.describe(cast(s32, texels.width), cast(s32, texels.height), .RGBA8)
        image.pixels = #move texels.bytes
        let renderer = unwrap .renderer
        renderer.removeTexture(ref .softwareTexture)
        .softwareTexture = renderer.addImage(image)
        return .softwareTexture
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
    }

    mtd beginSoftware() fail
    {
        let device = unwrap .device
        let desc   = .target.isValid() ? try device.targetDesc(.target) : TargetDesc{}
        if desc.width != .width or desc.height != .height
        {
            device.destroyTarget(.target)
            .target = {}
            .target = try device.createTarget({width: .width, height: .height})
        }
    }
}
