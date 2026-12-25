#global internal

using Core

// Runs the same work with the shaders of Prism in GLSL and in Swag, on the CPU device, to compare what they write.
//
// `T` is the push constants of the pipeline, and `place` gives them the descriptors of the buffers of [[add]], in the same order.
#[Swag.NoCopy]
struct ShaderTwins
{
    glsl, swag: Array!{Array!{u8}}     // What each buffer holds after each run, one run after the other
    contents:   Array!{Array!{u8}}
}

impl ShaderTwins
{
    // Adds a buffer that starts with `values`.
    mtd add!{T}(values: [..] const T)
    {
        var copy: Array!{u8}
        copy.add(Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(T)))
        .contents.add(#move copy)
    }

    // Adds a buffer of zeros.
    mtd addEmpty(size: u64)
    {
        var zeros: Array!{u8}
        zeros.resize(size)
        .contents.add(#move zeros)
    }

    // Dispatches a pipeline in both languages, and compares every byte of every buffer.
    mtd compare!{T}(shaders: ShaderSources, push: T, place: func||(*T, [..] const u32), groups: [3] u32 = [1, 1, 1])
    {
        for language in [ShaderLanguage.Glsl, .Swag]
        {
            let device = expect CpuDevice.open({cacheDirectory: testShaderDirectory(), checkShaders: true, shaderLanguage: language})
            defer CpuDevice.close(device)
            let gpu: IDevice = device
            let isSwag       = isSwagStage(shaders.text(.Compute, language))
            Swag.require(isSwag == (language == .Swag), "the shader is not in the two languages")

            var buffers: Array!{BufferHandle}
            var tables:  Array!{u32}
            for ref bytes in .contents
            {
                let buffer = expect gpu.createBuffer(BufferDesc{size: bytes.count, usage: .Storage, memory: .Upload}, bytes.toSlice())
                buffers.add(buffer)
                tables.add((expect gpu.createBufferDescriptor(buffer, 0, 0)).index)
            }

            var constants = push
            place(ref constants, tables.toSlice())
            var list: CommandList
            list.setPipeline(expect gpu.createComputePipeline({shaders: shaders, pushConstantBytes: cast(u32, #sizeof(T))}))
            list.setPushConstants(constants)
            list.dispatch(groups[0], groups[1], groups[2])
            discard expect submitList(gpu, ref list)
            for buffer, i in buffers
            {
                let mapped = expect gpu.mapBuffer(buffer)
                var bytes: Array!{u8}
                bytes.add(Swag.makeSlice(cast([*] const u8, mapped.buffer), .contents[i].count))
                if isSwag
                {
                    .swag.add(#move bytes)
                }
                else
                {
                    .glsl.add(#move bytes)
                }
            }
        }

        for ref bytes, i in .glsl
        {
            Swag.require(Memory.compare(bytes.toSlice().buffer, .swag[i].toSlice().buffer, bytes.count) == 0, "the two languages do not write the same bytes")
        }
    }
}
