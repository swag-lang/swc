#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// A number of the source.
struct Literal
{
    kind:  TokenKind
    bits:  u64     // Integers as written, floats as the bits of an `f64`.
    end:   [*] const u8
    error: string = ""     // Why it is not valid, else empty.
}

// Reads the number that starts at `text`, a digit or a dot before a digit.
//
// A number ends where glslang ends it: `3A` is `3` and `A`. `lenient` accepts a suffix `f`
// without a decimal point, as glslang does inside an `#if` group.
func readLiteral(text: [*] const u8, lenient: bool)->Literal
{
    let first = text[0]
    if first == '0' and (text[1] | 32) == 'x'
    {
        return readHexadecimal(text)
    }

    // Accumulate up to 19 digits; the sum cannot overflow before that.
    var at    = text
    var value = 0_u64
    while isDigit(at[0])
    {
        value = value * #wrap 10 + #wrap (at[0] - '0')
        at    += 1
    }

    let next = at[0] | 32
    if at[0] == '.' or next == 'e' or next == 'f' or next == 'h'
    {
        return readFloat(text, at, value, lenient)
    }

    if first == '0' and at != text + 1
    {
        return readOctal(text, at)
    }

    var result = readSuffix(at)
    result.bits = value
    let digits = at - text
    if digits > 19 and tooLarge(text, digits)
    {
        result.error = "the integer literal is too large"
    }
    else if result.kind == .IntLiteral or result.kind == .UIntLiteral
    {
        if value > Swag.U32.Max
        {
            result.error = "the integer literal is too large"
        }
    }
    else if result.kind == .Int16Literal or result.kind == .UInt16Literal
    {
        if value > Swag.U16.Max
        {
            result.error = "the integer literal is too large"
        }
    }

    return result
}

#[Swag.Inline]
private func isDigit(value: u8)->bool => value - #wrap '0' <= 9

// Returns whether a decimal number of more than 19 digits exceeds 64 bits.
private func tooLarge(text: [*] const u8, count: u64)->bool
{
    var value: u64
    for index in count
    {
        let digit = text[index] - '0'
        if value > (Swag.U64.Max - digit) / 10
        {
            return true
        }

        value = value * 10 + digit
    }

    return false
}

// Reads the suffix of an integer and returns its kind and its end.
private func readSuffix(text: [*] const u8)->Literal
{
    var at       = text
    var unsigned = false
    if (at[0] | 32) == 'u'
    {
        unsigned = true
        at       += 1
    }

    if (at[0] | 32) == 'l'
    {
        return {unsigned ? .UInt64Literal : .Int64Literal, 0, at + 1}
    }

    if (at[0] | 32) == 's'
    {
        return {unsigned ? .UInt16Literal : .Int16Literal, 0, at + 1}
    }

    return {unsigned ? .UIntLiteral : .IntLiteral, 0, at}
}

private func readHexadecimal(text: [*] const u8)->Literal
{
    var at       = text + 2
    var value    = 0_u64
    var overflow = false
    while true
    {
        let letter = (at[0] | 32) - #wrap 'a'
        var digit: u32
        if isDigit(at[0])
        {
            digit = at[0] - '0'
        }
        else if letter < 6
        {
            digit = letter + 10_u32
        }
        else
        {
            break
        }

        overflow = overflow or value >> 60 != 0
        value    = value << 4 | digit
        at       += 1
    }

    var result = readSuffix(at)
    result.bits = value
    if at == text + 2
    {
        result.error = "the hexadecimal literal has no digit"
    }
    else if overflow or ((result.kind == .IntLiteral or result.kind == .UIntLiteral) and value > Swag.U32.Max)
    {
        result.error = "the hexadecimal literal is too large"
    }

    return result
}

private func readOctal(text, end: [*] const u8)->Literal
{
    var value:    u64
    var overflow: bool
    var decimal:  bool
    for index in end - text
    {
        let digit = text[index] - '0'
        overflow = overflow or value >> 61 != 0
        decimal  = decimal or digit > 7
        value    = value << 3 | digit
    }

    var result = readSuffix(end)
    result.bits = value
    if decimal
    {
        result.error = "the octal literal has a digit above 7"
    }
    else if overflow or (result.kind != .Int64Literal and result.kind != .UInt64Literal and value > Swag.U32.Max)
    {
        result.error = "the octal literal is too large"
    }

    return result
}

// Powers of ten an `f64` holds exactly.
private const ExactPowers: [?] f64 = [
    1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
    1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22]

// Reads what follows the digits of `whole`, which end at `wholeEnd`.
private func readFloat(text, wholeEnd: [*] const u8, whole: u64, lenient: bool)->Literal
{
    const TooManyDigits = 19

    var at       = wholeEnd
    var mantissa = whole
    var digits   = wholeEnd - text
    var exponent = 0_s64
    var isReal   = false
    if at[0] == '.'
    {
        isReal = true
        at     += 1
        let fraction = at
        while isDigit(at[0])
        {
            mantissa = mantissa * #wrap 10 + #wrap (at[0] - '0')
            at       += 1
        }

        exponent = -(at - fraction)
        digits   += at - fraction
    }

    if (at[0] | 32) == 'e'
    {
        isReal = true
        at     += 1
        let negative = at[0] == '-'
        if negative or at[0] == '+'
        {
            at += 1
        }

        if not isDigit(at[0])
        {
            return {.FloatLiteral, 0, at, "the exponent of the float literal has no digit"}
        }

        var written = 0_s64
        while isDigit(at[0])
        {
            written = Math.min(written * 10 + (at[0] - '0'), 100_000)
            at      += 1
        }

        exponent += negative ? -written : written
    }

    // One exact operation rounds correctly; anything else goes through the complete reader.
    var value: f64
    if digits <= TooManyDigits and mantissa < 1_u64 << 53 and exponent >= -22 and exponent <= 22
    {
        value = exponent < 0 ? cast(f64, mantissa) / ExactPowers[-exponent] : cast(f64, mantissa) * ExactPowers[exponent]
    }
    else
    {
        value = readLongFloat(Swag.makeString(text, at - text))
    }

    // A suffix that is incomplete is the next token.
    var kind = TokenKind.FloatLiteral
    let end  = at
    switch at[0] | 32
    {
    case 'f':
        at += 1

    case 'l':
        if (at[1] | 32) == 'f'
        {
            kind = .DoubleLiteral
            at   += 2
        }

    case 'h':
        if (at[1] | 32) == 'f'
        {
            kind = .Float16Literal
            at   += 2
        }
    }

    var result = Literal{kind, cast #bit (u64, value), at}
    if at != end and not isReal and not lenient
    {
        result.error = "the float literal needs a decimal point or an exponent"
    }

    return result
}

private func readLongFloat(text: string)->f64
{
    // The text is a well formed number, so the reader accepts it.
    let number = expect StrConv.parseF64(text)
    return number.ovf ? Swag.F64.Inf : number.value
}
