#global public
#global namespace Canvas

using Core, Core.Math

// What images of every format have, for [[Gpu.Canvas.Draw.into]].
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

// An image that the shaders of a canvas read and write, made by [[Gpu.Canvas.Context.createImage]].
struct Image!{Format: Swag.Shader.ImageFormat}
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

// Values of type `T` that the shaders of a canvas share, made by [[Gpu.Canvas.Context.createBuffer]].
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

// What [[Gpu.Canvas.Context.drawCode]] draws.
struct Draw
{
    public
    {
        fragment: *const Swag.ShaderCode           // Fragment stage, which gives the color of each pixel.
        vertex:   maybe *const Swag.ShaderCode     // Vertex stage; `null` covers the whole image and gives a [[Gpu.Canvas.Point]].
        vertices: u32       = 3                    // Vertices drawn as triangles, each built by the vertex stage from its number.
        blend:    BlendMode = .Opaque              // How the colors combine with those already drawn.
        clear:    Vector4   = {0, 0, 0, 1}         // Color of the target before its first draw.
        into:     maybe *const PlainImage          // Image drawn into, cleared by this draw; `null` for the window.
    }
}

impl Draw
{
    // Draws three vertices with the linked stages and the default blend.
    #[Swag.ConstExpr, Swag.Implicit]
    mtd opSet(pair: *const Swag.Shader.LinkedStages)
    {
        deref me = {vertex: pair.vertex, fragment: pair.fragment}
    }
}

// Returns the format of the device for the texels that a shader names.
private func textureFormatOf(format: Swag.Shader.ImageFormat)->TextureFormat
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

private func supportsStorageDimension(dimension: Swag.Shader.ImageDimension)->bool
    => dimension == .Unknown or dimension == .Image2D

private struct BufferStorage
{
    buffer: BufferHandle
    entry:  Descriptor
    count, stride: u64
}

private struct Stages
{
    vertex:   maybe *const Swag.ShaderCode
    fragment: maybe *const Swag.ShaderCode
    compute:  maybe *const Swag.ShaderCode
    blend:    BlendMode
    format:   TextureFormat
    texture:  bool
    samples:  u32 = 1
    parameterBuffer: bool
}

private struct CachedPipeline
{
    stages:   Stages
    pipeline: PipelineHandle
}

// Code that replaces a shader compiled with the program.
struct ShaderReplacement
{
    public
    {
        source: *const Swag.ShaderCode     // Original shader given to the canvas.
        code:   *const Swag.ShaderCode     // Replacement code, owned by the caller.
    }
}

// Records and orders the steps of a canvas on a borrowed device.
#[Swag.Opaque, Swag.NoCopy]
struct Context
{
    public readonly frame: Frame     // Values of the current image.

    device:             maybe IDevice
    commands:           CommandList
    computeResources:   ComputeResourceTracker
    computeAccesses:    Array!{ComputeAccess}
    parameterBuffers:   Array!{CollectiveBuffer}
    images:             Array!{PlainImage}
    buffers:            Array!{BufferStorage}
    samplers:           [3] SamplerHandle
    samplerDescriptors: [3] Descriptor
    pipelines:          Array!{CachedPipeline}
    edited:             Array!{ShaderReplacement}
    onShader:           maybe func||(*const Swag.ShaderCode)
    target:             TargetHandle
    targetFormat:       TextureFormat
    targetSamples:      u32
    targetToShaderRead: bool
    isDrawn:            bool
    isOpen:             bool
}

impl Context
{
    // Opens the canvas on a device that lives through `close`.
    //
    // `onShader`, when supplied, observes the original stages of each new pipeline on the calling thread.
    mtd open(device: IDevice, onShader: maybe func||(*const Swag.ShaderCode) = null) fail
        where .device keeps device
        where .onShader keeps onShader
    {
        Swag.assert(.device == null, "the canvas is already open")
        .device   = device
        .onShader = onShader
        defer #fail .close()

        for desc, index in [SamplerDesc{addressU: .ClampToEdge, addressV: .ClampToEdge},
                            SamplerDesc{},
                            SamplerDesc{addressU: .ClampToEdge, addressV: .ClampToEdge, magFilter: .Nearest, minFilter: .Nearest}]
        {
            .samplers[index] = try device.createSampler(deref desc)
            .samplerDescriptors[index] = try device.createSamplerDescriptor(.samplers[index])
        }
    }

    // Releases the resources the canvas created. The device and the draw target belong to the caller.
    mtd close()
    {
        if let device = .device
        {
            .commands.clear()
            .releaseParameters(device)
            for pipeline in .pipelines
            {
                device.destroyPipeline(pipeline.pipeline)
            }

            for image in .images
            {
                .releaseImage(image)
            }

            for buffer in .buffers
            {
                .releaseBuffer(buffer)
            }

            for sampler, index in .samplers where sampler.isValid()
            {
                if .samplerDescriptors[index].index
                {
                    device.destroyDescriptor(.samplerDescriptors[index])
                }

                device.destroySampler(sampler)
            }
        }

        deref me = {}
    }

    // Returns the device, for what the canvas does not cover. Valid while the context is open.
    mtd gpu()->IDevice => unwrap .device

    // Creates an image of zeros that shaders read and write, and that a draw can fill.
    mtd createImage!{Format: Swag.Shader.ImageFormat}(width, height: u32)->Image!{Format} fail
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
        .images.add(result.plain)
        return result
    }

    // Releases an image and clears `image`. Does nothing when it was not created.
    //
    // Call it before the first step of an image that used it, such as right after [[Gpu.Canvas.Context.begin]].
    mtd destroyImage!{Format: Swag.Shader.ImageFormat}(image: *Image!{Format})
    {
        for owned, index in .images where owned.texture == image.texture
        {
            .releaseImage(owned)
            .images.removeAtOrdered(index)
            break
        }

        deref image = {}
    }

    // Gives `image` a size, and reports whether it is new and holds zeros.
    //
    // An image of this size stays as it is. This is how an image follows the window: call it for each image
    // of the canvas, before its first step.
    mtd fitImage!{Format: Swag.Shader.ImageFormat}(image: *Image!{Format}, width, height: u32)->bool fail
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
        let size   = try computeStorageSize(device.features(), count, #sizeof(T))
        if data.count > count
        {
            fail Errors.BadParameterError{"The initial data exceeds the compute buffer size"}
        }

        let bytes = Swag.makeSlice(cast(*const u8, data.buffer), data.count * #sizeof(T))
        var result: Buffer!{T}
        result.buffer = try device.createBuffer({size: size, usage: .Storage | .CopyDest | .CopySource}, bytes)
        defer #fail device.destroyBuffer(result.buffer)
        result.entry         = try device.createBufferDescriptor(result.buffer, 0, 0)
        result.count         = count
        result.elements      = {result.entry.index}
        result.constElements = {result.entry.index}
        .buffers.add({result.buffer, result.entry, count, #sizeof(T)})
        return result
    }

    // Releases a buffer and clears `buffer`. Does nothing when it was not created.
    mtd destroyBuffer!{T}(buffer: *Buffer!{T})
    {
        for owned, index in .buffers where owned.buffer == buffer.buffer
        {
            .releaseBuffer(owned)
            .buffers.removeAtOrdered(index)
            break
        }

        deref buffer = {}
    }

    // Gives `buffer` a number of elements, and reports whether it is new and holds zeros.
    //
    // A buffer of this count stays as it is. Use it for a buffer that follows the window, as [[Gpu.Canvas.Context.fitImage]].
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

    // Starts recording a frame for a target that belongs to the canvas's device.
    //
    // The target has one color attachment. The canvas sets the frame size and sampler indices.
    // Set `fromShaderRead` when the preceding commands left a sampled target in `.ShaderRead`,
    // and `toShaderRead` to leave it there for the next consumer when `finish` closes the frame.
    mtd begin(target: TargetHandle, frame: Frame, fromShaderRead = false, toShaderRead = false) fail
    {
        let device = unwrap .device
        let desc = try device.targetDesc(target)
        if desc.colorCount != 1
        {
            fail Errors.BadParameterError{"a canvas target needs one color image"}
        }

        if (fromShaderRead or toShaderRead) and not desc.sampled
        {
            fail Errors.BadParameterError{"a canvas target in ShaderRead must support sampling"}
        }

        .target             = target
        .targetFormat       = desc.format
        .targetSamples      = desc.samples
        .frame              = frame
        .frame.width        = cast(f32, desc.width)
        .frame.height       = cast(f32, desc.height)
        .frame.smooth       = {.samplerDescriptors[0].index}
        .frame.tiled        = {.samplerDescriptors[1].index}
        .frame.nearest      = {.samplerDescriptors[2].index}
        .isDrawn            = false
        .isOpen             = false
        .targetToShaderRead = toShaderRead
        .commands.clear()
        .releaseParameters(device)
        .computeResources.clear()
        if fromShaderRead
        {
            .commands.barrier(Barrier.ofTarget(target, .Color, .ShaderRead, .ColorTarget))
        }
    }

    // Runs a named compute shader once per element or texel of its output.
    //
    // The current shader must have exactly one reflected writable push field, with no atomic
    // accesses to it. The field must bind the canvas's original whole-buffer or level-zero 2D image descriptor,
    // with its allocated element stride or texel format and a matching dimension when reflected.
    // The extent is the buffer's element count or the 2D image's width and height. Give an explicit
    // extent for scatters, reductions, subviews or shaders without complete resource information.
    //
    // The push field carries an index in the current canvas device's table. A reused index or
    // an equal index from another device resolves to the current allocation. Keep the original
    // output alive through completion of the submitted commands. The shader must skip extra
    // invocations at the edges. A rejected call records no work.
    //
    // When the block exceeds the device's push limit, the canvas can use a compiler-generated
    // shader variant that reads the arguments from mapped storage. The buffer lives with the
    // recorded list. See [[Gpu.Canvas.Context.finish]].
    #[Swag.Macro]
    mtd dispatch!{T}(shader: #code, push: T) fail
    {
        try .dispatchOverOutput(Swag.Shader.of!{T, .Compute}(shader), push)
    }

    // Runs a named compute shader with its declared push constant type.
    //
    // The compiler checks the binding in the caller's scope. A reflected storage image in this
    // canvas must have a matching dimension. Use [[Gpu.Canvas.Context.dispatchCode]] for separately
    // selected shader code.
    #[Swag.Macro]
    mtd dispatch!{T}(shader: #code, push: T, width: u32, height: u32 = 1, depth: u32 = 1) fail
    {
        try .dispatchBound(Swag.Shader.of!{T, .Compute}(shader), push, [width, height, depth], named: true)
    }

    // Runs a compute shader once for each cell of a grid of `width` by `height` by `depth`.
    //
    // `push` holds its push constants. Work groups pass the edges of a grid that they do not divide, so the shader
    // skips the cells outside.
    mtd dispatchCode!{T}(shader: *const Swag.ShaderCode, push: T, width: u32, height: u32 = 1, depth: u32 = 1) fail
    {
        try .dispatchBound(shader, push, [width, height, depth], named: false)
    }

    // Draws a named fragment shader over the current target with its declared push constant type.
    //
    // The full-screen vertex stage supplies [[Gpu.Canvas.Point]]. Use [[Gpu.Canvas.Context.drawCode]]
    // when the application selects stages at run time or supplies another vertex shader.
    #[Swag.Macro]
    mtd draw!{T}(fragment: #code, push: T, blend = BlendMode.Opaque, into: maybe *const PlainImage = null,
                 clear: Vector4 = {0, 0, 0, 1}) fail
    {
        let pair = Swag.Shader.link!{T}(cover, fragment)
        try .drawCode({vertex: pair.vertex, fragment: pair.fragment, blend: blend, into: into, clear: clear}, push)
    }

    // Draws triangles in the target or in an image, with `push` as the push constants of both stages.
    //
    // The first draw in the target clears it, and the next ones add to it. A shader does not read the image it draws.
    // Colors of the target are the ones shown, already encoded in sRGB.
    mtd drawCode!{T}(draw: Draw, push: T) fail
    {
        let into     = draw.into
        let pipeline = try .pipelineOf({vertex: draw.vertex orelse Swag.shaderOf(cover),
                                        fragment: draw.fragment,
                                        blend: draw.blend,
                                        format: into ? into.format : .targetFormat,
                                        texture: into != null,
                                        samples: into ? 1 : .targetSamples})
        .computeResources.restore(ref .commands)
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

    // Ends the frame and gives the caller its command list to submit.
    //
    // The list and its parameters remain valid until the next `begin` or `close`. Those calls release
    // the parameter storage. The device retires it after earlier submissions finish.
    mtd finish()->*const CommandList
    {
        .computeResources.restore(ref .commands)
        if not .isDrawn
        {
            .beginWindow({0, 0, 0, 1})
        }

        .endWindow()
        if .targetToShaderRead
        {
            .commands.barrier(Barrier.ofTarget(.target, .Color, .ColorTarget, .ShaderRead))
            .targetToShaderRead = false
        }

        return ref .commands
    }

    // Replaces code and builds affected pipelines before using any of the replacements.
    //
    // The caller keeps each replacement alive until it is replaced or the canvas closes.
    // If a pipeline cannot be built, the previous pipelines and replacements are kept.
    mtd replaceShaders(changes: [..] const ShaderReplacement) fail
        where .edited keeps changes
    {
        var next: Array!{ShaderReplacement}
        next.add(.edited.toSlice())
        for change in changes
        {
            var known = false
            for replacement, index in next where replacement.source == change.source
            {
                next[index] = deref change
                known       = true
                break
            }

            if not known
            {
                next.add(deref change)
            }
        }

        var previous = #move .edited
        .edited = #move next
        defer #fail .edited = #move previous

        let device = unwrap .device
        var built: Array!{struct {index: u64, pipeline: PipelineHandle}}
        defer #fail
        {
            for replacement in built
            {
                device.destroyPipeline(replacement.pipeline)
            }
        }

        for cached, index in .pipelines
        {
            for change in changes
            {
                if change.source == cached.stages.vertex or
                   change.source == cached.stages.fragment or
                   change.source == cached.stages.compute
                {
                    built.add({index, try .createPipeline(cached.stages)})
                    break
                }
            }
        }

        for replacement in built
        {
            let pipeline = ref .pipelines[replacement.index].pipeline
            device.destroyPipeline(deref pipeline)
            deref pipeline = replacement.pipeline
        }
    }
}

private impl Context
{
    mtd beginWindow(clear: Vector4)
    {
        if .isDrawn
        {
            .commands.resumePass(.target)
        }
        else
        {
            .commands.beginPass(.target, clear)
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

    mtd dispatchOverOutput!{T}(shader: *const Swag.ShaderCode, push: T) fail
    {
        let grid = try .outputExtent(.codeOf(shader), ref push)
        try .dispatchBound(shader, push, [grid[0], grid[1], 1], named: true)
    }

    mtd dispatchBound!{T}(shader: *const Swag.ShaderCode, push: T, extent: [3] u32, named: bool) fail
    {
        if extent[0] == 0 or extent[1] == 0 or extent[2] == 0
        {
            return
        }

        let device = unwrap .device
        let capabilities = device.features()
        let logical = .codeOf(shader)
        if named
        {
            try .checkKnownStorageImages(logical, ref push)
        }
        let code = try selectComputeCode(capabilities, logical, #sizeof(T), named)
        let useBuffer = code != logical
        let groups = try checkComputeDispatch(capabilities, code, useBuffer ? #sizeof(u32) : #sizeof(T), extent)

        var parameters: CollectiveBuffer
        defer #fail if parameters.descriptor.isValid() { parameters.release(device) }
        if useBuffer
        {
            parameters = try .storeParameters(ref push)
        }

        let pipeline = try .pipelineOf({compute: shader, parameterBuffer: useBuffer})
        .endWindow()
        let tracked = .resolveComputeAccesses(logical, ref push)
        if tracked
        {
            .computeResources.transition(ref .commands, .computeAccesses.toSlice())
        }
        else
        {
            .computeResources.restore(ref .commands)
            .order(.ShaderRead, .AnyRead, .ShaderWrite)
        }

        if useBuffer
        {
            recordComputeDispatch(ref .commands, pipeline, parameters.descriptor.index, groups)
            .parameterBuffers.add(parameters)
        }
        else
        {
            recordComputeDispatch(ref .commands, pipeline, push, groups)
        }

        if not tracked
        {
            .order(.ShaderWrite, .ShaderWrite, .ShaderRead)
        }
    }

    // A mapped upload buffer avoids enqueueing a device copy for a recording that can be discarded.
    mtd const storeParameters!{T}(push: *const T)->CollectiveBuffer fail
    {
        let device = unwrap .device
        let words = computeParameterWords(push)
        let bytes = Slice.asBytes(words.toSlice())
        let buffer = try device.createBuffer({size: bytes.count, usage: .Storage, memory: .Upload}, [])
        defer #fail device.destroyBuffer(buffer)
        let mapped = try device.mapBuffer(buffer)
        if mapped.count < bytes.count
        {
            fail Errors.InvalidFormatError{"The Canvas parameter buffer mapping is incomplete"}
        }
        Slice.copy(mapped[until bytes.count], bytes)
        try device.flushBuffer(buffer, 0, bytes.count)
        let descriptor = try device.createBufferDescriptor(buffer, 0, bytes.count)
        return {buffer, descriptor}
    }

    mtd releaseParameters(device: IDevice)
    {
        for storage in .parameterBuffers
        {
            storage.release(device)
        }
        .parameterBuffers.clear()
    }

    mtd const outputExtent!{T}(code: *const Swag.ShaderCode, push: *const T)->[2] u32 fail
    {
        if not code.hasResourceInfo or code.constantSize != #sizeof(T)
        {
            fail Errors.BadParameterError{"Canvas output extent requires complete matching shader resource information"}
        }

        var output: maybe *const Swag.Shader.Resource
        for ref resource in code.resources where (resource.access & (Swag.Shader.Access.Write | .Atomic)) != 0
        {
            if output or resource.access & .Atomic
            {
                fail Errors.BadParameterError{"Canvas output extent needs exactly one non-atomic shader output"}
            }
            output = resource
        }
        if not output
        {
            fail Errors.BadParameterError{"Canvas output extent needs a writable shader resource"}
        }

        let resource = unwrap output
        let offset = cast(u64, resource.descriptorOffset)
        if resource.set != 0 or offset + #sizeof(u32) > #sizeof(T)
        {
            fail Errors.BadParameterError{"Canvas output extent needs a descriptor in the bound push constants"}
        }
        let bytes = Swag.makeSlice(cast([*] const u8, push), #sizeof(T))
        let index = Slice.loadAt!{u32}(bytes, offset)
        if resource.kind == .Buffer and resource.binding == 2
        {
            for buffer in .buffers where buffer.entry.index == index
            {
                if buffer.stride != resource.stride
                {
                    fail Errors.BadParameterError{"The Canvas output buffer stride differs from the shader binding"}
                }
                if buffer.count > Swag.U32.Max
                {
                    fail Errors.BadParameterError{"The Canvas output buffer exceeds a 32-bit invocation extent"}
                }
                return [cast(u32, buffer.count), 1]
            }
        }
        else if resource.kind == .Image and resource.binding == 3
        {
            if let image = .findStorageImage(index)
            {
                if not supportsStorageDimension(resource.dimension)
                {
                    fail Errors.BadParameterError{"The Canvas output image dimension differs from the shader binding"}
                }
                if image.format != textureFormatOf(resource.format)
                {
                    fail Errors.BadParameterError{"The Canvas output image format differs from the shader binding"}
                }
                return [image.width, image.height]
            }
        }
        fail Errors.BadParameterError{"Canvas output extent needs the original storage descriptor of a live Canvas resource"}
    }

    mtd const findStorageImage(index: u32)->maybe *const PlainImage
    {
        for ref image in .images where image.storedEntry.index == index and image.storedEntry.isValid()
        {
            return image
        }
        return null
    }

    mtd const checkKnownStorageImages!{T}(code: *const Swag.ShaderCode, push: *const T) fail
    {
        if not code.hasResourceInfo or code.constantSize != #sizeof(T)
        {
            return
        }

        let bytes = Swag.makeSlice(cast([*] const u8, push), #sizeof(T))
        for resource in code.resources where resource.kind == .Image and resource.set == 0 and resource.binding == 3
        {
            if supportsStorageDimension(resource.dimension)
            {
                continue
            }
            let offset = cast(u64, resource.descriptorOffset)
            if offset + #sizeof(u32) <= bytes.count
            {
                let index = Slice.loadAt!{u32}(bytes, offset)
                if .findStorageImage(index)
                {
                    fail Errors.BadParameterError{"The Canvas storage image is 2D and the shader expects a different dimension"}
                }
            }
        }
    }

    // Resolves descriptor indices in the current argument block to whole canvas resources.
    mtd resolveComputeAccesses!{T}(code: *const Swag.Shader.Code, push: *const T)->bool
    {
        .computeAccesses.clear()
        if not code.hasResourceInfo
        {
            return false
        }

        let bytes = Swag.makeSlice(cast([*] const u8, push), #sizeof(T))
        for resource in code.resources
        {
            let offset = cast(u64, resource.descriptorOffset)
            if resource.set != 0 or offset + 4 > code.constantSize or offset + 4 > bytes.count
            {
                return false
            }

            let descriptor = Slice.loadAt!{u32}(bytes, offset)
            let writes = (resource.access & (Swag.Shader.Access.Write | .Atomic)) != 0
            switch resource.kind
            {
            case .Sampler:
                if resource.binding != 1
                {
                    return false
                }

            case .Buffer, .ReadBuffer, .CoherentBuffer:
                if resource.binding != 2 or not .useComputeBuffer(descriptor, writes)
                {
                    return false
                }

            case .Texture, .Image:
                let storage = resource.kind == .Image
                if resource.binding != (storage ? 3 : 0) or not .useComputeImage(descriptor, storage, writes)
                {
                    return false
                }
            }
        }

        return true
    }

    mtd useComputeBuffer(descriptor: u32, writes: bool)->bool
    {
        for buffer in .buffers where buffer.entry.index == descriptor
        {
            .computeAccesses.add(writes ? ComputeAccess.write(buffer.buffer) : ComputeAccess.read(buffer.buffer))
            return true
        }

        return false
    }

    mtd useComputeImage(descriptor: u32, storage, writes: bool)->bool
    {
        for image in .images
        {
            let entry = storage ? image.storedEntry : image.sampledEntry
            if entry.index == descriptor
            {
                .computeAccesses.add(writes ? ComputeAccess.write(image.texture) : ComputeAccess.read(image.texture))
                return true
            }
        }

        return false
    }

    // Moves every image and buffer of the canvas between two steps, so that no shader says what it uses.
    mtd order(images, buffers, after: ResourceState)
    {
        for image in .images
        {
            .commands.barrier(Barrier.ofTexture(image.texture, images, after))
        }

        for buffer in .buffers
        {
            .commands.barrier(Barrier.ofBuffer(buffer.buffer, buffers, after == .ShaderRead ? .AnyRead : after))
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
               made.parameterBuffer == stages.parameterBuffer and
               made.blend == stages.blend and
               made.format == stages.format and
               made.texture == stages.texture and
               made.samples == stages.samples
            {
                return cached.pipeline
            }
        }

        let pipeline = try .createPipeline(stages)
        .pipelines.add({stages, pipeline})
        if let observer = .onShader
        {
            for shader in [stages.vertex, stages.fragment, stages.compute] where shader != null
            {
                observer(shader)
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
            let logical = .codeOf(compute)
            if stages.parameterBuffer
            {
                if let lowered = logical.parameterVariant
                {
                    return try device.createComputePipeline({shaders: {compute: lowered}})
                }
                fail Errors.BadParameterError{"The Canvas shader has no equivalent storage parameter variant"}
            }
            return try device.createComputePipeline({shaders: {compute: logical}})
        }

        return try device.createPipeline({shaders: {vertex: .codeOf(unwrap stages.vertex), fragment: .codeOf(unwrap stages.fragment)},
                                          cullMode: .None,
                                          depthTest: false,
                                          blend: stages.blend,
                                          attachments: {color: stages.format, samples: stages.samples, depth: not stages.texture}})
    }

    // Returns the code that a shader of the program has now: its own, or the one that the script got since.
    mtd const codeOf(shader: *const Swag.ShaderCode)->*const Swag.ShaderCode
    {
        for edited in .edited where edited.source == shader
        {
            return edited.code
        }

        return shader
    }

    mtd releaseImage(image: PlainImage)
    {
        let device = unwrap .device
        device.destroyDescriptor(image.sampledEntry)
        device.destroyDescriptor(image.storedEntry)
        device.destroyTexture(image.texture)
    }

    mtd releaseBuffer(buffer: BufferStorage)
    {
        let device = unwrap .device
        device.destroyDescriptor(buffer.entry)
        device.destroyBuffer(buffer.buffer)
    }
}
