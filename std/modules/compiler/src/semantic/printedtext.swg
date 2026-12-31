#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Adds a float to a text as `Swag.print` writes it: a single zero after a whole number, or eight decimals.
func appendPrinted(text: *String, value: f64)
    where ends text.buffer
{
    if not Math.isFinite(value)
    {
        text.append(value != value ? "nan" : value < 0 ? "-inf" : "inf")
        return
    }

    // Use the signed range and rounding steps of __writeFloatText in runtime/floattext.swg.
    if value >= cast(f64, Swag.S64.Max) or value < cast(f64, Swag.S64.Min)
    {
        appendScientific(text, value)
        return
    }

    const FractionDigits = 8
    const FractionScale  = 100_000_000_s64

    var integer  = cast(s64, value)
    var fraction = Math.abs(value - cast(f64, integer))
    for _ in FractionDigits
    {
        fraction *= 10
    }

    var decimal = cast(s64, fraction)
    if fraction - cast(f64, decimal) > 0.5
    {
        decimal += 1
    }

    if decimal == FractionScale
    {
        integer += value < 0 ? -1 : 1
        decimal = 0
    }

    if integer == 0 and value < 0
    {
        text.append("-")
    }

    text.appendFormat("%.", integer)
    var place = FractionScale / 10
    while decimal != 0 and decimal < place
    {
        text.append("0")
        place /= 10
    }

    text.appendFormat("%", decimal)
}

// Adds a float that is too large for its whole part to be an integer.
private func appendScientific(text: *String, value: f64)
    where ends text.buffer
{
    var mantissa = Math.abs(value)
    var exponent = 0_u64
    while mantissa >= 10
    {
        mantissa /= 10
        exponent += 1
    }

    text.append(value < 0 ? "-" : "")
    for i in 17
    {
        let digit = cast(u8, mantissa)
        text.append(cast(u8, '0' + digit))
        text.append(i ? "" : ".")
        mantissa = (mantissa - cast(f64, digit)) * 10
    }

    text.appendFormat("e+%", exponent)
}

// Adds the value that a call of the running program would print, whose last argument is `bits`.
func appendPrinted(text: *String, call: RuntimeCall, bits: u64)
    where ends text.buffer
{
    switch call
    {
    case .PrintSigned: text.appendFormat("%", cast #bit (s64, bits))
    case .PrintFloat:  appendPrinted(text, cast #bit (f64, bits))
    case .PrintBool:   text.append(bits & 0xFF != 0 ? "true" : "false")
    default:           text.appendFormat("%", bits)
    }
}
