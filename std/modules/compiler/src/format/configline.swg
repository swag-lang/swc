#global internal
#global #[Swag.StrictSafety]
#global namespace Formatting

using Core

// Borrows the name and the value of one setting from its configuration line.
struct ConfigLine
{
    #[Swag.View]
    name:  string
    #[Swag.View]
    value: string
    line:  u32
}

impl ConfigLine
{
    mtd const isEmpty()->bool => .name.count == 0

    mtd const styleValue()->Style fail
    {
        switch .value
        {
        case "preserve": return .Preserve
        case "swag":     return .Swag
        }

        fail .errorOf("this option does not accept this value")
    }

    mtd const numberValue()->u32 fail
    {
        let number = catch StrConv.parseU32(.value)
        {
            fail .errorOf("expected a number")
        }

        if number.ovf or number.eat != .value.count
        {
            fail .errorOf("expected a number")
        }

        return number.value
    }

    mtd const errorOf(message: string)->ConfigError
        where result from message => {base: {message}, line: .line}
}

// Reads successive entries of one configuration, keeping only the position in its text.
struct ConfigReader
{
    private offset: u64
    readonly line:  u32
}

impl ConfigReader
{
    // Returns the next entry from `text`, or an empty entry after its last line.
    mtd next(text: string)->ConfigLine fail
        where result from text
    {
        if .line == 0 and Utf8.startsWith(text, "\uFEFF")
        {
            .offset = 3
        }

        while .offset < text.count
        {
            .line += 1
            let rest  = text[.offset until]
            let end   = Math.min(Utf8.indexOf(rest, '\n'_u8), rest.count)
            let entry = try configLineText(rest[until end], .line)
            .offset += end < rest.count ? end + 1 : end
            if entry.count != 0
            {
                return try splitConfigLine(entry, .line)
            }
        }

        return {name: "", value: "", line: .line}
    }
}

// Removes a comment outside quotes and trims the remaining text.
func configLineText(text: string, line: u32)->string fail
    where result from text
{
    let comment = findUnquoted(text, '#')
    if comment == InsideQuotes
    {
        fail ConfigError{base: {"unterminated quoted value"}, line: line}
    }

    return Latin1.trim(comment == Swag.U64.Max ? text : text[until comment])
}

// Splits a setting at the first unquoted `=` and removes matching value quotes.
func splitConfigLine(text: string, line: u32)->ConfigLine fail
    where result from text
{
    let assign = findUnquoted(text, '=')
    if assign == Swag.U64.Max
    {
        fail ConfigError{base: {"expected 'name = value'"}, line: line}
    }

    let name = Latin1.trim(text[until assign])
    if name.count == 0
    {
        fail ConfigError{base: {"missing option name"}, line: line}
    }

    var value = Latin1.trim(text[assign + 1 until])
    let quote = value.count >= 2 ? value[0] : 0_u8
    if (quote == '\'' or quote == '"') and value[value.count - 1] == quote
    {
        value = value[1 until value.count - 1]
    }

    return {name, value, line}
}

private const InsideQuotes = Swag.U64.Max - 1     // The text ends inside quotes

// Returns the position of `what` outside quotes, `Swag.U64.Max` when there is none.
private func findUnquoted(text: string, what: u8)->u64
{
    var quote = 0_u8
    for i in text.count
    {
        let c = text[i]
        if quote != 0
        {
            quote = c == quote ? 0_u8 : quote
        }
        else if c == what
        {
            return i
        }
        else if c == '\'' or c == '"'
        {
            quote = c
        }
    }

    return quote != 0 ? InsideQuotes : Swag.U64.Max
}

// Returns whether `text` spells the identifier `name` in lowercase words joined by dashes.
func isSpelled(text: string, name: maybe string)->bool
{
    let spelling = name orelse ""
    var at = 0_u64
    for c, i in spelling
    {
        if c >= 'A' and c <= 'Z' and i != 0
        {
            if at >= text.count or text[at] != '-'
            {
                return false
            }

            at += 1
        }

        let lower = c >= 'A' and c <= 'Z' ? c + 32 : c
        if at >= text.count or text[at] != lower
        {
            return false
        }

        at += 1
    }

    return at == text.count
}
