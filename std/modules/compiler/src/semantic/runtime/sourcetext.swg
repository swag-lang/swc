#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Returns a source of the runtime as the compiler embeds it: without the lines that only hold a comment, whose ends stay, so
// that the code keeps its lines and its columns.
//
// Call it through `#run`: the result has a storage of its own, which belongs to the compiler.
func codeOf(source: [..] const u8)->[..] const u8
{
    var text: [..] u8
    #[Swag.Trusted("The allocation has source.count bytes and belongs to the compiler")]
    {
        text = Swag.makeSlice(cast([*] u8, Memory.alloc(source.count)), source.count)
    }
    var length = 0_u64
    var line   = 0_u64
    while line < source.count
    {
        var start = line
        while start < source.count and (source[start] == ' ' or source[start] == '\t')
        {
            start += 1
        }

        var end = start
        while end < source.count and source[end] != '\n'
        {
            end += 1
        }

        let isComment = start + 1 < end and source[start] == '/' and source[start + 1] == '/'
        for i in line until end where not isComment and source[i] != '\r'
        {
            text[length] = source[i]
            length       += 1
        }

        if end < source.count
        {
            text[length] = '\n'
            length       += 1
        }

        line = end + 1
    }

    return text[until length]
}
