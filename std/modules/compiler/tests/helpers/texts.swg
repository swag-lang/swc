#global #[Swag.StrictSafety]
#global internal

using Core

// Requires `text` to hold `part`.
func requirePart(text, part: string, loc = #callerlocation)
{
    if not Utf8.contains(text, part)
    {
        Swag.require(false, Format.toString("missing:\n%\nin:\n%", part, text), loc)
    }
}

// Requires `text` not to hold `part`.
func requireNoPart(text, part: string, loc = #callerlocation)
{
    if Utf8.contains(text, part)
    {
        Swag.require(false, Format.toString("unexpected:\n%\nin:\n%", part, text), loc)
    }
}

// Returns how many times a text holds another one, without counting a character twice.
func countText(text, part: string)->u64
{
    var result = 0_u64
    var rest   = cast([..] const u8, text)
    for
    {
        let place = Utf8.indexOf(rest, part)
        if place == Swag.U64.Max
        {
            return result
        }

        result += 1
        rest   = rest[place + part.count to]
    }
}

func repeated(text: string, count: u64)->String
{
    var result: String
    for _ in count
    {
        result.append(text)
    }

    return result
}

// Checks what a refused option tells.
func requireRefusal(error: any, message: string)
{
    let refusal = expect cast(Errors.BadParameterError, error)
    let found   = refusal.message orelse ""
    Swag.require(found == message, found)
}
