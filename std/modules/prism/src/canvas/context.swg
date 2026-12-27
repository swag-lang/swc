#global public
#global namespace Canvas

using Core, Core.Math

// What images of every format have, for [[Prism.Canvas.Draw.into]].
struct PlainImage
{
    public readonly
    {
        texture: TextureHandle     // Texture of the device.
        width:   u32               // Width in texels, `0` before its creation.
        height:  u32               // Height in texels.
        format:  TextureFormat     // Storage of each texel.
        sampled: Sampled           // Gives it to a shader that reads between its texels.
    }

    sampledEntry: Descriptor
    storedEntry:  Descriptor
}

// An image that the shaders of a canvas read and write, made by [[Prism.Canvas.Context.createImage]].
struct Image!{Format: Swag.Gpu.ImageFormat}
{
    public
    {
        using plain: PlainImage     // Its texture and its size.
    }

    public readonly
    {
        texels:      Texels!{Format}          // Gives it to a shader that writes it.
        constTexels: ConstTexels!{Format}     // Gives it to a shader that reads it texel by texel.
    }
}

// Values of type `T` that the shaders of a canvas share, made by [[Prism.Canvas.Context.createBuffer]].
struct Buffer!{T}
{
    public readonly
    {
        buffer:        BufferHandle          // Buffer of the device.
        count:         u64     // Number of elements, `0` before its creation.
        elements:      Elements!{T}          // Gives it to a shader that writes it.
        constElements: ConstElements!{T}     // Gives it to a shader that only reads it.
    }

    entry: Descriptor
}

// What [[Prism.Canvas.Context.draw]] draws.
struct Draw
{
    public
    {
        fragment: *const Swag.ShaderCode           // Fragment stage, which gives the color of each pixel.
        vertex:   maybe *const Swag.ShaderCode     // Vertex stage; `null` covers the whole image and gives a [[Prism.Canvas.Point]].
        vertices: u32       = 3                    // Vertices drawn as triangles, each built by the vertex stage from its number.
        blend:    BlendMode = .Opaque              // How the colors combine with those already drawn.
        clear:    Vector4   = {0, 0, 0, 1}         // Color of the target before its first draw.
        into:     maybe *const PlainImage          // Image drawn into, cleared by this draw; `null` for the window.
    }
}

// Options of [[Prism.Canvas.Context.open]].
struct ContextOptions
{
    public
    {
        software:   bool     // Whether to use the processor even when a graphics device is there.
        validation: bool     // Whether the device runs under the Khronos validation layer, which must be installed.
        live:       bool     // Whether a script that is saved while the compiler runs it gives its new shaders to the canvas.
    }
}

// Returns the format of the device for the texels that a shader names.
private func textureFormatOf(format: Swag.Gpu.ImageFormat)->TextureFormat
{
    switch format
    {
    case .Rgba32F: return .Rgba32Float
    case .Rgba16F: return .Rgba16Float
    case .R32F:    return .R32Float
    case .Rgba8:   return .Rgba8
    case .Rg32F:   return .Rg32Float
    case .Rg16F:   return .Rg16Float
    case .R16F:    return .R16Float
    }
}

private struct Stages
{
    vertex:   maybe *const Swag.ShaderCode
    fragment: maybe *const Swag.ShaderCode
    compute:  maybe *const Swag.ShaderCode
    blend:    BlendMode
    format:   TextureFormat
    isImage:  bool
}

private struct CachedPipeline
{
    stages:   Stages
    pipeline: PipelineHandle
}

private struct SharedSlot
{
    shared:   VulkanSharedTarget
    texture:  Pixel.Texture
    returned: bool     // Whether OpenGL had the image, so that Vulkan takes it back.
}

// Draws with the shaders of a program into an image that a painter shows.
//
// The shaders are functions of the program: `Swag.shaderOf` gives them compiled, so a canvas compiles nothing. Between
// [[Prism.Canvas.Context.begin]] and [[Prism.Canvas.Context.present]], a program dispatches compute shaders and draws.
// Each step sees what the steps before it wrote, in images, buffers and the window: the canvas orders them.
//
// The graphics device draws, and its image goes to the window without passing by the processor. When the two cannot
// share an image, the canvas copies it. Without Vulkan 1.3, the processor runs the same shaders, slowly.
//
// With [[Prism.Canvas.ContextOptions.live]], a script changes its shaders while it runs: each time its file is saved, the canvas
// takes their new code between two images, and everything else goes on.
//
// A context is used from the thread that paints. Use [[Prism.Canvas.View]] or [[Prism.Canvas.run]] for a canvas that
// follows a window.
#[Swag.Opaque, Swag.NoCopy]
struct Context
{
    public readonly
    {
        frame:       Frame      // Values of the current image, for the push constants of the shaders.
        liveMessage: String     // What the last save of the script needs from its author, such as the errors of its shaders, or empty.
    }

    device:    maybe IDevice
    vulkan:    maybe *VulkanDevice
    cpu:       maybe *CpuDevice
    commands:  CommandList
    pipelines: Array!{CachedPipeline}
    images:    Array!{TextureHandle}
    buffers:   Array!{BufferHandle}
    samplers:  [3] SamplerHandle
    slots:     [3] SharedSlot
    slot:      u32              // One plus the slot drawn into, zero when the image is copied.
    shown:     u32              // One plus the slot that the painter shows.
    isCopied:  bool             // Whether the window cannot read the images of the device.
    target:    TargetHandle     // Target of a copied image.
    current:   TargetHandle     // Target of the current image.
    copy:      Pixel.Texture
    renderer:  maybe Pixel.IRenderer
    width:     u32
    height:    u32
    isDrawn:   bool                    // Whether the window has a first draw in the current image.
    isOpen:    bool                    // Whether a pass on the window is open.
    live:      maybe *LiveShaders      // Watches the script, or null.
    edited:    Array!{*LiveShader}     // Shaders that a save replaced.
}

impl Context
{
    // Opens the graphics device, or the processor in its place when there is no Vulkan 1.3.
    //
    // `context` must not move until [[Prism.Canvas.Context.close]], which releases it.
    mtd open(options: ContextOptions = {}) fail
    {
        Swag.assert(.device == null, "the canvas is already open")
        defer #fail .close()
        if not options.software
        {
            catch
            {
                let directory = defaultCacheDirectory()
                let opened    = try VulkanDevice.openObserved({validation: options.validation, shaderFallbacks: false},
                                                              null,
                                                              directory,
                                                              pipelineStore: openPipelineStore(directory))
                .vulkan = opened
                .device = opened
            }
        }

        if .device == null
        {
            let opened = try CpuDevice.open({}, null)
            .cpu    = opened
            .device = opened
        }

        let device = .device
        for desc, place in [SamplerDesc{addressU: .ClampToEdge, addressV: .ClampToEdge},
                            SamplerDesc{},
                            SamplerDesc{addressU: .ClampToEdge, addressV: .ClampToEdge, magFilter: .Nearest, minFilter: .Nearest}]
        {
            .samplers[place] = try device.createSampler(deref desc)
        }

        .frame.smooth  = {(try device.createSamplerDescriptor(.samplers[0])).index}
        .frame.tiled   = {(try device.createSamplerDescriptor(.samplers[1])).index}
        .frame.nearest = {(try device.createSamplerDescriptor(.samplers[2])).index}
        .live          = options.live ? LiveShaders.openForScript() : null
    }

    // Releases the device with every image and buffer. The renderer of the painter must still live.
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

    // Returns the device, for what the canvas does not cover. Valid while the context is open.
    mtd gpu()->IDevice => unwrap .device

    // Reports whether the processor draws in place of a graphics device.
    mtd const isSoftware()->bool => .cpu != null

    // Creates an image of zeros that shaders read and write, and that a draw can fill.
    mtd createImage!{Format: Swag.Gpu.ImageFormat}(width, height: u32)->Image!{Format} fail
    {
        let device = unwrap .device
        let format = textureFormatOf(Format)
        let desc   = TextureDesc{width: width, height: height, format: format, mipmaps: false, renderable: true, storage: true}
        var zeros: Array!{u8}
        zeros.resize(format.byteCount(width, height))
        Memory.clear(zeros.storage(), zeros.count)
        var result: Image!{Format}
        result.texture = try device.createTexture(desc, zeros.toSlice())
        defer #fail device.destroyTexture(result.texture)
        result.sampledEntry = try device.createTextureDescriptor(result.texture)
        defer #fail device.destroyDescriptor(result.sampledEntry)
        result.storedEntry = try device.createStorageTextureDescriptor(result.texture, 0)
        result.width       = width
        result.height      = height
        result.format      = format
        result.sampled     = {result.sampledEntry.index}
        result.texels      = {result.storedEntry.index}
        result.constTexels = {result.storedEntry.index}
        .images.add(result.texture)
        return result
    }

    // Releases an image and clears `image`. Does nothing when it was not created.
    //
    // Call it before the first step of an image that used it, such as right after [[Prism.Canvas.Context.begin]].
    mtd destroyImage!{Format: Swag.Gpu.ImageFormat}(image: *Image!{Format})
    {
        if image.width
        {
            let device = unwrap .device
            device.destroyDescriptor(image.sampledEntry)
            device.destroyDescriptor(image.storedEntry)
            device.destroyTexture(image.texture)
            .images.remove(image.texture)
        }

        deref image = {}
    }

    // Gives `image` a size, and reports whether it is new and holds zeros.
    //
    // An image of this size stays as it is. This is how an image follows the window: call it for each image
    // of the canvas, before its first step.
    mtd fitImage!{Format: Swag.Gpu.ImageFormat}(image: *Image!{Format}, width, height: u32)->bool fail
    {
        if image.width == width and image.height == height
        {
            return false
        }

        .destroyImage(image)
        deref image = try .createImage!{Format}(width, height)
        return true
    }

    // Creates a buffer of `count` elements that shaders read and write. It starts with `data`, then holds zeros.
    mtd createBuffer!{T}(count: u64, data: [..] const T = [])->Buffer!{T} fail
    {
        let device = unwrap .device
        let bytes  = Swag.makeSlice(cast(*const u8, data.buffer), data.count * #sizeof(T))
        var result: Buffer!{T}
        result.buffer = try device.createBuffer({size: count * #sizeof(T), usage: .Storage | .CopyDest | .CopySource}, bytes)
        defer #fail device.destroyBuffer(result.buffer)
        result.entry         = try device.createBufferDescriptor(result.buffer, 0, 0)
        result.count         = count
        result.elements      = {result.entry.index}
        result.constElements = {result.entry.index}
        .buffers.add(result.buffer)
        return result
    }

    // Releases a buffer and clears `buffer`. Does nothing when it was not created.
    mtd destroyBuffer!{T}(buffer: *Buffer!{T})
    {
        if buffer.count
        {
            let device = unwrap .device
            device.destroyDescriptor(buffer.entry)
            device.destroyBuffer(buffer.buffer)
            .buffers.remove(buffer.buffer)
        }

        deref buffer = {}
    }

    // Gives `buffer` a number of elements, and reports whether it is new and holds zeros.
    //
    // A buffer of this count stays as it is. Use it for a buffer that follows the window, as [[Prism.Canvas.Context.fitImage]].
    mtd fitBuffer!{T}(buffer: *Buffer!{T}, count: u64)->bool fail
    {
        if buffer.count == count
        {
            return false
        }

        .destroyBuffer(buffer)
        deref buffer = try .createBuffer!{T}(count)
        return true
    }

    // Starts an image of `width` by `height` pixels for the painters of `renderer`.
    //
    // `frame` gives the time and the pointer to the shaders; the canvas sets its size and its samplers.
    mtd begin(renderer: Pixel.IRenderer, width, height: u32, frame: Frame) fail
        where me keeps renderer
    {
        .takeLive()
        .renderer = renderer
        .width    = Math.max(width, 1)
        .height   = Math.max(height, 1)
        let samplers = .frame
        .frame         = frame
        .frame.width   = cast(f32, .width)
        .frame.height  = cast(f32, .height)
        .frame.smooth  = samplers.smooth
        .frame.tiled   = samplers.tiled
        .frame.nearest = samplers.nearest
        .isDrawn       = false
        .isOpen        = false
        .commands.clear()
        .slot = 0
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
    }

    // Runs a compute shader once for each cell of a grid of `width` by `height` by `depth`.
    //
    // `push` holds its push constants. Work groups pass the edges of a grid that they do not divide, so the shader
    // skips the cells outside.
    mtd dispatch!{T}(shader: *const Swag.ShaderCode, push: T, width: u32, height: u32 = 1, depth: u32 = 1) fail
    {
        let pipeline = try .pipelineOf({compute: shader})
        .endWindow()
        .order(.ShaderRead, .AnyRead, .ShaderWrite)
        .commands.setPipeline(pipeline)
        .commands.setPushConstants(push)
        .commands.dispatchInvocations(.codeOf(shader), width, height, depth)
        .order(.ShaderWrite, .ShaderWrite, .ShaderRead)
    }

    // Draws triangles in the window or in an image, with `push` as the push constants of both stages.
    //
    // The first draw in the window clears it, and the next ones add to it. A shader does not read the image it draws.
    // Colors of the window are the ones shown, already encoded in sRGB.
    mtd draw!{T}(draw: Draw, push: T) fail
    {
        let into     = draw.into
        let pipeline = try .pipelineOf({vertex: draw.vertex orelse Swag.shaderOf(cover),
                                        fragment: draw.fragment,
                                        blend: draw.blend,
                                        format: into ? into.format : .Rgba8,
                                        isImage: into != null})
        if into
        {
            .endWindow()
            .commands.barrier(Barrier.ofTexture(into.texture, .ShaderRead, .ColorTarget))
            .commands.beginTexturePass(TextureView{texture: into.texture}, draw.clear)
        }
        else if not .isOpen
        {
            .beginWindow(draw.clear)
        }

        .commands.setPipeline(pipeline)
        .commands.setPushConstants(push)
        .commands.draw(draw.vertices)
        if into
        {
            .commands.endPass()
            .commands.barrier(Barrier.ofTexture(into.texture, .ColorTarget, .ShaderRead))
        }
    }

    // Ends the image, gives its steps to the device and returns the texture that a painter of the renderer draws.
    //
    // The texture belongs to the canvas and shows this image until the next call.
    mtd present()->Pixel.Texture fail
    {
        if not .isDrawn
        {
            .beginWindow({0, 0, 0, 1})
        }

        .endWindow()
        let device = unwrap .device
        let lists: [1] *const CommandList = [ref .commands]
        discard try device.submit({lists: lists})
        if .slot
        {
            return try .presentShared()
        }

        let image    = try Prism.readTarget(device, .target)
        let renderer = unwrap .renderer
        renderer.removeTexture(ref .copy)
        .copy = renderer.addImage(image)
        return .copy
    }
}

private impl Context
{
    mtd beginWindow(clear: Vector4)
    {
        if .isDrawn
        {
            .commands.resumePass(.current)
        }
        else
        {
            .commands.beginPass(.current, clear)
        }

        .isDrawn = true
        .isOpen  = true
    }

    mtd endWindow()
    {
        if .isOpen
        {
            .commands.endPass()
            .isOpen = false
        }
    }

    // Moves every image and buffer of the canvas between two steps, so that no shader says what it uses.
    mtd order(images, buffers, after: ResourceState)
    {
        for image in .images
        {
            .commands.barrier(Barrier.ofTexture(image, images, after))
        }

        for buffer in .buffers
        {
            .commands.barrier(Barrier.ofBuffer(buffer, buffers, after == .ShaderRead ? .AnyRead : after))
        }
    }

    mtd pipelineOf(stages: Stages)->PipelineHandle fail
    {
        for cached in .pipelines
        {
            let made = cached.stages
            if made.vertex == stages.vertex and
               made.fragment == stages.fragment and
               made.compute == stages.compute and
               made.blend == stages.blend and
               made.format == stages.format and
               made.isImage == stages.isImage
            {
                return cached.pipeline
            }
        }

        let pipeline = try .createPipeline(stages)
        .pipelines.add({stages, pipeline})
        if let live = .live
        {
            for shader in [stages.vertex, stages.fragment, stages.compute] where shader != null
            {
                live.use(shader)
            }
        }

        return pipeline
    }

    // Creates a pipeline with the code that its shaders have now.
    mtd createPipeline(stages: Stages)->PipelineHandle fail
    {
        let device = unwrap .device
        if let compute = stages.compute
        {
            return try device.createComputePipeline({shaders: {compute: .codeOf(compute)}})
        }

        return try device.createPipeline({shaders: {vertex: .codeOf(unwrap stages.vertex), fragment: .codeOf(unwrap stages.fragment)},
                                          cullMode: .None,
                                          depthTest: false,
                                          blend: stages.blend,
                                          attachments: {color: stages.format, samples: 1, depth: not stages.isImage}})
    }

    // Returns the code that a shader of the program has now: its own, or the one that the script got since.
    mtd const codeOf(shader: *const Swag.ShaderCode)->*const Swag.ShaderCode
    {
        for edited in .edited where edited.host == shader
        {
            return ref edited.code
        }

        return shader
    }

    // Draws with the shaders of the last save of the script. A pipeline that the device refuses stays as it was.
    mtd takeLive()
    {
        var made: Array!{*LiveShader}
        if not .live or not .live.take(ref made, ref .liveMessage)
        {
            return
        }

        var changed: Array!{*const Swag.ShaderCode}
        for shader in made
        {
            let host = unwrap shader.host
            if Slice.equals(.codeOf(host).words, shader.code.words)
            {
                Memory.delete(shader)
                continue
            }

            changed.add(host)
            var isKnown = false
            for edited, i in .edited where edited.host == host
            {
                Memory.delete(edited)
                .edited[i] = shader
                isKnown    = true
                break
            }

            if not isKnown
            {
                .edited.add(shader)
            }
        }

        for ref cached in .pipelines
        {
            var isChanged = false
            for shader in changed
            {
                isChanged = isChanged or
                            cached.stages.vertex == shader or
                            cached.stages.fragment == shader or
                            cached.stages.compute == shader
            }

            if not isChanged
            {
                continue
            }

            let next = catch .createPipeline(cached.stages) as error
            {
                .liveMessage = Format.toString("%", Errors.message(error))
                continue
            }

            .device!.destroyPipeline(cached.pipeline)
            cached.pipeline = next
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
            let image = try exportPainterImage(vulkan, ref slot.shared)
            slot.texture = try .renderer.importExternalImage(image)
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
