#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

const CoverVertex = """
    #version 450
    void main() { gl_Position = vec4(vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2) * 2.0 - 1.0, 0.0, 1.0); }
    """

const CoverFragment = """
    #version 450
    layout(std140) uniform Paint { vec4 color; };
    out vec4 fragment;
    void main() { fragment = color; }
    """

// Returns a new directory under the temporary directory.
func freshDirectory(name: string)->String
{
    let result = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-prism-%-%", name, Guid128.random()))
    expect Directory.create(result, recurse: true)
    return result
}

// Draws the cover pipeline in green and returns the center pixel.
func coverColor(gpu: IDevice)->Pixel.Color fail
{
    let blocks: [1] string = ["Paint"]
    let pipeline = try gpu.createPipeline({shaders: {CoverVertex, CoverFragment}, uniformBlocks: blocks, cullMode: .None, depthTest: false})
    defer gpu.destroyPipeline(pipeline)
    let target = try gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(target)

    var commands: CommandList
    commands.beginPass(target, {0, 0, 0, 1})
    commands.setPipeline(pipeline)
    commands.setUniforms(0, Vector4{0, 1, 0, 1})
    commands.draw(3)
    commands.endPass()
    try gpu.submit(ref commands)
    return (try gpu.readTarget(target)).pixelColor(2, 2)
}

// A device run with a source directory writes every shader it compiles there, named by its
// precompiled key. Compiled offline, as `tools/shaders.py compile --dialect implicit` does, they
// form the precompiled set a device without shaderc runs from; without the set, such a device
// cannot open.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let sources     = freshDirectory("sources")
    let precompiled = freshDirectory("precompiled")
    let empty       = freshDirectory("empty")
    defer
    {
        catch Directory.delete(sources, recurse: true)
        catch Directory.delete(precompiled, recurse: true)
        catch Directory.delete(empty, recurse: true)
    }

    let collecting = expect VulkanDevice.open({validation: true, shaderDirectory: empty, shaderSources: sources})
    Swag.require((expect coverColor(collecting)).argb == Pixel.Argb.Lime)
    closeTestDevice(collecting)

    // The prelude probe for each stage, and the cover pipeline.
    var compiler = expect Shader.Compiler.load()
    let files    = expect Directory.enumerateFiles(sources)
    Swag.require(files.count == 5)
    for file in files
    {
        let text      = expect File.readAllText(file.fullName)
        let extension = unwrap Path.extension(file.fullName)
        let stage     = extension == ".vert" ? Shader.Stage.Vertex : (extension == ".frag" ? Shader.Stage.Fragment : Shader.Stage.Compute)
        let source    = Shader.Source{text: text, stage: stage, dialect: .Implicit}
        let key       = source.key("")
        Swag.require(key == unwrap Path.fileNameWithoutExtension(file.fullName))
        let words = expect compiler.compile(source)
        let bytes = Swag.makeSlice(cast([*] const u8, cast([*] const void, words.storage())), words.count * #sizeof(u32))
        discard expect File.writeAllBytes(Path.combine(precompiled, Format.toString("%.spv", key)), bytes)
    }

    let shipped = expect VulkanDevice.open({validation: true, shaderDirectory: precompiled, compileShaders: false})
    Swag.require((expect coverColor(shipped)).argb == Pixel.Argb.Lime)
    closeTestDevice(shipped)

    var error: Swag.Error
    discard catch VulkanDevice.open({shaderDirectory: empty, compileShaders: false}) into error
    Swag.require(error.value() != null)
}
