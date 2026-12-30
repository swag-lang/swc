#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Rtf

using Core

enum TokenKind
{
    Open      // A `{`.
    Close     // The `}` of a group opened by the scanner.
    Control
    Bytes     // Raw text bytes, or one escaped byte.
}

struct Token
{
    kind:    TokenKind
    control: Control
    bytes:   [..] const u8 = []
    escaped: bool     // The byte was written `\'hh`.
}

// Walks the content of one RTF destination, whose own closing brace ends it. Binary data never reaches the caller.
struct Scanner
{
    source: [..] const u8 = []
    at:     u64     // Stops on the closing brace of the destination.
    start:  u64
    limit:  u64 = 4 * 1024 * 1024
    depth:  u64     // Groups opened inside the destination and still open.
    parent: u64
    single: [1] u8
}

impl Scanner
{
    func create(source: [..] const u8, start, parentDepth: u64)->Scanner => {source: source, at: start, start: start, parent: parentDepth}

    mtd next(token: *Token)->bool fail
        where token.bytes keeps .source, .single
        where token.control keeps .source
    {
        while .at < .source.count
        {
            if .at - .start > .limit
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            switch .source[.at]
            {
            case '\r', '\n':
                .at += 1
                continue

            case '{':
                .depth += 1
                if .parent + .depth > 128
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                }

                .at        += 1
                token.kind = .Open
                return true

            case '}':
                if not .depth
                {
                    return false
                }

                .depth     -= 1
                .at        += 1
                token.kind = .Close
                return true

            case '\\':
                let control = try Control.parse(.source, .at)
                .at = control.end
                if control.word == "bin"
                {
                    if not control.hasNumber or
                       control.number < 0 or
                       cast(u64, control.number) > .source.count - .at
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    .at += cast(u64, control.number)
                    continue
                }

                if control.symbol == '\''
                {
                    let value = try hexByte(.source, .at)
                    .at           += 2
                    .single[0]    = value
                    token.kind    = .Bytes
                    token.bytes   = .single
                    token.escaped = true
                    return true
                }

                token.kind    = .Control
                token.control = control
                return true

            default:
                let first = .at
                while .at < .source.count and not isSyntax(.source[.at])
                {
                    .at += 1
                }

                token.kind    = .Bytes
                token.bytes   = .source[first until .at]
                token.escaped = false
                return true
            }
        }

        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    // Passes over the fallback characters that follow a `\u` control.
    mtd skipFallback(count: u64)
    {
        .at = skipUnicodeFallback(.source, .at, count)
    }

    func isSyntax(value: u8)->bool => value == '{' or value == '}' or value == '\\' or value == '\r' or value == '\n'
}

func skipUnicodeFallback(source: [..] const u8, start, count: u64)->u64
{
    var at        = start
    var remaining = count
    while remaining and at < source.count
    {
        let value = source[at]
        if value == '{' or value == '}'
        {
            break
        }

        if value == '\r' or value == '\n'
        {
            at += 1
            continue
        }

        if value == '\\' and at + 1 < source.count
        {
            at += source[at + 1] == '\'' and at + 3 < source.count ? 4 : 2
        }
        else
        {
            at += 1
        }

        remaining -= 1
    }

    return at
}

// Reads the two hexadecimal digits of an escaped byte.
func hexByte(source: [..] const u8, at: u64)->u8 fail
{
    func digit(value: u8)->u8
    {
        if value >= '0' and value <= '9'
        {
            return value - '0'
        }

        return (value | 0x20) - 'a' + 10
    }

    if at + 2 > source.count or
       not Latin1.isHexDigit(source[at]) or
       not Latin1.isHexDigit(source[at + 1])
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    return digit(source[at]) * 16 + digit(source[at + 1])
}
