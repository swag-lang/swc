#global #[Swag.StrictSafety]
#global internal

using Core

/*
A stage of a pipeline is one text in Swag. It starts with a line that names the function
and the bits of its generic arguments, then has the texts of its files, each after a line with its name:

```text
//@swag shadeMaterial 281474976710656 1
//@file common.swg
...
//@file material.swg
...
```

So the variant of a shader is a text like any other: it can wait for a pipeline lane, and its content is its key in the
tiers of cooked shaders.
*/
public const SwagEntryMark = "//@swag "
public const SwagFileMark  = "//@file "

// Names generated stage fragments whose text the shader reloader keeps with the pipeline.
public const SwagGeneratedFilePrefix = "@generated/"

// Returns whether a text names the function of a stage first.
public func isSwagStage(text: string)->bool => Utf8.startsWith(text, SwagEntryMark)

// One file in the text of a shader stage. The strings refer to the stage's source.
struct ShaderStageFile
{
    name: string
    text: string
}

// Returns the first line of a text made by [[swagStage]], with its line break, and its files.
//
// Each file is a source of its own, whose lines count from the one after its mark.
public func splitStage!{T}(text: string)->struct {entry: string, files: Array!{T}}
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
