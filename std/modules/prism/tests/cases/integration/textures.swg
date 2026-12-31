#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Writes the face index in red, the level size in green and the fragment row in blue.
const FaceFragment = #run testStage("paintRow", """
    struct RowPush
    {
        color: F32x4
    }

    #[Swag.Shader.Fragment]
    func paintRow(push: RowPush)->F32x4 => [push.color.x, push.color.y, Swag.Shader.fragmentPosition().y, 1]
    """)

// Push constants of the sampling shader: the table entries of the texture and of its sampler.
struct SampleConstants
{
    texture: u32
    sampler: u32
}

// Reads one texture at a texture coordinate given per fragment column.
const SampleFragment = #run testStage("sampleColumn", """
    struct ColumnPush
    {
        texture: u32
        sampler: u32
    }

    #[Swag.Shader.Fragment]
    func sampleColumn(push: ColumnPush)->F32x4
    {
        return sampleTexture(push.texture, push.sampler, [(Swag.Shader.fragmentPosition().x - 0.5) * 0.5 - 0.25, 0.5])
    }
    """)

// A 2D float texture reads back what was written, level by level, first row first.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let texture = expect gpu.createTexture({width: 4, height: 2, format: .Rgba32Float, levels: 2}, [])
    defer gpu.destroyTexture(texture)

    var texels: [32] f32
    for index in 8
    {
        texels[index * 4]     = cast(f32, index)
        texels[index * 4 + 1] = -1.5
        texels[index * 4 + 2] = 1000.25
        texels[index * 4 + 3] = 0.5
    }

    expect gpu.writeTexture({texture}, bytesOf(texels))
    let readback = expect gpu.readTextureTexels({texture})
    Swag.require(readback.width == 4 and readback.height == 2 and readback.format == .Rgba32Float)
    Swag.require(readback.bytes.toSlice() == bytesOf(texels))
    let level0 = expect Prism.readTexture(gpu, {texture})
    Swag.require(level0.width == 4 and level0.height == 2 and level0.pixelFormat == .RGBAF32)
    requireTexel(level0, 1, 0, {1, -1.5, 1000.25, 0.5})
    requireTexel(level0, 2, 1, {6, -1.5, 1000.25, 0.5})

    // Level one is two by one texels.
    let small: [8] f32 = [7, 8, 9, 10, 11, 12, 13, 14]
    expect gpu.writeTexture({texture, level: 1}, bytesOf(small))
    let level1 = expect Prism.readTexture(gpu, {texture, level: 1})
    Swag.require(level1.width == 2 and level1.height == 1)
    requireTexel(level1, 1, 0, {11, 12, 13, 14})

    // A view past the last level, or pixels of the wrong size, fail.
    requireError(try Prism.readTexture(gpu, {texture, level: 2}))
    requireError(try gpu.writeTexture({texture, level: 1}, bytesOf(small)[0 until 16]))
}

// Texture passes draw into every face and level of a renderable cube, which then builds its mips.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let cube = expect gpu.createTexture({width: 8, height: 8, format: .Rgba16Float, dimension: .Cube, renderable: true}, [])
    defer gpu.destroyTexture(cube)

    let pipeline = expect gpu.createPipeline({shaders: {CoverScreenSwag, FaceFragment, name: "test.FaceFragment"}, pushConstantBytes: cast(u32, #sizeof(Vector4)), cullMode: .None, depthTest: false})
    defer gpu.destroyPipeline(pipeline)

    var commands: CommandList
    commands.barrier(Barrier.ofTexture(cube, .ShaderRead, .ColorTarget))
    for level in 2
    {
        for face in 6
        {
            commands.beginTexturePass({cube, level, face}, {9, 9, 9, 9})
            commands.setPipeline(pipeline)
            commands.setPushConstants(Vector4{cast(f32, face), cast(f32, 8 >> level), 0, 0})
            commands.draw(3)
            commands.endPass()
        }
    }

    commands.barrier(Barrier.ofTexture(cube, .ColorTarget, .ShaderRead))
    discard expect submitList(gpu, ref commands)
    for level in 2
    {
        for face in 6
        {
            let image = expect Prism.readTexture(gpu, {cube, level, face})
            Swag.require(image.width == 8 >> level)
            requireTexel(image, 1, 0, {cast(f32, face), cast(f32, 8 >> level), 0.5, 1})
            requireTexel(image, 0, 2, {cast(f32, face), cast(f32, 8 >> level), 2.5, 1})
        }
    }

    // Built mips average the first level: every face of the 1-texel level keeps its face index.
    commands.clear()
    commands.barrier(Barrier.ofTexture(cube, .ShaderRead, .CopyDest))
    commands.generateMipmaps(cube)
    commands.barrier(Barrier.ofTexture(cube, .CopyDest, .ShaderRead))
    discard expect submitList(gpu, ref commands)
    for face in 6
    {
        let image = expect Prism.readTexture(gpu, {cube, level: 3, face: face})
        Swag.require(image.width == 1)
        Swag.require(texelAt(image, 0, 0).x == cast(f32, face))
    }

    // A face past the sixth, and a texture that is not renderable, fail at submission.
    commands.clear()
    commands.beginTexturePass({cube, face: 6}, {})
    commands.endPass()
    Swag.require(failsToSubmit(gpu, ref commands))

    let plain = expect gpu.createTexture({width: 2, height: 2, format: .Rgba32Float, mipmaps: false}, [])
    defer gpu.destroyTexture(plain)
    commands.clear()
    commands.beginTexturePass({plain}, {})
    commands.endPass()
    Swag.require(failsToSubmit(gpu, ref commands))
}

// A sampler sets the wrap mode and filter of the texture it is read with.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    // A two-texel row, 0 then 1, sampled at u = -0.25, 0.25, 0.75 and 1.25 by four columns.
    let row: [8] f32 = [0, 0, 0, 1, 1, 1, 1, 1]
    let image        = expect gpu.createTexture({width: 2, height: 1, format: .Rgba32Float, mipmaps: false}, bytesOf(row))
    let entry        = expect gpu.createTextureDescriptor(image)
    let output       = expect gpu.createTexture({width: 4, height: 1, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer
    {
        gpu.destroyTexture(output)
        gpu.destroyDescriptor(entry)
        gpu.destroyTexture(image)
    }

    let pipeline = expect gpu.createPipeline({shaders: {CoverScreenSwag, SampleFragment, name: "test.SampleFragment"}, pushConstantBytes: cast(u32, #sizeof(SampleConstants)), cullMode: .None, depthTest: false})
    defer gpu.destroyPipeline(pipeline)

    func sampleRow(gpu: IDevice, pipeline: PipelineHandle, image: Descriptor, output: TextureHandle, sampler: Descriptor)->[4] f32
    {
        var commands: CommandList
        commands.barrier(Barrier.ofTexture(output, .ShaderRead, .ColorTarget))
        commands.beginTexturePass({output}, {})
        commands.setPipeline(pipeline)
        commands.setPushConstants(SampleConstants{image.index, sampler.index})
        commands.draw(3)
        commands.endPass()
        commands.barrier(Barrier.ofTexture(output, .ColorTarget, .ShaderRead))
        discard expect submitList(gpu, ref commands)
        let result = expect Prism.readTexture(gpu, {output})
        return [texelAt(result, 0, 0).x, texelAt(result, 1, 0).x, texelAt(result, 2, 0).x, texelAt(result, 3, 0).x]
    }

    func requireRow(actual, expected: [4] f32)
    {
        for index in 4
        {
            Swag.require(Math.isEqualEpsilon(actual[index], expected[index], Tolerance))
        }
    }

    let descs: [3] SamplerDesc = [{magFilter: .Nearest, minFilter: .Nearest, mipFilter: .None},
                                  {addressU: .MirroredRepeat, magFilter: .Nearest, minFilter: .Nearest, mipFilter: .None},
                                  {addressU: .ClampToEdge, mipFilter: .None, maxAnisotropy: 16}]
    var samplers: [3] SamplerHandle
    var entries:  [3] Descriptor
    for index in 3
    {
        samplers[index] = expect gpu.createSampler(descs[index])
        entries[index]  = expect gpu.createSamplerDescriptor(samplers[index])
    }

    defer
    {
        for index in 3
        {
            gpu.destroyDescriptor(entries[index])
            gpu.destroySampler(samplers[index])
        }
    }

    // Nearest and repeated, nearest and mirrored, linear and clamped.
    requireRow(sampleRow(gpu, pipeline, entry, output, entries[0]), [1, 0, 1, 0])
    requireRow(sampleRow(gpu, pipeline, entry, output, entries[1]), [0, 0, 1, 1])
    requireRow(sampleRow(gpu, pipeline, entry, output, entries[2]), [0, 0, 1, 1])

    // The null entry of the sampler table repeats; the samples fall on texel centers, where
    // linear filtering reads one texel.
    requireRow(sampleRow(gpu, pipeline, entry, output, {}), [1, 0, 1, 0])
}
