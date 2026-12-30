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

    return {name, value}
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
