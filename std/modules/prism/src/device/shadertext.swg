#global internal

using Core

// Returns the GLSL `source` as the executable embeds it, without its comments and without the
// spaces around each line. Every line break stays, so a compiler diagnostic still names the line
// of the shader file. A comment that starts with `//@` marks a passage the code looks up, and
// stays too.
//
// Call it through `#run`: only the result reaches the executable, and the storage it allocates
// belongs to the compiler.
func shaderText(source: [..] const u8)->string
{
    enum State
    {
        Code
        LineComment
        BlockComment
    }

    let text      = cast([*] u8, Memory.alloc(source.count))
    var length    = 0_u64
    var lineStart = 0_u64
    var state     = State.Code
    var index     = 0_u64
    while index < source.count
    {
        let c    = source[index]
        let next = index + 1 < source.count ? source[index + 1] : 0
        index += 1
        if c == '\n'
        {
            while length > lineStart and (text[length - 1] == ' ' or text[length - 1] == '\t')
            {
                length -= 1
            }

            text[length] = c
            length       += 1
            lineStart    = length
            if state == .LineComment
            {
                state = .Code
            }
        }
        else if state == .BlockComment
        {
            if c == '*' and next == '/'
            {
                index += 1
                state = .Code
            }
        }
        else if state == .LineComment or c == '\r'
        {
            continue
        }
        else if c == '/' and next == '/' and (index + 1 >= source.count or source[index + 1] != '@')
        {
            state = .LineComment
        }
        else if c == '/' and next == '*'
        {
            // A comment separates the tokens around it.
            text[length] = ' '
            length       += 1
            index        += 1
            state        = .BlockComment
        }
        else if length > lineStart or (c != ' ' and c != '\t')
        {
            text[length] = c
            length       += 1
        }
    }

    return Swag.makeString(text, length)
}
