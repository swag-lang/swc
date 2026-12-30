#global #[Swag.StrictSafety]
#global private

// The runtime writes numbers without the standard library: 'Swag.print' and every panic message
// depend on these conversions, whose return value locates the terminator.

func integerTextMatches(value: s64, expected: string)->bool
{
    var buffer: [32] u8 = 0xA5
    let count = Swag.testSignedText(ref buffer, value)
    return textMatches(buffer, count, expected)
}

func unsignedTextMatches(value: u64, expected: string)->bool
{
    var buffer: [32] u8 = 0xA5
    let count = Swag.testUnsignedText(ref buffer, value)
    return textMatches(buffer, count, expected)
}

func floatTextMatches(value: f64, expected: string)->bool
{
    var buffer: [64] u8 = 0xA5
    let count = Swag.testFloatText(ref buffer, value)
    return textMatches(buffer, count, expected)
}

func textMatches(buffer: [..] const u8, count: u64, expected: string)->bool
{
    return count < buffer.count and
           buffer.count - count >= 2 and
           buffer[count] == 0 and
           buffer[count + 1] == 0xA5 and
           cast(string, buffer[until count]) == expected
}

#test
{
    Swag.require(integerTextMatches(0, "0"))
    Swag.require(integerTextMatches(7, "7"))
    Swag.require(integerTextMatches(-10, "-10"))
    Swag.require(integerTextMatches(Swag.S64.Max, "9223372036854775807"))
    Swag.require(integerTextMatches(Swag.S64.Min, "-9223372036854775808"))

    Swag.require(unsignedTextMatches(0, "0"))
    Swag.require(unsignedTextMatches(1200, "1200"))
    Swag.require(unsignedTextMatches(Swag.U64.Max, "18446744073709551615"))
}

#test
{
    Swag.require(floatTextMatches(0, "0.0"))
    Swag.require(floatTextMatches(1.5, "1.50000000"))
    Swag.require(floatTextMatches(-0.25, "-0.25000000"))
    Swag.require(floatTextMatches(-12.0625, "-12.06250000"))
    Swag.require(floatTextMatches(3.00000005, "3.00000005"))

    // Rounding the last digit can carry into the integer part, on either side of zero.
    Swag.require(floatTextMatches(0.999999999, "1.0"))
    Swag.require(floatTextMatches(-0.999999999, "-1.0"))

    // An integer part beyond 's64' switches to scientific notation.
    Swag.require(floatTextMatches(1.0e19, "1.0000000000000000e+19"))
    Swag.require(floatTextMatches(-2.0e20, "-2.0000000000000000e+20"))

    Swag.require(floatTextMatches(Swag.F64.Inf, "inf"))
    Swag.require(floatTextMatches(Swag.F64.NegInf, "-inf"))
    Swag.require(floatTextMatches(Swag.F64.NaN, "nan"))
}
