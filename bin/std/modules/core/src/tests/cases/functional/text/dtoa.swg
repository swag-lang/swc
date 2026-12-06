#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

// Formats `value` in shortest mode through the exact decimal reference, which rounds a
// multiprecision decimal instead of scaling by a power of ten.
func appendShortestReference(buf: *ConcatBuffer, value: f64, fmt: u8)
{
    let bits = cast #bit (u64, value)
    let neg  = bits >> 63 != 0
    var exp  = cast(s64, (bits >> Swag.F64.MantBits) & 0x7FF)
    var mant = bits & ((1_u64 << Swag.F64.MantBits) - 1)
    if exp == 0
    {
        exp = 1
    }
    else
    {
        mant |= 1_u64 << Swag.F64.MantBits
    }

    var numberFormat: Globalization.NumberFormatInfo
    StrConv.Dtoa.dtoa(buf, -1, fmt, neg, false, mant, exp + Swag.F64.Bias, numberFormat)
}

// Shortest `g`, `e` and `f` text matches the exact reference and reads back as the same bits.
func requireShortest(value: f64)
{
    var actual:   ConcatBuffer
    var expected: ConcatBuffer
    for fmt in ['g'_u8, 'e'_u8, 'f'_u8]
    {
        actual.clear()
        expected.clear()
        StrConv.Dtoa.appendInvariant(ref actual, value, fmt, -1, false)
        appendShortestReference(ref expected, value, fmt)
        let text = actual.toString()
        Swag.require(text == expected.toString())

        let parsed = expect StrConv.parseF64Invariant(text)
        Swag.require(cast #bit (u64, parsed.value) == cast #bit (u64, value))
    }
}

// Special values and the boundaries of the binary64 range.
#test
{
    let boundaryTexts = ["0", "-0", "1", "5e-324", "-5e-324", "2.225073858507201e-308", "2.2250738585072014e-308", "1.7976931348623157e+308", "-1.7976931348623157e+308"]
    var buffer: ConcatBuffer
    for value, index in [0.0_f64, -0.0, 1.0, 5e-324, -5e-324, 2.2250738585072009e-308, 2.2250738585072014e-308, 1.7976931348623157e308, -1.7976931348623157e308]
    {
        buffer.clear()
        StrConv.Dtoa.appendInvariant(ref buffer, value, 'g', -1, false)
        Swag.require(buffer.toString() == boundaryTexts[index])
        if index >= 2
        {
            requireShortest(value)
        }
    }

    let specialTexts = ["+Inf", "-Inf", "NaN"]
    for value, index in [Swag.F64.Inf, Swag.F64.NegInf, Swag.F64.NaN]
    {
        buffer.clear()
        StrConv.Dtoa.appendInvariant(ref buffer, value, 'g', -1, false)
        Swag.require(buffer.toString() == specialTexts[index])
    }

    buffer.clear()
    StrConv.Dtoa.appendInvariant(ref buffer, 0.1, 'e', -1, false)
    StrConv.Dtoa.appendInvariant(ref buffer, 123456.789, 'f', -1, false)
    StrConv.Dtoa.appendInvariant(ref buffer, 1e23, 'g', -1, false)
    Swag.require(buffer.toString() == "1e-01123456.7891e+23")
}

// Random bit patterns over the whole binary64 range, random values of every exponent near one,
// powers of two and ten, and widened binary32 values.
#test
{
    var seed = 0x9E3779B97F4A7C15_u64

    func next(state: *u64)->u64
    {
        deref state ^= deref state << 13
        deref state ^= deref state >> 7
        deref state ^= deref state << 17
        return deref state
    }

    for 1500
    {
        let bits = next(ref seed)
        if (bits >> Swag.F64.MantBits) & 0x7FF != 0x7FF and bits << 1 != 0
        {
            requireShortest(cast #bit (f64, bits))
        }

        let near = (next(ref seed) & 0x800F_FFFF_FFFF_FFFF) | (cast(u64, 1023 - 40 + (next(ref seed) % 80)) << Swag.F64.MantBits)
        requireShortest(cast #bit (f64, near))

        let narrow = next(ref seed)
        if (narrow >> Swag.F32.MantBits) & 0xFF != 0xFF and narrow & 0x7FFF_FFFF != 0
        {
            requireShortest(cast(f64, cast #bit (f32, cast(u32, narrow & 0xFFFF_FFFF))))
        }
    }

    var power = 1.0_f64
    for 1074
    {
        power *= 0.5
        requireShortest(power)
        requireShortest(cast #bit (f64, cast #bit (u64, power) + 1))
        requireShortest(cast #bit (f64, cast #bit (u64, power) - 1))
    }

    power = 1.0
    for 1023
    {
        power *= 2.0
        requireShortest(power)
        requireShortest(cast #bit (f64, cast #bit (u64, power) - 1))
    }

    var decade = 1.0_f64
    for 308
    {
        decade *= 10.0
        requireShortest(decade)
        requireShortest(1.0 / decade)
    }
}
