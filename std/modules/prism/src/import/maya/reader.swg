#global namespace Maya

using Core, Core.Math, Core.Errors

enum TokenKind
{
    End
    Word
    Quoted
    Semicolon
}

struct Token
{
    kind: TokenKind
    text: string = ""
}

impl Token
{
    mtd const isArgument()->bool => .kind == .Word or .kind == .Quoted

    mtd const isFlag()->bool
        => .kind == .Word and .text.count > 1 and .text[0] == '-' and Latin1.isLetter(.text[1])
}

// Reads Maya ASCII commands as data. It treats quotes, escapes, and comments as lexical boundaries.
struct Reader
{
    text:   string = ""
    offset: u64
    token:  Token

    private nextCancellation: u64
}

impl Reader
{
    mtd advance() fail
    {
        if .offset >= .nextCancellation
        {
            try checkImportCancellation("Maya ASCII")
            .nextCancellation = .offset + 65536
        }

        let text   = .text
        var offset = .offset
        while offset < text.count
        {
            let c = text[offset]
            if c == ' ' or c == '\t' or c == '\r' or c == '\n'
            {
                offset += 1
                continue
            }

            if c == '/' and offset + 1 < text.count
            {
                if text[offset + 1] == '/'
                {
                    offset += 2
                    while offset < text.count and text[offset] != '\n' and text[offset] != '\r'
                    {
                        offset += 1
                    }

                    continue
                }

                if text[offset + 1] == '*'
                {
                    offset += 2
                    while offset + 1 < text.count and (text[offset] != '*' or text[offset + 1] != '/')
                    {
                        offset += 1
                    }

                    if offset + 1 >= text.count
                    {
                        fail InvalidFormatError{"Maya ASCII block comment is missing its closing delimiter"}
                    }

                    offset += 2
                    continue
                }
            }

            break
        }

        let start = offset
        if start == text.count
        {
            .token = {}
        }
        else if text[start] == ';'
        {
            offset += 1
            .token = {.Semicolon}
        }
        else if text[start] == '"'
        {
            offset += 1
            while offset < text.count and text[offset] != '"'
            {
                if text[offset] == '\\' and offset + 1 < text.count
                {
                    offset += 1
                }

                offset += 1
            }

            if offset == text.count
            {
                fail InvalidFormatError{"Maya ASCII string is missing its closing quote"}
            }

            .token = {.Quoted, text[start + 1 until offset]}
            offset += 1
        }
        else
        {
            while offset < text.count
            {
                let c = text[offset]
                if c <= ' ' or
                   c == ';' or
                   c == '"' or
                   (c == '/' and
                    offset + 1 < text.count and
                    (text[offset + 1] == '/' or text[offset + 1] == '*'))
                {
                    break
                }

                offset += 1
            }

            if offset == start
            {
                fail InvalidFormatError{"Maya ASCII input has a control character outside a string"}
            }

            .token = {.Word, text[start until offset]}
        }

        .offset = offset
    }

    mtd take()->string fail
    {
        if not .token.isArgument()
        {
            fail InvalidFormatError{"Maya ASCII command is missing an argument"}
        }

        let text = .token.text
        try .advance()
        return text
    }

    mtd skipArguments() fail
    {
        while .token.isArgument()
        {
            try .advance()
        }
    }

    mtd finishCommand() fail
    {
        if .token.kind != .Semicolon
        {
            fail InvalidFormatError{"Maya ASCII command needs a semicolon after its arguments"}
        }

        try .advance()
    }

    mtd integer()->s64 fail
    {
        let text = try .take()
        return catch StrConv.toS64(text) { fail invalidError("Maya ASCII needs an integer, found '%'", text) }
    }

    mtd number()->f32 fail
    {
        let text   = try .take()
        let parsed = catch StrConv.parseF32Invariant(text) orelse {0, 0, true}
        if parsed.eat != text.count or parsed.ovf or not Math.isFinite(parsed.value)
        {
            fail invalidError("Maya ASCII needs a finite number, found '%'", text)
        }

        return parsed.value
    }

    mtd stringValue()->string fail => try .take()

    mtd vector2()->Vector2 fail => {try .number(), try .number()}

    mtd vector3()->Vector3 fail => {try .number(), try .number(), try .number()}

    mtd boolean()->bool fail
    {
        let text = try .take()
        switch text
        {
        case "yes", "on", "true", "1":  return true
        case "no", "off", "false", "0": return false
        default: fail invalidError("Maya ASCII needs a Boolean, found '%'", text)
        }
    }
}
