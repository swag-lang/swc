#global internal

using Core

internal impl ShaderSources
{
    // Returns the text of a stage in the language of a device.
    //
    // The stages of a pipeline are all in one language, since they give each other values.
    mtd const text(stage: Vulkan.Shader.Stage, language: ShaderLanguage)->string
    {
        let glsl   = [.glslVertex, .glslFragment, .glslCompute, .glslTask, .glslMesh]
        let swags  = [.swagVertex, .swagFragment, .swagCompute, .swagTask, .swagMesh]
        var isSwag = language == .Swag
        for source, i in glsl
        {
            isSwag = isSwag and (source.count == 0 or swags[i].count != 0)
        }

        let texts = isSwag ? swags : glsl
        switch stage
        {
        case .Vertex:   return texts[0]
        case .Fragment: return texts[1]
        case .Compute:  return texts[2]
        case .Task:     return texts[3]
        case .Mesh:     return texts[4]
        default:        return ""
        }
    }
}

// Names the compiler of Swag, for the keys of the cooked shaders.
func swagShaderIdentity()->String => Compiler.Driver.ShaderText.identity()

// Compiles a text made by [[swagStage]] to SPIR-V, whose entry point is named `entryPoint`.
//
// It keeps nothing from one call to the next and shares nothing with the other threads, so that the pipeline lanes compile
// together.
func compileSwagStage(text, entryPoint: string)->Array!{u32} fail
{
    let lineEnd = Utf8.indexOf(text, "\n")
    if not isSwagStage(text) or lineEnd == Swag.U64.Max
    {
        fail Vulkan.Shader.CompileError{"a stage written in Swag starts with the name of its function"}
    }

    let words = Tokenize.split(text[SwagEntryMark.count until lineEnd], " ")
    var arguments: Array!{u64}
    for i in 1 until words.count
    {
        arguments.add((try StrConv.parseU64(words[i])).value)
    }

    // Each file is a source of its own, whose lines count from the one after its mark.
    var pieces: Array!{Compiler.Driver.ShaderPiece}
    var place = lineEnd + 1
    while place < text.count
    {
        let nameEnd = Utf8.indexOf(text, "\n", place)
        let next    = Utf8.indexOf(text, "\n//@file ", nameEnd)
        let end     = next == Swag.U64.Max ? text.count : next + 1
        pieces.add({text[place + SwagFileMark.count until nameEnd], text[nameEnd + 1 until end]})
        place = end
    }

    var sources: Compiler.Driver.ShaderText
    sources.load(pieces.toSlice())
    var made = sources.compile(words[0], arguments.toSlice(), entryPoint: entryPoint)
    if not made.failure.isEmpty()
    {
        fail Vulkan.Shader.CompileError{Errors.mkString(made.failure)}
    }

    return #move made.words
}
