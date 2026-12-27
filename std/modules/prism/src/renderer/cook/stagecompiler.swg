#global internal

using Core

// Names the compiler and the code it generates, for the keys of the cooked shaders.
func stageCompilerIdentity()->String => Compiler.Driver.ShaderText.identity()

// Compiles a text made by [[swagStage]] to SPIR-V, whose entry point is named `main`.
//
// It keeps nothing from one call to the next and shares nothing with the other threads, so that the pipeline lanes compile
// together.
func compileStage(text: string)->Array!{u32} fail
{
    let lineEnd = Utf8.indexOf(text, "\n")
    if not isSwagStage(text) or lineEnd == Swag.U64.Max
    {
        fail Vulkan.Shader.CompileError{"the text of a stage starts with the name of its function"}
    }

    let words = Tokenize.split(text[SwagEntryMark.count until lineEnd], " ")
    var arguments: Array!{u64}
    for i in 1 until words.count
    {
        arguments.add((try StrConv.parseU64(words[i])).value)
    }

    var sources: Compiler.Driver.ShaderText
    sources.load(splitStage!{Compiler.Driver.ShaderPiece}(text).files.toSlice())
    var made = sources.compile(words[0], arguments.toSlice(), entryPoint: "main")
    if not made.failure.isEmpty()
    {
        fail Vulkan.Shader.CompileError{Errors.mkString(made.failure)}
    }

    return #move made.words
}

private struct SwagStageCompiler {}

impl IStageCompiler for SwagStageCompiler
{
    mtd const impl identity()->String => stageCompilerIdentity()
    mtd const impl compile(text: string)->Array!{u32} fail => try compileStage(text)
}

private var g_StageCompiler: SwagStageCompiler

// Returns the stateless compiler for the material variants and other shaders Prism cooks at run time.
func rendererStageCompiler()->IStageCompiler => ref g_StageCompiler
