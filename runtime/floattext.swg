#global #[Swag.StrictSafety, Swag.NeverLocks]

// Space for the fixed-point and scientific forms, including the null terminator.
internal const FloatTextCapacity = 64

// Writes the floating-point text and returns the index of the null terminator.
internal func __writeFloatText(buffer: *[FloatTextCapacity] u8, value: f64)->u64
{
    let bytes = (deref buffer)[0 to]
    if value != value
    {
        return writeSpecialFloat(bytes, "nan")
    }

    if value > Swag.F64.Max or value < -Swag.F64.Max
    {
        return writeSpecialFloat(bytes, value < 0 ? "-inf" : "inf")
    }

    // The fixed-point path narrows its integer part to s64.
    if value >= cast(f64, Swag.S64.Max) or value < cast(f64, Swag.S64.Min)
    {
        return writeScientificFloat(bytes, value)
    }

    const FractionDigits = 8
    const FractionScale  = 100_000_000_s64

    var integer  = cast(s64, value)
    var fraction = value - cast(f64, integer)
    if fraction < 0
    {
        fraction = -fraction
    }

    for _ in FractionDigits
    {
        fraction *= 10
    }

    var decimals = cast(s64, fraction)
    if fraction - decimals > 0.5
    {
        decimals += 1
    }

    if decimals == FractionScale
    {
        integer  += value < 0 ? -1 : 1
        decimals = 0
    }

    // An integer part of zero carries no sign of its own.
    var cursor = 0_u64
    if integer == 0 and value < 0
    {
        bytes[cursor] = '-'
        cursor        += 1
    }

    cursor        = writeSignedDecimalDigits(bytes, cursor, integer)
    bytes[cursor] = '.'
    cursor        += 1

    // Count padding after rounding: a carry can consume a leading fractional zero.
    if decimals
    {
        var place = FractionScale / 10
        while decimals < place
        {
            bytes[cursor] = '0'
            cursor        += 1
            place         /= 10
        }
    }

    return writeSignedDecimalDigits(bytes, cursor, decimals)
}

private func writeSpecialFloat(bytes: [..] u8, text: string)->u64
{
    for i in text.count
    {
        bytes[i] = text[i]
    }

    bytes[text.count] = 0
    return text.count
}

private func writeScientificFloat(bytes: [..] u8, value: f64)->u64
{
    var mantissa = value < 0 ? -value : value
    var exponent = 0_s64
    while mantissa >= 10
    {
        mantissa /= 10
        exponent += 1
    }

    var cursor = 0_u64
    if value < 0
    {
        bytes[cursor] = '-'
        cursor        += 1
    }

    let firstDigit = cast(u8, mantissa)
    bytes[cursor]  = cast(u8, '0') + firstDigit
    cursor         += 1
    mantissa       = (mantissa - firstDigit) * 10
    bytes[cursor]  = '.'
    cursor         += 1

    // Seventeen significant digits retain the useful precision of an f64.
    for _ in 16
    {
        let digit     = cast(u8, mantissa)
        bytes[cursor] = cast(u8, '0') + digit
        cursor        += 1
        mantissa      = (mantissa - digit) * 10
    }

    bytes[cursor] = 'e'
    cursor        += 1
    if exponent >= 0
    {
        bytes[cursor] = '+'
        cursor        += 1
    }

    return writeSignedDecimalDigits(bytes, cursor, exponent)
}
