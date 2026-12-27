using Core, Core.Math, Core.Math.Simd

struct GpuTexture
{
    handle:     Gpu.TextureHandle
    descriptor: Gpu.Descriptor
    width:      s32
    height:     s32
    renderable: bool
    bottomUp:   bool
    format:     Gpu.TextureFormat = .Rgba8
}

struct GpuSampler
{
    handle:     Gpu.SamplerHandle
    descriptor: Gpu.Descriptor
}

struct GpuDrawable
{
    target: RenderTarget
}

struct GpuPooledTarget
{
    target:   *RenderTarget
    returned: bool
    recent:   bool
}

enum GpuPaintProgram: u8
{
    Solid
    Rgba
    Brush
    Coverage
    Bitmap
    Msdf
    Clear
    Blur
    Resolve
    Backdrop
    Capture
    UnpackBlocks
    Yuv
    YuvCoverage
    UnpackYuv
    Hdr
    Composite
}

struct GpuPaintPipeline
{
    program: GpuPaintProgram
    blend:   Gpu.BlendMode
    mask:    Gpu.ColorWriteMask
    format:  Gpu.TextureFormat
}

// Draws Pixel painter commands through a borrowed GPU device.
#[Swag.NoCopy, Swag.Opaque]
public struct RenderGpu
{
    device:         maybe Gpu.IDevice
    generation:     TextureGeneration
    nextTexture:    u64
    textures:       HashTable!{u64, GpuTexture}
    yuvTextures:    HashTable!{u64, GpuYuvTexture}
    hdrTextures:    HashTable!{u64, GpuHdrTexture}
    pipelines:      HashTable!{GpuPaintPipeline, Gpu.PipelineHandle}
    samplers:       [4] GpuSampler
    contexts:       Array!{*GpuDrawable}
    active:         maybe *GpuDrawable
    targetStack:    Array!{RenderTarget}
    pooled:         Array!{GpuPooledTarget}
    fonts:          FontCache
    world:          Transform2
    scissor:        Math.Rectangle
    scissorOn:      bool
    frames:         Gpu.FrameRing
    uploads:        Gpu.UploadRing
    uploadCapacity: u64
    vertices:       [Gpu.FrameRing.MaxFramesInFlight] Gpu.BufferHandle
    vertexCapacity: [Gpu.FrameRing.MaxFramesInFlight] u64
    tables:         [Gpu.FrameRing.MaxFramesInFlight] GpuPaintTables
    masks:          Array!{GpuMask}
    targetClips:    HashTable!{u64, GpuTargetClip}
    blendScratch:   Array!{GpuBlendScratch}
}

public impl RenderGpu
{
    // Borrows the application device. It must remain valid until this renderer is closed.
    func create(device: Gpu.IDevice)->RenderGpu fail
        where result keeps device
    {
        var result: RenderGpu = {}
        result.device     = device
        result.generation = try TextureGeneration.claim()
        result.frames     = Gpu.FrameRing.create(2)
        result.world.setIdentity()
        return result
    }

    mtd opDrop() => .close()

    // Releases the renderer's resources without closing the borrowed device.
    mtd close()
    {
        if not .device
        {
            return
        }

        let device = .device
        catch .frames.waitIdle(device)
        for context in .contexts
        {
            Memory.delete(context)
        }

        for entry in .pooled
        {
            Memory.delete(entry.target)
        }

        for _, pipeline in .pipelines
        {
            device.destroyPipeline(deref pipeline)
        }

        for sampler in .samplers where sampler.handle.isValid()
        {
            device.destroyDescriptor(sampler.descriptor)
            device.destroySampler(sampler.handle)
        }

        for _, texture in .yuvTextures
        {
            .dropChromaPlanes(texture.planes)
        }

        for _, texture in .hdrTextures
        {
            .dropVideoPlanes(texture.planes)
        }

        for _, texture in .textures
        {
            .dropNativeTexture(deref texture)
        }

        for buffer in .vertices
        {
            device.destroyBuffer(buffer)
        }

        for tables in .tables
        {
            dropTable(device, tables.gradient)
            dropTable(device, tables.stops)
            dropTable(device, tables.atlas)
            dropTable(device, tables.effects)
        }

        for mask in .masks
        {
            device.destroyDescriptor(mask.image.descriptor)
            device.destroyTexture(mask.image.handle)
        }

        for entry in .blendScratch
        {
            .dropNativeTexture(entry.source)
            .dropNativeTexture(entry.backdrop)
        }

        .generation.release()
        .device  = null
        deref me = {}
    }
}

internal impl RenderGpu
{
    mtd createSampler(filter: Gpu.FilterMode, wrap: Gpu.AddressMode)->GpuSampler fail
    {
        let device = unwrap .device
        let handle = try device.createSampler({addressU: wrap, addressV: wrap, magFilter: filter, minFilter: filter, mipFilter: .None})
        defer #fail device.destroySampler(handle)
        return {handle, try device.createSamplerDescriptor(handle)}
    }

    mtd samplerFor(brush: BrushBinding)->Gpu.Descriptor fail
    {
        let linear = brush.interpolationMode == .Linear
        let tile   = brush.uvMode == .Tile
        let slot   = (tile ? 2 : 0) + (linear ? 1 : 0)
        if not .samplers[slot].handle.isValid()
        {
            .samplers[slot] = try .createSampler(linear ? .Linear : .Nearest, tile ? .Repeat : .ClampToEdge)
        }

        return .samplers[slot].descriptor
    }

    mtd pipelineFor(key: GpuPaintPipeline)->Gpu.PipelineHandle fail
    {
        if let found = .pipelines.tryFind(key)
        {
            return found.value
        }

        let device = unwrap .device
        #assert(#sizeof(VertexLayout) == 24)
        const Attributes = [
            Gpu.VertexAttribute{location: 0, format: .Float2, slot: 0, offset: 0},
            Gpu.VertexAttribute{location: 2, format: .Unorm8x4, slot: 0, offset: 16}]
        const CoverageAttributes = [
            Gpu.VertexAttribute{location: 0, format: .Float2, slot: 0, offset: 0},
            Gpu.VertexAttribute{location: 2, format: .Unorm8x4, slot: 0, offset: 16},
            Gpu.VertexAttribute{location: 3, format: .Float1, slot: 0, offset: 20}]
        const GlyphAttributes = [
            Gpu.VertexAttribute{location: 0, format: .Float2, slot: 0, offset: 0},
            Gpu.VertexAttribute{location: 1, format: .Float2, slot: 0, offset: 8},
            Gpu.VertexAttribute{location: 2, format: .Unorm8x4, slot: 0, offset: 16}]
        var desc = Gpu.PipelineDesc{
            cullMode: .None,
            depthTest: false,
            depthWrite: false,
            blend: key.blend,
            colorWriteMask: key.mask,
            attachments: {color: key.format, depth: false}}
        switch #complete key.program
        {
        case .Solid: desc.shaders = {name: "Pixel solid", vertex: Swag.shaderOf(DeviceShaders.solidVertex), fragment: Swag.shaderOf(DeviceShaders.solidFragment)}
            desc.attributes = Attributes

        case .Rgba: desc.shaders = {name: "Pixel RGBA", vertex: Swag.shaderOf(DeviceShaders.rgbaVertex), fragment: Swag.shaderOf(DeviceShaders.rgbaFragment)}
            desc.attributes = Attributes

        case .Brush: desc.shaders = {name: "Pixel brush", vertex: Swag.shaderOf(DeviceShaders.brushVertex), fragment: Swag.shaderOf(DeviceShaders.brushFragment)}
            desc.attributes = Attributes

        case .Coverage: desc.shaders = {name: "Pixel coverage", vertex: Swag.shaderOf(DeviceShaders.coverageVertex), fragment: Swag.shaderOf(DeviceShaders.coverageFragment)}
            desc.attributes = CoverageAttributes

        case .Bitmap: desc.shaders = {name: "Pixel bitmap font", vertex: Swag.shaderOf(DeviceShaders.glyphVertex), fragment: Swag.shaderOf(DeviceShaders.bitmapFragment)}
            desc.attributes = GlyphAttributes

        case .Msdf: desc.shaders = {name: "Pixel MSDF font", vertex: Swag.shaderOf(DeviceShaders.glyphVertex), fragment: Swag.shaderOf(DeviceShaders.msdfFragment)}
            desc.attributes = GlyphAttributes

        case .Clear: desc.shaders = {name: "Pixel clear", vertex: Swag.shaderOf(DeviceShaders.hdrVertex), fragment: Swag.shaderOf(DeviceShaders.clearFragment)}

        case .Blur: desc.shaders = {name: "Pixel layer blur", vertex: Swag.shaderOf(DeviceShaders.layerVertex), fragment: Swag.shaderOf(DeviceShaders.blurFragment)}
            desc.attributes = Attributes

        case .Resolve: desc.shaders = {name: "Pixel layer resolve", vertex: Swag.shaderOf(DeviceShaders.layerVertex), fragment: Swag.shaderOf(DeviceShaders.resolveFragment)}
            desc.attributes = Attributes

        case .Backdrop: desc.shaders = {name: "Pixel backdrop", vertex: Swag.shaderOf(DeviceShaders.layerVertex), fragment: Swag.shaderOf(DeviceShaders.backdropFragment)}
            desc.attributes = Attributes

        case .Capture:      desc.shaders = {name: "Pixel backdrop capture", vertex: Swag.shaderOf(DeviceShaders.hdrVertex), fragment: Swag.shaderOf(DeviceShaders.captureFragment)}
        case .UnpackBlocks: desc.shaders = {name: "Pixel compressed readback", vertex: Swag.shaderOf(DeviceShaders.hdrVertex), fragment: Swag.shaderOf(DeviceShaders.unpackBlocksFragment)}

        case .Yuv: desc.shaders = {name: "Pixel video", vertex: Swag.shaderOf(DeviceShaders.layerVertex), fragment: Swag.shaderOf(DeviceShaders.yuvFragment)}
            desc.attributes = Attributes

        case .YuvCoverage: desc.shaders = {name: "Pixel video coverage", vertex: Swag.shaderOf(DeviceShaders.coverageVertex), fragment: Swag.shaderOf(DeviceShaders.yuvCoverageFragment)}
            desc.attributes = CoverageAttributes

        case .UnpackYuv: desc.shaders = {name: "Pixel video readback", vertex: Swag.shaderOf(DeviceShaders.hdrVertex), fragment: Swag.shaderOf(DeviceShaders.unpackYuvFragment)}
        case .Hdr:       desc.shaders = {name: "Pixel HDR display", vertex: Swag.shaderOf(DeviceShaders.hdrVertex), fragment: Swag.shaderOf(DeviceShaders.hdrFragment)}
        case .Composite: desc.shaders = {name: "Pixel blend", vertex: Swag.shaderOf(DeviceShaders.hdrVertex), fragment: Swag.shaderOf(DeviceShaders.compositeFragment)}
        }

        let pipeline = try device.createPipeline(desc)
        .pipelines.add(key, pipeline)
        return pipeline
    }

    mtd const resolveTexture(texture: Texture)->GpuTexture fail
    {
        if texture.generation.tag != .generation.tag or not texture.isValid()
        {
            fail RenderResourceError{"texture does not belong to this renderer"}
        }

        let entry = .textures.tryFind(cast(u64, texture.handle))
        if not entry
        {
            fail RenderResourceError{"texture is no longer available"}
        }

        return entry.value
    }

    mtd createNativeTexture(width, height: s32, bytes: [..] const u8, renderable, bottomUp: bool, format: Gpu.TextureFormat)->GpuTexture fail
    {
        if width <= 0 or height <= 0
        {
            fail RenderResourceError{"texture dimensions must be positive"}
        }

        let device = unwrap .device
        let handle = try device.createTexture({
            width: cast(u32, width), height: cast(u32, height),
            format: format, mipmaps: false, renderable: renderable},
                                              bytes)
        defer #fail device.destroyTexture(handle)
        let descriptor = try device.createTextureDescriptor(handle)
        return {handle, descriptor, width, height, renderable, bottomUp, format}
    }

    mtd dropNativeTexture(texture: GpuTexture)
    {
        let device = unwrap .device
        device.destroyDescriptor(texture.descriptor)
        device.destroyTexture(texture.handle)
    }

    mtd registerNativeTexture(texture: GpuTexture)->u64
    {
        .nextTexture += 1
        .textures.add(.nextTexture, texture)
        return .nextTexture
    }

    mtd allocateTexture(width, height: s32, bytes: [..] const u8, renderable, bottomUp: bool, format = Gpu.TextureFormat.Rgba8)->u64 fail
    {
        let texture = try .createNativeTexture(width, height, bytes, renderable, bottomUp, format)
        defer #fail .dropNativeTexture(texture)
        if renderable
        {
            let device = unwrap .device
            var list: Gpu.CommandList
            list.barrier(Gpu.Barrier.ofTexture(texture.handle, .ShaderRead, .ColorTarget))
            list.beginTexturePass({texture: texture.handle}, {})
            list.endPass()
            list.barrier(Gpu.Barrier.ofTexture(texture.handle, .ColorTarget, .ShaderRead))
            discard try device.submit({lists: [ref list]})
        }

        return .registerNativeTexture(texture)
    }

    mtd createTarget(width, height: s32)->RenderTarget fail
    {
        let id = try .allocateTexture(width, height, [], true, false)
        var target: RenderTarget
        target.attach(cast(RenderTargetHandle, id), cast(TextureHandle, id), .RGBA8, width, height, .generation)
        return target
    }

    mtd destroyTexture(texture: Texture, ownedTarget: bool)
    {
        if texture.generation.tag != .generation.tag or not texture.isValid()
        {
            return
        }

        let id    = cast(u64, texture.handle)
        let entry = .textures.tryFind(id)
        if not entry or entry.value.renderable != ownedTarget
        {
            return
        }

        if let yuv = .yuvTextures.tryFind(id)
        {
            .dropChromaPlanes(yuv.value.planes)
            .yuvTextures.remove(id)
        }

        if let hdr = .hdrTextures.tryFind(id)
        {
            .dropVideoPlanes(hdr.value.planes)
            .hdrTextures.remove(id)
        }

        .forgetTargetClip(id)
        .dropNativeTexture(entry.value)
        .textures.remove(id)
    }

    mtd const targetTexture()->Texture
    {
        if .targetStack.count
        {
            return .targetStack.back().colorBuffer
        }

        if let current = .active
        {
            return current.target.colorBuffer
        }

        return {}
    }

    mtd addPackedTexture(image: Image)->Texture fail
    {
        if not image.isValid() or not image.pixelFormat.isPacked()
        {
            fail RenderResourceError{"source image is invalid"}
        }

        if image.colorEncoding == .Linear
        {
            return try .addPackedTexture(image.encodedForDisplay())
        }

        let format = image.pixelFormat
        var straight: Image
        var rgba:     Image
        var source:   *const Image = ref image
        if image.alphaMode == .Premultiplied
        {
            straight = image.convertedAlphaTo(.Straight)
            source   = ref straight
        }

        if format != .RGBA8
        {
            rgba   = source.convertedTo(.RGBA8)
            source = ref rgba
        }

        let id = try .allocateTexture(source.width, source.height, source.pixels.toSlice(), false, true)
        var texture: Texture
        texture.attach(cast(TextureHandle, id), format, source.width, source.height, .generation)
        return texture
    }

    mtd updatePackedTexture(texture: Texture, pixels: *const u8) fail
    {
        let entry = try .resolveTexture(texture)
        if entry.renderable or entry.format.isCompressed()
        {
            fail RenderResourceError{"this texture cannot be updated with packed source pixels"}
        }

        let device = unwrap .device
        let bytes  = Swag.makeSlice(cast([*] const u8, pixels), texture.byteCount())
        if texture.pixelFormat == .RGBA8
        {
            try device.writeTexture({texture: entry.handle}, bytes)
            return
        }

        let source = Image.create(texture.width, texture.height, texture.pixelFormat, bytes)
        let upload = source.convertedTo(.RGBA8)
        try device.writeTexture({texture: entry.handle}, upload.pixels.toSlice())
    }

    mtd readPackedTexture(texture: Texture)->Image fail
    {
        let entry = try .resolveTexture(texture)
        if let yuv = .yuvTextures.tryFind(cast(u64, texture.handle))
        {
            return try .readYuvTexture(yuv.value)
        }

        return entry.format.isCompressed() ? try .readCompressedTexture(entry) : try .readNativeRgba(entry)
    }

    mtd readNativeRgba(entry: GpuTexture)->Image fail
    {
        let device = unwrap .device
        var texels = try device.readTextureTexels({texture: entry.handle})
        if texels.format != .Rgba8 or
           texels.width != cast(u32, entry.width) or
           texels.height != cast(u32, entry.height)
        {
            fail RenderResourceError{"readback does not match the texture"}
        }

        if entry.bottomUp
        {
            var image = Image.describe(entry.width, entry.height, .RGBA8)
            image.pixels = #move texels.bytes
            return image
        }

        var image  = Image.create(entry.width, entry.height, .RGBA8)
        let stride = cast(u64, image.rowStride)
        for row in cast(u64, image.height)
        {
            let at = (cast(u64, image.height) - 1 - row) * stride
            Memory.copy(image.pixels.storage() + at, texels.bytes.storage() + row * stride, stride)
        }

        return image
    }

    mtd beginUploads(size: u64, slot: u32) fail
    {
        if size > .uploadCapacity
        {
            let device   = unwrap .device
            let capacity = Math.roundUpToPowerOf2(Math.max(size, 64 * 1024))
            var next     = try Gpu.UploadRing.create(device, capacity, .frames.count())
            try .frames.waitIdle(device)
            .uploads        = #move next
            .uploadCapacity = capacity
        }

        .uploads.begin(slot)
    }

    mtd stageBuffer(list: *Gpu.CommandList, buffer: Gpu.BufferHandle, bytes: [..] const u8) fail
    {
        let staged = try .uploads.allocate(bytes.count)
        Memory.copy(staged.bytes.buffer, bytes.buffer, bytes.count)
        list.barrier(Gpu.Barrier.ofBuffer(buffer, .AnyRead, .CopyDest))
        list.copyBuffer(staged.buffer, staged.offset, buffer, 0, bytes.count)
        list.barrier(Gpu.Barrier.ofBuffer(buffer, .CopyDest, .AnyRead))
    }

    mtd uploadVertices(painter: *const Painter, list: *Gpu.CommandList, slot: u32)->Gpu.BufferHandle fail
    {
        let data = paintBytes(painter.vertexBuffer.toSlice())
        if not data.count
        {
            return {}
        }

        if data.count > .vertexCapacity[slot]
        {
            let device   = unwrap .device
            let capacity = Math.roundUpToPowerOf2(Math.max(data.count, 64 * 1024))
            let next     = try device.createBuffer({size: capacity, usage: .Vertex | .CopyDest}, [])
            device.destroyBuffer(.vertices[slot])
            .vertices[slot]       = next
            .vertexCapacity[slot] = capacity
        }

        let buffer = .vertices[slot]
        try .stageBuffer(list, buffer, data)
        return buffer
    }
}
