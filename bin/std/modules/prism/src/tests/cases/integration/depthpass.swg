#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

const CoverVertex = """
    #version 330 core
    layout(std140) uniform Depth { vec4 depth; };
    void main() { gl_Position = vec4(vec2((gl_VertexID << 1) & 2, gl_VertexID & 2) * 2.0 - 1.0, depth.x, 1.0); }
    """

const FullVertex = """
    #version 330 core
    void main() { gl_Position = vec4(vec2((gl_VertexID << 1) & 2, gl_VertexID & 2) * 2.0 - 1.0, 0.0, 1.0); }
    """

const EmptyFragment = """
    #version 330 core
    void main() {}
    """

// Writes word `column` of texel zero of a texel buffer, divided by 255, into red.
const TexelFragment = """
    #version 330 core
    uniform usamplerBuffer records;
    out vec4 fragment;
    void main()
    {
        uvec4 texel = texelFetch(records, int(gl_FragCoord.y));
        uint word = int(gl_FragCoord.x) == 0 ? texel.x : int(gl_FragCoord.x) == 1 ? texel.y : int(gl_FragCoord.x) == 2 ? texel.z : texel.w;
        fragment = vec4(float(word) / 255.0, 0.0, 0.0, 1.0);
    }
    """

// Compares a reference depth growing along X with a shadow map, texel for texel.
const CompareFragment = """
    #version 330 core
    uniform sampler2DShadow shadowMap;
    out vec4 fragment;
    void main()
    {
        vec2 uv = gl_FragCoord.xy / 4.0;
        fragment = vec4(texture(shadowMap, vec3(uv, gl_FragCoord.x / 4.0)), 0.0, 0.0, 1.0);
    }
    """

// Returns the red code of the pixel at column `x` and framebuffer row `row`, row zero at the bottom.
func redAt(image: Pixel.Image, x, row: s32)->u8 => image.pixelColor(x, image.height - 1 - row).r

// Returns the bytes of `words`.
func wordBytes(words: [..] const u32)->[..] const u8 => Swag.makeSlice(cast([*] const u8, words.buffer), words.count * 4)

// A texel buffer is read by shaders as unsigned words, and writes replace a range of it.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    let device = expect OglDevice.open()
    defer OglDevice.close(device)
    let gpu: IDevice = device

    let words: [8] u32 = [10, 20, 30, 40, 50, 60, 70, 80]
    let buffer = expect gpu.createBuffer(.Texels, wordBytes(words))
    defer gpu.destroyBuffer(buffer)

    let changed: [1] u32 = [200]
    expect gpu.writeBuffer(buffer, 20, wordBytes(changed))

    var failure: Swag.Error
    discard catch gpu.writeBuffer(buffer, 30, wordBytes(changed)) into failure
    Swag.require(failure.value() != null)

    let pipeline = expect gpu.createPipeline({shaders: {FullVertex, TexelFragment},
                                              samplers: ["records"],
                                              cullMode: .None,
                                              depthTest: false})
    defer gpu.destroyPipeline(pipeline)
    let target = expect gpu.createTarget({width: 4, height: 2})
    defer gpu.destroyTarget(target)

    var commands: CommandList
    commands.beginPass(target, {})
    commands.setPipeline(pipeline)
    commands.setBuffer(0, buffer)
    commands.draw(3)
    commands.endPass()
    expect gpu.submit(ref commands)

    // Framebuffer row zero reads texel zero.
    let image = expect gpu.readTarget(target)
    let row0: [4] u8 = [10, 20, 30, 40]
    let row1: [4] u8 = [50, 200, 70, 80]
    for x in 4
    {
        Swag.require(redAt(image, cast(s32, x), 0) == row0[x])
        Swag.require(redAt(image, cast(s32, x), 1) == row1[x])
    }
}

// A depth pass clears and draws only its region, and a comparison sampler filters the result.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    let device = expect OglDevice.open()
    defer OglDevice.close(device)
    let gpu: IDevice = device

    let shadowMap = expect gpu.createTexture({width: 4, height: 4, format: .Depth32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(shadowMap)
    let depthPipeline = expect gpu.createPipeline({shaders: {CoverVertex, EmptyFragment},
                                                   uniformBlocks: ["Depth"],
                                                   cullMode: .None})
    defer gpu.destroyPipeline(depthPipeline)

    // The whole map is cleared to one, then the right half gets a depth of a quarter.
    var commands: CommandList
    commands.beginDepthPass({shadowMap})
    commands.endPass()
    commands.beginDepthPass({shadowMap}, {x: 2, y: 0, width: 2, height: 4}, 1)
    commands.setPipeline(depthPipeline)
    commands.setUniforms(0, Vector4{-0.5, 0, 0, 0})
    commands.draw(3)
    commands.endPass()
    expect gpu.submit(ref commands)

    let depths = expect gpu.readTexture({shadowMap})
    requireTexel(depths, 0, 0, {1, 0, 0, 1})
    requireTexel(depths, 1, 3, {1, 0, 0, 1})
    requireTexel(depths, 2, 0, {0.25, 0, 0, 1})
    requireTexel(depths, 3, 3, {0.25, 0, 0, 1})

    // A reference of (x + 0.5) / 4 passes where it is at most the stored depth: every column of
    // the left half, none of the right half.
    let sampler = expect gpu.createSampler({compare: .LessEqual, magFilter: .Nearest, minFilter: .Nearest, mipFilter: .None, addressU: .ClampToEdge, addressV: .ClampToEdge})
    defer gpu.destroySampler(sampler)
    let comparePipeline = expect gpu.createPipeline({shaders: {FullVertex, CompareFragment},
                                                     samplers: ["shadowMap"],
                                                     cullMode: .None,
                                                     depthTest: false})
    defer gpu.destroyPipeline(comparePipeline)
    let target = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(target)

    commands.clear()
    commands.beginPass(target, {})
    commands.setPipeline(comparePipeline)
    commands.setTexture(0, shadowMap, sampler)
    commands.draw(3)
    commands.endPass()
    expect gpu.submit(ref commands)

    let image = expect gpu.readTarget(target)
    Swag.require(redAt(image, 0, 1) == 255 and redAt(image, 1, 2) == 255)
    Swag.require(redAt(image, 2, 1) == 0 and redAt(image, 3, 2) == 0)
}

// A region past the edge of the level and a depth pass into a color texture fail.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    let device = expect OglDevice.open()
    defer OglDevice.close(device)
    let gpu: IDevice = device

    let shadowMap = expect gpu.createTexture({width: 4, height: 4, format: .Depth32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(shadowMap)
    let color = expect gpu.createTexture({width: 4, height: 4, format: .Rgba8, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(color)

    var commands: CommandList
    commands.beginDepthPass({shadowMap}, {x: 2, y: 0, width: 4, height: 4})
    commands.endPass()
    Swag.require(failsToSubmit(gpu, ref commands))

    commands.clear()
    commands.beginDepthPass({color})
    commands.endPass()
    Swag.require(failsToSubmit(gpu, ref commands))
}
