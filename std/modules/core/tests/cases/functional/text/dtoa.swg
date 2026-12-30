#global #[Swag.StrictSafety]

// @LICENCE: BSD-3-Clause
// @ORIGIN: Go standard library, https://github.com/golang/go
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#go-standard-library

#global private

using Swag

// Rounds d (= mant * 2^exp) to the shortest number of digits that will let the original
// floating point value be precisely reconstructed. Formatting uses `ryuShortest`; this exact
// multiprecision path is its reference.
func roundShortest(d: *StrConv.Decimal, mant: u64, exp: s64)
{
    // If mantissa is zero, the number is zero; stop now.
    if mant == 0
    {
        d.nd = 0
        return
    }

    // Compute upper and lower such that any decimal number
    // between upper and lower (possibly inclusive)
    // will round to the original floating point number.

    // We may see at once that the number is already shortest.
    //
    // Suppose d is not denormal, so that 2^exp <= d < 10^dp.
    // The closest shorter number is at least 10^(dp-nd) away.
    // The lower/upper bounds computed below are at distance
    // at most 2^(exp-mantbits).
    //
    // So the number is already shortest if 10^(dp-nd) > 2^(exp-mantbits),
    // or equivalently log2(10)*(dp-nd) > exp-mantbits.
    // It is true if 332/100*(dp-nd) >= exp-mantbits (log2(10) > 3.32).
    let minexp = Swag.F64.Bias + 1     // minimum possible exponent
    if exp > minexp and 332 * (d.dp - d.nd) >= 100 * (exp - cast(s64, Swag.F64.MantBits))
    {
        // The number is already shortest.
        return
    }

    // d = mant << (exp - mantbits)
    // Next highest floating point number is mant+1 << exp-mantbits.
    // Our upper bound is halfway between, mant*2+1 << exp-mantbits-1.
    var upper: StrConv.Decimal
    upper.assign(mant * 2 + 1)
    upper.shift(cast(s32, exp) - cast(s32, Swag.F64.MantBits) - 1)

    // d = mant << (exp - mantbits)
    // Next lowest floating point number is mant-1 << exp-mantbits,
    // unless mant-1 drops the significant bit and exp is not the minimum exp,
    // in which case the next lowest is mant*2-1 << exp-mantbits-1.
    // Either way, call it mantlo << explo-mantbits.
    // Our lower bound is halfway between, mantlo*2+1 << explo-mantbits-1.
    var mantlo: u64
    var explo:  s64
    if mant > (1_u64 << Swag.F64.MantBits) or exp == minexp
    {
        mantlo = mant - 1
        explo  = exp
    }
    else
    {
        mantlo = mant * 2 - 1
        explo  = exp - 1
    }

    var lower: StrConv.Decimal
    lower.assign(mantlo * 2 + 1)
    lower.shift(cast(s32, explo) - cast(s32, Swag.F64.MantBits) - 1)

    // The upper and lower bounds are possible outputs only if
    // the original mantissa is even, so that IEEE round-to-even
    // would round to the original mantissa and not the neighbors.
    let inclusive = mant % 2 == 0

    // As we walk the digits we want to know whether rounding up would fall
    // within the upper bound. This is tracked by upperdelta:
    //
    // If upperdelta == 0, the digits of d and upper are the same so far.
    //
    // If upperdelta == 1, we saw a difference of 1 between d and upper on a
    // previous digit and subsequently only 9s for d and 0s for upper.
    // (Thus rounding up may fall outside the bound, if it is exclusive.)
    //
    // If upperdelta == 2, then the difference is greater than 1
    // and we know that rounding up falls within the bound.
    var upperdelta: u8

    // Now we can figure out the minimum number of digits required.
    // Walk along until d has distinguished itself from upper and lower.
    var ui = 0
    for
    {
        // lower, d, and upper may have the decimal points at different
        // places. In this case upper is the longest, so we iterate from
        // ui==0 and start li and mi at (possibly) -1.
        let mi = ui - upper.dp + d.dp
        if mi >= d.nd
        {
            break
        }

        let li = ui - upper.dp + lower.dp
        var l  = '0'_u8     // lower digit
        if li >= 0 and li < lower.nd
        {
            l = lower.d[li]
        }

        var m = '0'_u8     // middle digit
        if mi >= 0
        {
            m = d.d[mi]
        }

        var u = '0'_u8     // upper digit
        if ui < upper.nd
        {
            u = upper.d[ui]
        }

        // Okay to round down (truncate) if lower has a different digit
        // or if lower is inclusive and is exactly the result of rounding
        // down (i.e., and we have reached the final digit of lower).
        let okdown = l != m or inclusive and li + 1 == lower.nd

        switch
        {
        case upperdelta == 0 and m + 1 < u:

            // Example:
            // m = 12345xxx
            // u = 12347xxx
            upperdelta = 2

        case upperdelta == 0 and m != u:

            // Example:
            // m = 12345xxx
            // u = 12346xxx
            upperdelta = 1

        case upperdelta == 1 and (m != '9'_u8 or u != '0'_u8):

            // Example:
            // m = 1234598x
            // u = 1234600x
            upperdelta = 2
        }

        // Okay to round up if upper has a different digit and either upper
        // is inclusive or upper is bigger than the result of rounding up.
        let okup = upperdelta > 0 and (inclusive or upperdelta > 1 or ui + 1 < upper.nd)

        // If both directions are allowed, round to the nearest one. If only one is, take it.
        switch
        {
        case okdown and okup:
            d.round(mi + 1)
            return

        case okdown:
            d.roundDown(mi + 1)
            return

        case okup:
            d.roundUp(mi + 1)
            return
        }

        ui += 1
    }
}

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

    exp += Swag.F64.Bias

    var decimal: StrConv.Decimal
    decimal.assign(mant)
    decimal.shift(cast(s32, exp) - Swag.F64.MantBits)
    roundShortest(ref decimal, mant, exp)

    var numberFormat: Globalization.NumberFormatInfo
    let digits = StrConv.DecimalSlice{decimal.d, decimal.nd, decimal.dp}
    switch fmt
    {
    case 'g': StrConv.Dtoa.formatShortestGeneral(buf, neg, false, digits, fmt, numberFormat)
    case 'e': StrConv.Dtoa.fmtE(buf, neg, false, digits, digits.nd - 1, fmt, numberFormat)
    case 'f': StrConv.Dtoa.fmtF(buf, neg, false, digits, Math.max(digits.nd - digits.dp, 0), numberFormat)
    }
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

    for _ in 1500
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
    for _ in 1074
    {
        power *= 0.5
        requireShortest(power)
        requireShortest(cast #bit (f64, cast #bit (u64, power) + 1))
        requireShortest(cast #bit (f64, cast #bit (u64, power) - 1))
    }

    power = 1.0
    for _ in 1023
    {
        power *= 2.0
        requireShortest(power)
        requireShortest(cast #bit (f64, cast #bit (u64, power) - 1))
    }

    var decade = 1.0_f64
    for _ in 308
    {
        decade *= 10.0
        requireShortest(decade)
        requireShortest(1.0 / decade)
    }
}
