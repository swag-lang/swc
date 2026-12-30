//! Scans SVG numeric tokens, lengths and path coordinates.
#global #[Swag.StrictSafety]
#global namespace Svg

using Core

internal func isNumberStart(c: u8)->bool => (c >= '0' and c <= '9') or c == '-' or c == '+' or c == '.'

internal func skipNumberSeparators(text: string, start: u64)->u64
{
    var pos = start
    while pos < text.count
    {
        let c = text[pos]
        if c != ' ' and c != ',' and c != '\t' and c != '\n' and c != '\r'
        {
            break
        }

        pos += 1
    }

    return pos
}

// Scans one floating-point number at the current position.
internal func readNumber(s: string, pos: *u64)->f32
{
    let len   = s.count
    var i     = deref pos
    let start = i
    if i >= len
    {
        return 0
    }

    let negative = s[i] == '-'
    if negative or s[i] == '+'
    {
        i += 1
    }

    // Common path coordinates fit in two digits. The following byte must rule out
    // a longer integer, decimal, or exponent before taking the short path.
    if len - i >= 3 and Latin1.isDigit(s[i])
    {
        let second         = s[i + 1]
        let hasSecondDigit = Latin1.isDigit(second)
        let end            = i + (hasSecondDigit ? 2_u64 : 1_u64)
        let suffix         = s[end]
        if not Latin1.isDigit(suffix) and suffix != '.' and (suffix | ' ') != 'e'
        {
            deref pos = end
            let first = cast(s32, s[i] - '0')
            let value = cast(f32, hasSecondDigit ? first * 10 + cast(s32, second - '0') : first)
            return negative ? -value : value
        }
    }

    let digits   = i
    let exactEnd = i + Math.min(15_u64, len - i)
    var integral = 0_u64
    while i < exactEnd and Latin1.isDigit(s[i])
    {
        integral = integral * 10 + cast(u64, s[i] - '0')
        i        += 1
    }

    if i == exactEnd
    {
        while i < len and Latin1.isDigit(s[i])
        {
            i += 1
        }
    }

    let integerDigits = i - digits
    var divisor       = 1_u64
    var exact         = i <= exactEnd
    if i < len and s[i] == '.'
    {
        i += 1
        let budget      = 15 - Math.min(15_u64, integerDigits)
        let fractionEnd = i + Math.min(budget, len - i)
        while i < fractionEnd and Latin1.isDigit(s[i])
        {
            integral = integral * 10 + cast(u64, s[i] - '0')
            divisor  *= 10
            i        += 1
        }

        if i == fractionEnd
        {
            while i < len and Latin1.isDigit(s[i])
            {
                i += 1
            }
        }

        exact = exact and i <= fractionEnd
    }

    let mantissaEnd = i

    // An exponent needs its digits: `0.5em` is a length in `em`, not a number cut short at
    // `0.5e`, and reading it as one loses the value entirely.
    if i < len and (s[i] == 'e' or s[i] == 'E')
    {
        var look = i + 1
        if look < len and (s[look] == '-' or s[look] == '+')
        {
            look += 1
        }

        if look < len and s[look] >= '0' and s[look] <= '9'
        {
            i = look
            while i < len and s[i] >= '0' and s[i] <= '9'
            {
                i += 1
            }
        }
    }

    deref pos = i

    // The integer mantissa and decimal divisor of a short coordinate are exact in f64.
    if exact and i == mantissaEnd and (integerDigits or divisor > 1)
    {
        let value = divisor == 1 ? cast(f32, integral) : cast(f32, cast(f64, integral) / cast(f64, divisor))
        return negative ? -value : value
    }

    if i == start
    {
        return 0
    }

    return catch StrConv.toF32(s[start until i]) orelse 0
}

internal func scanNumber(s: string, pos: *u64)->f32
{
    deref pos = skipNumberSeparators(s, deref pos)
    return readNumber(s, pos)
}

internal func parseLength(value: string, defaultValue: SvgLength = {})->SvgLength
{
    var pos = 0_u64
    while pos < value.count and (value[pos] == ' ' or value[pos] == '\t' or value[pos] == '\n' or value[pos] == '\r')
    {
        pos += 1
    }

    if pos >= value.count or not isNumberStart(value[pos])
    {
        return defaultValue
    }

    var result: #returntype
    result.value = readNumber(value, ref pos)
    while pos < value.count and value[pos] == ' '
    {
        pos += 1
    }

    if pos < value.count and value[pos] == '%'
    {
        result.value     *= 0.01
        result.isPercent = true
    }

    return result
}

// Image dimensions have no containing viewport or font against which to resolve relative units.
internal func parseImageLength(value: string)->f32
{
    let text = Latin1.trim(value)
    if not text.count or not isNumberStart(text[0])
    {
        return 0
    }

    var pos    = 0_u64
    let number = readNumber(text, ref pos)
    if number <= 0
    {
        return 0
    }

    switch Latin1.trim(text[pos to])
    {
    case "", "px": return number
    case "in":     return number * 96
    case "cm":     return number * (96 / 2.54)
    case "mm":     return number * (96 / 25.4)
    case "Q", "q": return number * (96 / 101.6)
    case "pt":     return number * (96 / 72.0)
    case "pc":     return number * 16
    default:       return 0
    }
}

internal func readPathNumber(data: string, pos: *u64, valid: *bool)->f32
{
    func readFraction(data: string, pos: *u64, start, point: u64, whole: s32, negative: bool)->f32
    {
        let limit   = data.count
        var cursor  = point + 1
        let end     = cursor + Math.min(3_u64, limit - cursor)
        var value   = whole
        var divisor = 1_s32
        while cursor < end and Latin1.isDigit(data[cursor])
        {
            value   = value * 10 + cast(s32, data[cursor] - '0')
            divisor *= 10
            cursor  += 1
        }

        // Longer fractions and exponents need the general reader's complete token.
        if cursor < limit and (Latin1.isDigit(data[cursor]) or (data[cursor] | ' ') == 'e')
        {
            deref pos = start
            return readNumber(data, pos)
        }

        deref pos = cursor
        let number = cast(f32, cast(f64, value) / cast(f64, divisor))
        return negative ? -number : number
    }

    if not deref valid
    {
        return 0
    }

    // Most path coordinates are short integers with at most one separator.
    // Five available bytes cover one separator, a sign, two digits, and a suffix.
    var cursor = deref pos
    let limit  = data.count
    if cursor < limit and limit - cursor >= 5
    {
        let separator = data[cursor]
        if separator == ' ' or separator == ','
        {
            cursor += 1
        }

        let start    = cursor
        let sign     = data[cursor]
        let negative = sign == '-'
        if negative or sign == '+'
        {
            cursor += 1
        }

        let first = data[cursor]
        if Latin1.isDigit(first)
        {
            let second         = data[cursor + 1]
            let hasSecondDigit = Latin1.isDigit(second)
            let next           = cursor + (hasSecondDigit ? 2_u64 : 1_u64)
            let suffix         = data[next]
            if not Latin1.isDigit(suffix) and (suffix | ' ') != 'e'
            {
                let digit = cast(s32, first - '0')
                let value = hasSecondDigit ? digit * 10 + cast(s32, second - '0') : digit
                if suffix == '.'
                {
                    return readFraction(data, pos, start, next, value, negative)
                }

                deref pos = next
                return negative ? -cast(f32, value) : cast(f32, value)
            }
        }
    }

    let start = skipNumberSeparators(data, deref pos)
    if start >= data.count or not isNumberStart(data[start])
    {
        deref valid = false
        return 0
    }

    deref pos = start
    return readNumber(data, pos)
}
