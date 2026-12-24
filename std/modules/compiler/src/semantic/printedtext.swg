#global internal
#global namespace Semantic

using Core

// Adds a float to a text as `Swag.print` writes it: a single zero after a whole number, or eight decimals.
func appendPrinted(text: *String, value: f64)
{
    if not Math.isFinite(value)
    {
        text.append(value != value ? "nan" : value < 0 ? "-inf" : "inf")
        return
    }

    let size = Math.abs(value)
    if size >= 9.2e18
    {
        appendScientific(text, value)
        return
    }

    var integer = cast(u64, size)
    var decimal = cast(u64, (size - cast(f64, integer)) * 1e8 + 0.5)
    if decimal >= 100_000_000
    {
        integer += 1
        decimal = 0
    }

    text.append(value < 0 ? "-" : "")
    text.appendFormat("%.", integer)
    var place = 10_000_000_u64
    while decimal != 0 and decimal < place
    {
        text.append("0")
        place /= 10
    }

    text.appendFormat("%", decimal)
}

// Adds a float that is too large for its whole part to be an integer.
private func appendScientific(text: *String, value: f64)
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
{
    switch call
    {
    case .PrintSigned: text.appendFormat("%", cast #bit (s64, bits))
    case .PrintFloat:  appendPrinted(text, cast #bit (f64, bits))
    case .PrintBool:   text.append(bits & 0xFF != 0 ? "true" : "false")
    default:           text.appendFormat("%", bits)
    }
}
