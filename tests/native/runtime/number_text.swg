#global private

// The runtime writes numbers without the standard library: 'Swag.print' and every panic message
// depend on these conversions, whose returned address is the end of the text.

func integerText(value: s64)->string
{
    var buffer: [32] u8
    let text:   [*] u8 = ref buffer[0]
    return keepText(text, Swag.testSignedText(text, value))
}

func unsignedText(value: u64)->string
{
    var buffer: [32] u8
    let text:   [*] u8 = ref buffer[0]
    return keepText(text, Swag.testUnsignedText(text, value))
}

func floatText(value: f64)->string
{
    var buffer: [64] u8
    let text:   [*] u8 = ref buffer[0]
    return keepText(text, Swag.testFloatText(text, value))
}

// Checks the terminator, then copies the text out of the caller's frame.
func keepText(text, end: [*] u8)->string
{
    Swag.require(deref end == 0)
    let count = cast(u64, end - text)
    Swag.require(count <= g_Text.count)
    Swag.memcpy(ref g_Text[0], text, count)
    return Swag.makeString(ref g_Text[0], count)
}

var g_Text: [64] u8

#test
{
    Swag.require(integerText(0) == "0")
    Swag.require(integerText(7) == "7")
    Swag.require(integerText(-10) == "-10")
    Swag.require(integerText(Swag.S64.Max) == "9223372036854775807")
    Swag.require(integerText(Swag.S64.Min) == "-9223372036854775808")

    Swag.require(unsignedText(0) == "0")
    Swag.require(unsignedText(1200) == "1200")
    Swag.require(unsignedText(Swag.U64.Max) == "18446744073709551615")
}

#test
{
    Swag.require(floatText(0) == "0.0")
    Swag.require(floatText(1.5) == "1.50000000")
    Swag.require(floatText(-0.25) == "-0.25000000")
    Swag.require(floatText(-12.0625) == "-12.06250000")
    Swag.require(floatText(3.00000005) == "3.00000005")

    // Rounding the last digit can carry into the integer part, on either side of zero.
    Swag.require(floatText(0.999999999) == "1.0")
    Swag.require(floatText(-0.999999999) == "-1.0")

    // An integer part beyond 's64' switches to scientific notation.
    Swag.require(floatText(1.0e19) == "1.0000000000000000e+19")
    Swag.require(floatText(-2.0e20) == "-2.0000000000000000e+20")

    Swag.require(floatText(Swag.F64.Inf) == "inf")
    Swag.require(floatText(Swag.F64.NegInf) == "-inf")
    Swag.require(floatText(Swag.F64.NaN) == "nan")
}
