#global internal

using Core

// Runs a compute stage of Prism alone on the CPU device, which refuses what a shader leaves undefined, and keeps what it writes.
//
// `T` is the push constants of the pipeline, and `place` gives them the descriptors: those of the buffers in the order of
// [[add]], then those of the textures, those of the images of [[addImage]], and the one of a linear sampler that keeps the edge.
#[Swag.NoCopy]
struct StageTrial
{
    results:  Array!{Array!{u8}}     // What each buffer holds after the run, then each image
    contents: Array!{Array!{u8}}
    textures:   Array!{TextureDesc}
    images:     Array!{TextureDesc}     // Written
    pixels:     Array!{Array!{u8}}
    starts:     Array!{Array!{u8}}     // What each image holds before the run, or nothing
    links:      Array!{ShaderLink}
    device:   maybe *CpuDevice     // Runs the stage there, for one that reads what a renderer has prepared
}

// A word of a buffer that holds the descriptor of another resource.
struct ShaderLink
{
    buffer, word, table: u32     // `table` counts as [[StageTrial.run]] gives the descriptors
}

// What a run of a pipeline reads and writes, and the descriptors that [[StageTrial.run]] gives.
struct ShaderWork
{
    buffers: Array!{BufferHandle}
    images:  Array!{TextureHandle}
    tables:  Array!{u32}
}

impl StageTrial
{
    // Descriptor of the sampler, for the buffers that name it.
    const SamplerIndex = 1_u32

    // Adds a buffer that starts with `values`.
    mtd add!{T}(values: [..] const T)
    {
        .contents.add(copyOf(values))
    }

    // Adds a texture without other levels.
    mtd addTexture!{T}(width, height: u32, format: TextureFormat, values: [..] const T)
    {
        .textures.add({width: width, height: height, format: format, mipmaps: false})
        .pixels.add(copyOf(values))
    }

    // Adds a texture of which `values` holds every level, the largest first.
    mtd addLevels!{T}(width, height, levels: u32, format: TextureFormat, values: [..] const T)
    {
        .textures.add({width: width, height: height, format: format, mipmaps: false, levels: levels})
        .pixels.add(copyOf(values))
    }

    // Adds a texture of `depth` slices.
    mtd addVolume!{T}(width, height, depth: u32, format: TextureFormat, values: [..] const T)
    {
        .textures.add({width: width, height: height, depth: depth, dimension: .Texture3D, format: format, mipmaps: false})
        .pixels.add(copyOf(values))
    }

    // Adds an image of `depth` slices that the shader writes.
    mtd addVolumeImage(width, height, depth: u32, format: TextureFormat)
    {
        .starts.add(copyOf!{u8}([]))
        .images.add({width: width, height: height, depth: depth, dimension: .Texture3D, format: format, mipmaps: false, storage: true})
    }

    // Adds an image that the shader writes.
    mtd addImage(width, height: u32, format: TextureFormat, bytes: [..] const u8 = [])
    {
        .starts.add(copyOf(bytes))
        .images.add({width: width, height: height, format: format, mipmaps: false, storage: true})
    }

    private func copyOf!{T}(values: [..] const T)->Array!{u8}
    {
        var result: #returntype
        result.add(Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(T)))
        return result
    }

    // Adds a buffer of zeros.
    mtd addEmpty(size: u64)
    {
        var zeros: Array!{u8}
        zeros.resize(size)
        .contents.add(#move zeros)
    }

    // Creates the buffers, the textures and the images of a run on `gpu`.
    mtd const createWork(gpu: IDevice)->ShaderWork
    {
        var result: #returntype
        for ref bytes in .contents
        {
            let buffer = expect gpu.createBuffer(BufferDesc{size: bytes.count, usage: .Storage, memory: .Upload}, bytes.toSlice())
            result.buffers.add(buffer)
            result.tables.add((expect gpu.createBufferDescriptor(buffer, 0, 0)).index)
        }

        for desc, i in .textures
        {
            if desc.levels <= 1 and desc.dimension != .Texture3D
            {
                result.tables.add((expect gpu.createTextureDescriptor(expect gpu.createTexture(desc, .pixels[i].toSlice()))).index)
                continue
            }

            let texture = expect gpu.createTexture(desc, [])
            var first   = 0_u64
            for level in Swag.max(desc.levels, 1)
            {
                let size = desc.format.bytesPerTexel() * cast(u64, Swag.max(desc.width >> level, 1)) * Swag.max(desc.height >> level, 1)
                for slice in desc.depth
                {
                    expect gpu.writeTexture({texture: texture, level: level, layer: slice}, .pixels[i].toSlice()[first until first + size])
                    first += size
                }
            }

            result.tables.add((expect gpu.createTextureDescriptor(texture)).index)
        }

        for desc, i in .images
        {
            let image = expect gpu.createTexture(desc, .starts[i].toSlice())
            result.images.add(image)
            result.tables.add((expect gpu.createStorageTextureDescriptor(image, 0)).index)
        }

        let sampler = expect gpu.createSampler({magFilter: .Linear, minFilter: .Linear, mipFilter: .None, addressU: .ClampToEdge, addressV: .ClampToEdge})
        result.tables.add((expect gpu.createSamplerDescriptor(sampler)).index)
        Swag.require(.device != null or result.tables.back() == SamplerIndex)

        for link in .links
        {
            let mapped = expect gpu.mapBuffer(result.buffers[link.buffer])
            cast([*] u32, mapped.buffer)[link.word] = result.tables[link.table]
        }

        return result
    }

    // Dispatches a pipeline, and keeps every buffer and every image.
    mtd run!{T}(shaders: ShaderSources, push: T, place: func||(*T, [..] const u32), groups: [3] u32 = [1, 1, 1])
    {
        let shared = .device
        let device = shared != null ? shared : openStageDevice()
        defer
        {
            if shared == null
            {
                CpuDevice.close(device)
            }
        }

        let gpu: IDevice = device
        let work         = .createWork(gpu)
        var constants    = push
        place(ref constants, work.tables.toSlice())
        var list: CommandList
        list.setPipeline(expect gpu.createComputePipeline({shaders: shaders, pushConstantBytes: cast(u32, #sizeof(T))}))
        list.setPushConstants(constants)
        list.dispatch(groups[0], groups[1], groups[2])
        discard expect submitList(gpu, ref list)
        .keepBuffers(gpu, ref work)
        for image, i in work.images
        {
            var bytes: Array!{u8}
            for slice in .images[i].dimension == .Texture3D ? .images[i].depth : 1
            {
                expect gpu.readTextureBytes({texture: image, layer: slice}, ref bytes)
            }

            .keepTexels(#move bytes, .images[i].format)
        }

        .requireWritten(shaders.name)
    }

    // Keeps what the buffers of a run hold.
    mtd keepBuffers(gpu: IDevice, work: *const ShaderWork)
    {
        for buffer, i in work.buffers
        {
            let mapped = expect gpu.mapBuffer(buffer)
            var bytes: Array!{u8}
            bytes.add(Swag.makeSlice(cast([*] const u8, mapped.buffer), .contents[i].count))
            .results.add(#move bytes)
        }
    }

    // Keeps texels, those of half floats as floats of 32 bits. A texel that is not a number is a mistake.
    mtd keepTexels(bytes: #move Array!{u8}, format: TextureFormat)
    {
        var floats: Array!{f32}
        if format == .Rgba16Float or format == .Rg16Float or format == .R16Float
        {
            for half in Swag.makeSlice(cast([*] const u16, bytes.toSlice().buffer), bytes.count / 2)
            {
                floats.add(Gpu.halfToFloat(half))
            }

            requireNumbers(floats.toSlice())
            .results.add(copyOf(floats.toSlice()))
            return
        }

        .results.add(#move bytes)
    }

    private func requireNumbers(floats: [..] const f32)
    {
        for value, i in floats
        {
            Swag.require(value == value, Format.toString("float % of an image is not a number", i))
        }
    }

    // Requires that the run changes a buffer or an image.
    private mtd const requireWritten(name: string)
    {
        for ref bytes, i in .results
        {
            if i >= .contents.count
            {
                // The start of an image can have another format.
                let start = ref .starts[i - .contents.count]
                if start.count == bytes.count and Swag.memcmp(bytes.toSlice().buffer, start.toSlice().buffer, bytes.count) != 0
                {
                    return
                }

                for byte in deref bytes where byte and start.count != bytes.count
                {
                    return
                }
            }
            else if Swag.memcmp(bytes.toSlice().buffer, .contents[i].toSlice().buffer, bytes.count) != 0
            {
                return
            }
        }

        Swag.require(false, Format.toString("% writes nothing", name))
    }
}

// Opens a device that checks the shaders.
func openStageDevice(rayQuery: bool = false)->*CpuDevice
{
    return expect Prism.openCpuDevice({heapSize: 4 * 1024 * 1024 * 1024, cacheDirectory: testShaderDirectory(), checkShaders: testShaderChecks(), rayQuery: rayQuery})
}
