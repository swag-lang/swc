#global public
#global namespace Percent
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Core.Errors

private const Digits = "0123456789ABCDEF"

// Percent-encodes `bytes` as RFC 3986 describes: the unreserved characters and the ASCII
// characters of `keep` stay, and every other byte becomes `%XX` with uppercase digits.
//
// UTF-8 text is encoded byte by byte, and a space becomes `%20`, not `+`. The default `keep`
// encodes every delimiter, `%` included, so the result can be one query value or path segment.
func encode(bytes: [..] const u8, keep = "")->String
{
    var result: #returntype
    for byte in bytes
    {
        if Latin1.isAsciiLetterOrDigit(byte) or
           byte == '-' or
           byte == '.' or
           byte == '_' or
           byte == '~' or
           (byte < 0x80 and Utf8.contains(keep, byte))
        {
            result.append(byte)
        }
        else
        {
            result.append('%'_u8)
            result.append(Digits[byte >> 4])
            result.append(Digits[byte & 15])
        }
    }

    return result
}

// Returns the bytes that `text` spells once its `%XX` escapes are replaced.
//
// `+` remains `+`, and the result is not validated as UTF-8. A truncated escape or a digit that
// is not hexadecimal fails, unless `keepMalformed` is true: the characters then stay as written,
// which suits text from producers that do not escape `%` itself.
func decode(text: string, keepMalformed = false)->Array!{u8} fail
{
    var result: #returntype
    var index = 0_u64
    while index < text.count
    {
        let byte = text[index]
        if byte == '%'
        {
            let high = index + 2 < text.count ? Latin1.hexValue(text[index + 1]) : 0xFF_u8
            let low  = index + 2 < text.count ? Latin1.hexValue(text[index + 2]) : 0xFF_u8
            if high != 0xFF and low != 0xFF
            {
                result.add((high << 4) | low)
                index += 3
                continue
            }

            if not keepMalformed
            {
                fail InvalidFormatError{"malformed percent escape"}
            }
        }

        result.add(byte)
        index += 1
    }

    return result
}
