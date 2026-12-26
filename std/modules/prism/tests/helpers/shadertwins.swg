#global internal

using Core

// Runs the same work with the shaders of Prism in GLSL and in Swag, on the CPU device, to compare what they write.
//
// `T` is the push constants of the pipeline, and `place` gives them the descriptors: those of the buffers in the order of
// [[add]], then those of the textures, those of the images of [[addImage]], and the one of a linear sampler that keeps the edge.
#[Swag.NoCopy]
struct ShaderTwins
{
    glsl, swag: Array!{Array!{u8}}     // What each buffer holds after each run, one run after the other
    contents:   Array!{Array!{u8}}
    textures:   Array!{TextureDesc}
    images:     Array!{TextureDesc}     // Written, and compared after the buffers
    pixels:     Array!{Array!{u8}}
    starts:     Array!{Array!{u8}}     // What each image holds before the run, or nothing
    links:      Array!{ShaderLink}
    device:     maybe *CpuDevice     // Runs both languages there, for a shader that reads what a renderer has prepared. It must be open for Swag
    skipped:    u32      // Bits of the buffers that are not compared: what they hold depends on the order of the writes
    isMean:     bool     // Compares the means of the images instead of their texels
    list:       u32      // Buffer of records of 16 bytes that groups add in any order after the first one, plus one
    records:    u32      // Buffer that holds integers beside its floats, plus one: only words that look like a float can differ
    strays:     u32      // Floats of a buffer that can differ by more: a ray that grazes an edge goes either way
    tolerance:  f32      // When it is not zero, the buffers hold floats that can differ by this share of the largest one
}

// A word of a buffer that holds the descriptor of another resource.
struct ShaderLink
{
    buffer, word, table: u32     // `table` counts as [[ShaderTwins.compare]] gives the descriptors
}

// What a run of a pipeline reads and writes, and the descriptors that [[ShaderTwins.compare]] gives.
struct ShaderWork
{
    buffers: Array!{BufferHandle}
    images:  Array!{TextureHandle}
    tables:  Array!{u32}
}

impl ShaderTwins
{
    private const Unbounded = 1e5_f32     // From that size, a float is not a measure of the scene.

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

    // Dispatches a pipeline in both languages, and compares every byte of every buffer.
    mtd compare!{T}(shaders: ShaderSources, push: T, place: func||(*T, [..] const u32), groups: [3] u32 = [1, 1, 1])
    {
        for language in [ShaderLanguage.Glsl, .Swag]
        {
            let shared = .device
            let device = shared != null ? shared : expect CpuDevice.open({cacheDirectory: testShaderDirectory(), checkShaders: true, shaderLanguage: language})
            defer
            {
                if shared == null
                {
                    CpuDevice.close(device)
                }
            }

            let gpu: IDevice = device
            let isSwag       = isSwagStage(shaders.text(.Compute, language))
            Swag.require(isSwag == (language == .Swag), "the shader is not in the two languages")
            var sources = shaders
            if not isSwag
            {
                sources.swagCompute = ""
            }

            let work      = .createWork(gpu)
            var constants = push
            place(ref constants, work.tables.toSlice())
            var list: CommandList
            list.setPipeline(expect gpu.createComputePipeline({shaders: sources, pushConstantBytes: cast(u32, #sizeof(T))}))
            list.setPushConstants(constants)
            list.dispatch(groups[0], groups[1], groups[2])
            discard expect submitList(gpu, ref list)
            for buffer, i in work.buffers
            {
                let mapped = expect gpu.mapBuffer(buffer)
                var bytes: Array!{u8}
                bytes.add(Swag.makeSlice(cast([*] const u8, mapped.buffer), .contents[i].count))
                if .list == i + 1
                {
                    let records = Swag.makeSlice(cast([*] Shading.ReflectionMiss, bytes.toSlice().buffer), bytes.count / 16)
                    Slice.sort(records[1 until records.count], func(a, b) => a.cell <=> b.cell)
                }

                .keep(#move bytes, isSwag)
            }

            for image, i in work.images
            {
                var bytes: Array!{u8}
                for slice in .images[i].dimension == .Texture3D ? .images[i].depth : 1
                {
                    expect gpu.readTextureBytes({texture: image, layer: slice}, ref bytes)
                }

                .keepTexels(#move bytes, .images[i].format, isSwag)
            }
        }

        .compareRuns()
    }

    // Compares what the two runs kept.
    mtd compareRuns()
    {
        for i in .glsl.count where i >= 32 or (.skipped & (1_u32 << cast(u32, i))) == 0
        {
            if .isMean and i >= .contents.count
            {
                .compareMeans(i)
            }
            else
            {
                .compareBuffer(i)
            }
        }
    }

    // Compares a screen-space pass, from the GLSL that follows what they share.
    mtd compareScreen!{T}(name, glsl: string, push: T, place: func||(*T, [..] const u32), groups: [3] u32 = [1, 1, 1], defines: string = "")
    {
        let text = ScreenSpaceLighting.source(glsl, defines)
        .compare!{T}({glslCompute: text, swagCompute: ScreenSpaceLighting.swagOf(name, defines), name: name}, push, place, groups)
    }

    // Keeps texels, of which the comparison is made on floats of 32 bits.
    mtd keepTexels(bytes: #move Array!{u8}, format: TextureFormat, isSwag: bool)
    {
        if format != .Rgba16Float and format != .Rg16Float and format != .R16Float
        {
            .keep(#move bytes, isSwag)
            return
        }

        var floats: Array!{f32}
        for half in Swag.makeSlice(cast([*] const u16, bytes.toSlice().buffer), bytes.count / 2)
        {
            floats.add(halfToFloat(half))
        }

        .keep(copyOf(floats.toSlice()), isSwag)
    }

    mtd keep(bytes: #move Array!{u8}, isSwag: bool)
    {
        if isSwag
        {
            .swag.add(#move bytes)
        }
        else
        {
            .glsl.add(#move bytes)
        }
    }

    // Compares the mean of each channel of an image of four.
    private mtd const compareMeans(index: u64)
    {
        let count  = .glsl[index].count / 4
        let floats = cast([*] const f32, .glsl[index].toSlice().buffer)
        let others = cast([*] const f32, .swag[index].toSlice().buffer)
        for channel in 4_u64
        {
            var left, right, size: f32
            for i in count / 4
            {
                left  += floats[i * 4 + channel] * 4 / cast(f32, count)
                right += others[i * 4 + channel] * 4 / cast(f32, count)
                size  += Math.abs(floats[i * 4 + channel]) * 4 / cast(f32, count)
            }

            Swag.require(Math.abs(left - right) <= Math.max(size, 0.1) * 0.05, Format.toString("the mean of the channel % of the buffer % is % in GLSL, % in Swag", channel, index, left, right))
        }
    }

    mtd const compareBuffer(index: u64)
    {
        let left  = .glsl[index].toSlice()
        let right = .swag[index].toSlice()
        if .tolerance == 0
        {
            let words = cast([*] const u32, left.buffer)
            let twins = cast([*] const u32, right.buffer)
            for i in left.count / 4 where words[i] != twins[i]
            {
                Swag.require(false, Format.toString("word % of the buffer %: % in GLSL, % in Swag", i, index, words[i], twins[i]))
            }

            return
        }

        let count   = left.count / 4
        let floats  = cast([*] const f32, left.buffer)
        let others  = cast([*] const f32, right.buffer)
        var largest = 0.0_f32
        for i in count
        {
            // The distance of a ray that meets nothing, or an integer, would hide every error of the others.
            let size = Math.abs(floats[i])
            largest = size < Unbounded ? Math.max(largest, size) : largest
        }

        // A small integer is a tiny float, and a negative one is none.
        if .records == index + 1
        {
            for i in count where cast #bit (u32, floats[i]) != cast #bit (u32, others[i])
            {
                let size = Math.abs(floats[i])
                Swag.require(size > 1e-9 and
                             size < 1e9 and
                             Math.abs(floats[i] - others[i]) <= Math.max(size, 1e-3) * .tolerance,
                             Format.toString("word % of the buffer %: % in GLSL, % in Swag", i, index, cast #bit (u32, floats[i]), cast #bit (u32, others[i])))
            }

            return
        }

        // Integers are among the floats: the same bits are always right.
        var wrong, first: u64
        for i in count where cast #bit (u32, floats[i]) != cast #bit (u32, others[i])
        {
            // The first one, and how many there are.
            let size = Math.abs(floats[i])
            if not (Math.abs(floats[i] - others[i]) <= (size < Unbounded ? largest : size) * .tolerance)
            {
                wrong += 1
                first = wrong == 1 ? i : first
            }
        }

        Swag.require(wrong <= .strays, Format.toString("% floats of the buffer % differ, the first one is %: % in GLSL, % in Swag", wrong, index, first, floats[first], others[first]))
    }
}
