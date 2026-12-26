#global internal

using Core

// Names the compiler and the code it generates, for the keys of the cooked shaders.
func stageCompilerIdentity()->String => Compiler.Driver.ShaderText.identity()

// Returns the first line of a text made by [[swagStage]], with its line break, and its files.
//
// Each file is a source of its own, whose lines count from the one after its mark.
func splitStage(text: string)->{entry: string, files: Array!{Compiler.Driver.ShaderPiece}}
{
    var result: #returntype = {entry: "", files: {}}
    var place = Utf8.indexOf(text, "\n") + 1
    result.entry = text[0 until place]
    while place < text.count
    {
        let nameEnd = Utf8.indexOf(text, "\n", place)
        let next    = Utf8.indexOf(text, "\n//@file ", nameEnd)
        let end     = next == Swag.U64.Max ? text.count : next + 1
        result.files.add({text[place + SwagFileMark.count until nameEnd], text[nameEnd + 1 until end]})
        place = end
    }

    return result
}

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
    sources.load(splitStage(text).files.toSlice())
    var made = sources.compile(words[0], arguments.toSlice(), entryPoint: "main")
    if not made.failure.isEmpty()
    {
        fail Vulkan.Shader.CompileError{Errors.mkString(made.failure)}
    }

    return #move made.words
}
