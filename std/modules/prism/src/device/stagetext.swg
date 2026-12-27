#global internal

using Core

// One file in the text of a shader stage. The strings refer to the stage's source.
struct ShaderStageFile
{
    name: string
    text: string
}

// Returns the first line of a text made by [[swagStage]], with its line break, and its files.
//
// Each file is a source of its own, whose lines count from the one after its mark.
func splitStage!{T}(text: string)->{entry: string, files: Array!{T}}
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
