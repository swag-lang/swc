#global namespace File.TweakFileText
#global #[Swag.StrictSafety]
#global internal

using Swag, Core.Errors

// Reads a value name, which walks into a nested struct at each '.'.
func parseName(str: string)->string fail
    where result from str
{
    var count = (try StrConv.parseIdentifier(str)).count
    while count + 1 < str.count and str[count] == '.'_u8
    {
        let part = try StrConv.parseIdentifier(str[count + 1 to])
        count += 1 + part.count
    }

    return str[until count]
}

// Decodes a quoted literal and checks any trailing text, or owns the unquoted value.
func decodeText(text: string)->String fail
{
    var value: #returntype
    if text[0] == '"'
    {
        let eat  = try StrConv.parseString(ref value, text)
        let rest = Tokenize.eatSpaces(Tokenize.eatCount(text, cast(u64, eat)))
        if rest.count and rest[0] != '#'
        {
            fail SyntaxError{"invalid characters after value"}
        }
    }
    else
    {
        value = text
    }

    return value
}
