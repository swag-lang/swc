#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

const FullScreenVertex = """
    #version 450
    void main() { gl_Position = vec4(vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2) * 2.0 - 1.0, 0.0, 1.0); }
    """

// Writes the face index in red, the level size in green and the fragment row in blue.
const FaceFragment = """
    #version 450
    layout(std140) uniform Paint { vec4 color; };
    out vec4 fragment;
    void main() { fragment = vec4(color.x, color.y, gl_FragCoord.y, 1.0); }
    """

// Reads one texture at a texture coordinate given per fragment column.
const SampleFragment = """
    #version 450
    uniform sampler2D image;
    out vec4 fragment;
    void main() { fragment = textureLod(image, vec2((gl_FragCoord.x - 0.5) * 0.5 - 0.25, 0.5), 0.0); }
    """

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
    let level0 = expect gpu.readTexture({texture})
    Swag.require(level0.width == 4 and level0.height == 2 and level0.pixelFormat == .RGBAF32)
    requireTexel(level0, 1, 0, {1, -1.5, 1000.25, 0.5})
    requireTexel(level0, 2, 1, {6, -1.5, 1000.25, 0.5})

    // Level one is two by one texels.
    let small: [8] f32 = [7, 8, 9, 10, 11, 12, 13, 14]
    expect gpu.writeTexture({texture, level: 1}, bytesOf(small))
    let level1 = expect gpu.readTexture({texture, level: 1})
    Swag.require(level1.width == 2 and level1.height == 1)
    requireTexel(level1, 1, 0, {11, 12, 13, 14})

    // A view past the last level, or pixels of the wrong size, fail.
    var missingLevel: Swag.Error
    discard catch gpu.readTexture({texture, level: 2}) into missingLevel
    Swag.require(missingLevel.value() != null)
    var wrongSize: Swag.Error
    discard catch gpu.writeTexture({texture, level: 1}, bytesOf(small)[0 until 16]) into wrongSize
    Swag.require(wrongSize.value() != null)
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

    let blocks: [1] string = ["Paint"]
    let pipeline = expect gpu.createPipeline({shaders: {FullScreenVertex, FaceFragment}, uniformBlocks: blocks, cullMode: .None, depthTest: false})
    defer gpu.destroyPipeline(pipeline)

    var commands: CommandList
    for level in 2
    {
        for face in 6
        {
            commands.beginTexturePass({cube, level, face}, {9, 9, 9, 9})
            commands.setPipeline(pipeline)
            commands.setUniforms(0, Vector4{cast(f32, face), cast(f32, 8 >> level), 0, 0})
            commands.draw(3)
            commands.endPass()
        }
    }

    discard expect submitList(gpu, ref commands)
    for level in 2
    {
        for face in 6
        {
            let image = expect gpu.readTexture({cube, level, face})
            Swag.require(image.width == 8 >> level)
            requireTexel(image, 1, 0, {cast(f32, face), cast(f32, 8 >> level), 0.5, 1})
            requireTexel(image, 0, 2, {cast(f32, face), cast(f32, 8 >> level), 2.5, 1})
        }
    }

    // Built mips average the first level: every face of the 1-texel level keeps its face index.
    commands.clear()
    commands.generateMipmaps(cube)
    discard expect submitList(gpu, ref commands)
    for face in 6
    {
        let image = expect gpu.readTexture({cube, level: 3, face: face})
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

// A sampler sets the wrap mode and filter of the texture it is bound with.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    // A two-texel row, 0 then 1, sampled at u = -0.25, 0.25, 0.75 and 1.25 by four columns.
    let row: [8] f32 = [0, 0, 0, 1, 1, 1, 1, 1]
    let image        = expect gpu.createTexture({width: 2, height: 1, format: .Rgba32Float, mipmaps: false}, bytesOf(row))
    defer gpu.destroyTexture(image)
    let output = expect gpu.createTexture({width: 4, height: 1, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)

    let samplerNames: [1] string = ["image"]
    let pipeline = expect gpu.createPipeline({shaders: {FullScreenVertex, SampleFragment}, samplers: samplerNames, cullMode: .None, depthTest: false})
    defer gpu.destroyPipeline(pipeline)

    func sampleRow(gpu: IDevice, pipeline: PipelineHandle, image, output: TextureHandle, sampler: SamplerHandle)->[4] f32
    {
        var commands: CommandList
        commands.beginTexturePass({output}, {})
        commands.setPipeline(pipeline)
        commands.setTexture(0, image, sampler)
        commands.draw(3)
        commands.endPass()
        discard expect submitList(gpu, ref commands)
        let result = expect gpu.readTexture({output})
        return [texelAt(result, 0, 0).x, texelAt(result, 1, 0).x, texelAt(result, 2, 0).x, texelAt(result, 3, 0).x]
    }

    func requireRow(actual, expected: [4] f32)
    {
        for index in 4
        {
            Swag.require(Math.isEqualEpsilon(actual[index], expected[index], Tolerance))
        }
    }

    let nearestRepeat = expect gpu.createSampler({magFilter: .Nearest, minFilter: .Nearest, mipFilter: .None})
    let nearestMirror = expect gpu.createSampler({addressU: .MirroredRepeat, magFilter: .Nearest, minFilter: .Nearest, mipFilter: .None})
    let linearClamp   = expect gpu.createSampler({addressU: .ClampToEdge, mipFilter: .None, maxAnisotropy: 16})
    defer
    {
        gpu.destroySampler(nearestRepeat)
        gpu.destroySampler(nearestMirror)
        gpu.destroySampler(linearClamp)
    }

    requireRow(sampleRow(gpu, pipeline, image, output, nearestRepeat), [1, 0, 1, 0])
    requireRow(sampleRow(gpu, pipeline, image, output, nearestMirror), [0, 0, 1, 1])
    requireRow(sampleRow(gpu, pipeline, image, output, linearClamp), [0, 0, 1, 1])

    // The zero sampler restores the texture's own state, which repeats; the samples fall on texel
    // centers, where linear filtering reads one texel.
    requireRow(sampleRow(gpu, pipeline, image, output, {}), [1, 0, 1, 0])
}
