// @LICENCE: BSD-3-Clause
// @ORIGIN: Go standard library, https://github.com/golang/go
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /bin/THIRDPARTY.md#go-standard-library

#global namespace StrConv
#global namespace Dtoa
#global #[Swag.Safety(.Overflow | .NaN, false)]

using Globalization

func dtoa(dst: *ConcatBuffer, precision: s64, fmt: u8, neg, forceSign: bool, mant: u64, exp: s64, numberFormat: NumberFormatInfo)
{
    var prec = precision

    var d: Decimal
    d.assign(mant)
    d.shift(cast(s32, exp) - Swag.F64.MantBits)

    var digs: DecimalSlice
    digs.neg = false
    let shortest = prec < 0
    if shortest
    {
        roundShortest(ref d, mant, exp)
        digs.d  = d.d
        digs.nd = d.nd
        digs.dp = d.dp

        // Precision for shortest representation mode.
        switch fmt
        {
        case 'e'_u8, 'E'_u8: prec = digs.nd - 1
        case 'f'_u8:         prec = Math.max(digs.nd - digs.dp, 0)
        case 'g'_u8, 'G'_u8: prec = digs.nd
        }
    }
    else
    {
        // Round appropriately.
        switch fmt
        {
        case 'e'_u8, 'E'_u8: d.round(prec + 1)
        case 'f'_u8:         d.round(d.dp + prec)
        case 'g'_u8, 'G'_u8: d.round(prec == 0 ? 1 : prec)
        }

        digs.d  = d.d
        digs.nd = d.nd
        digs.dp = d.dp
    }

    formatDigits(dst, shortest, neg, forceSign, digs, prec, fmt, numberFormat)
}

// Copies `count` digits of `d` from index `from` to `destination`, which has room for 24 bytes.
// Shortest digits number at most 17, so three 8-byte moves copy them when `d` has 24 bytes there.
#[Swag.Inline]
private func copyDigits(destination: [*] u8, d: DecimalSlice, from, count: s64)
{
    let source = d.d.buffer + from
    if cast(u64, from) + 24 <= d.d.count
    {
        let words  = cast([*] const u64, source)
        let target = cast([*] u64, destination)
        target[0] = words[0]
        target[1] = words[1]
        target[2] = words[2]
    }
    else
    {
        Memory.copy(destination, source, cast(u64, count))
    }
}

// Shortest binary64 has at most 17 digits, and general notation bounds the padding.
private func formatShortestGeneral(dst: *ConcatBuffer, neg, forceSign: bool, d: DecimalSlice, fmt: u8, numberFormat: NumberFormatInfo)
{
    // A token fits in 32 bytes, and a digit copy starting within it may write 24 bytes.
    var token: [48] u8
    let start = cast([*] u8, ref token[0])
    var next  = start
    if neg or forceSign
    {
        deref next = neg ? numberFormat.negativeSign : numberFormat.positiveSign
        next       += 1
    }

    let exponent = d.dp - 1
    if exponent < -4 or exponent >= 6
    {
        deref next = d.nd ? d.d[0] : '0'_u8
        next       += 1
        if d.nd > 1
        {
            deref next = numberFormat.decimalSeparator
            copyDigits(next + 1, d, 1, d.nd - 1)
            next += cast(u64, d.nd)
        }

        let magnitude = cast(u64, exponent < 0 ? -exponent : exponent)
        next[0] = fmt + 'e'_u8 - 'g'_u8
        next[1] = exponent < 0 ? '-'_u8 : '+'_u8
        next    += 2
        if magnitude >= 100
        {
            deref next = '0'_u8 + cast(u8, magnitude / 100)
            next       += 1
        }

        next[0] = '0'_u8 + cast(u8, (magnitude / 10) % 10)
        next[1] = '0'_u8 + cast(u8, magnitude % 10)
        next    += 2
    }
    else
    {
        let point         = Math.max(d.dp, 0)
        let integerDigits = Math.min(point, d.nd)
        if integerDigits
        {
            copyDigits(next, d, 0, integerDigits)
            next += cast(u64, integerDigits)
        }

        let integerZeros = cast(u64, Math.max(d.dp, 1) - integerDigits)
        if integerZeros
        {
            Memory.set(next, '0', integerZeros)
            next += integerZeros
        }

        if d.nd > point
        {
            deref next = numberFormat.decimalSeparator
            next       += 1
            let leadingZeros = cast(u64, -Math.min(d.dp, 0))
            if leadingZeros
            {
                Memory.set(next, '0', leadingZeros)
                next += leadingZeros
            }

            let fractionDigits = cast(u64, d.nd - point)
            copyDigits(next, d, point, cast(s64, fractionDigits))
            next += fractionDigits
        }
    }

    dst.addBytes(Swag.makeSlice(start, cast(u64, next - start)), contiguous: false)
}

func formatDigits(dst: *ConcatBuffer, shortest: bool, neg, forceSign: bool, digs: DecimalSlice, precision: s64, fmt: u8, numberFormat: NumberFormatInfo)
{
    var prec = precision
    switch fmt
    {
    case 'e'_u8, 'E'_u8:
        return fmtE(dst, neg, forceSign, digs, prec, fmt, numberFormat)

    case 'f'_u8:
        return fmtF(dst, neg, forceSign, digs, prec, numberFormat)

    case 'g'_u8, 'G'_u8:
        if shortest and digs.nd <= 17
        {
            return formatShortestGeneral(dst, neg, forceSign, digs, fmt, numberFormat)
        }

        // trailing fractional zeros in 'e' form will be trimmed.
        var eprec = prec
        if eprec > digs.nd and digs.nd >= digs.dp
        {
            eprec = digs.nd
        }

        // %e is used if the exponent from the conversion
        // is less than -4 or greater than or equal to the precision.
        if shortest
        {
            eprec = 6
        }

        let exp = digs.dp - 1
        if exp < -4 or exp >= eprec
        {
            if prec > digs.nd
            {
                prec = digs.nd
            }

            return fmtE(dst, neg, forceSign, digs, prec - 1, cast(u8, (fmt + 'e'_u8 - 'g'_u8)), numberFormat)
        }

        if prec > digs.dp
        {
            prec = digs.nd
        }

        return fmtF(dst, neg, forceSign, digs, Math.max(prec - digs.dp, 0), numberFormat)
    }
}

func fmtE(dst: *ConcatBuffer, neg, forceSign: bool, d: DecimalSlice, prec: s64, fmt: u8, numberFormat: NumberFormatInfo)
{
    // sign
    if neg
    {
        dst.addNative(numberFormat.negativeSign)
    }
    else if forceSign
    {
        dst.addNative(numberFormat.positiveSign)
    }

    // first digit
    var ch = '0'_u8
    if d.nd != 0
    {
        ch = d.d[0]
    }

    dst.addNative(ch)

    // .moredigits
    if prec > 0
    {
        dst.addNative(numberFormat.decimalSeparator)
        var i = 1_s64
        let m = Math.min(d.nd, prec + 1)
        if i < m
        {
            dst.addBytes(Swag.makeSlice(ref d.d[i], m - i))
            i = m
        }

        while i <= prec
        {
            dst.addBytes("0")
            i += 1
        }
    }

    // e±
    dst.addNative(fmt)
    var exp = d.dp - 1
    if d.nd == 0
    {
        exp = 0
    }

    if exp < 0
    {
        ch  = '-'_u8
        exp = -exp
    }
    else
    {
        ch = '+'_u8
    }

    dst.addNative(ch)

    // dd or ddd
    switch
    {
    case exp < 10:
        dst.addNative('0'_u8)
        dst.addNative(cast(u8, (exp + '0'_u8)))

    case exp < 100:
        dst.addNative(cast(u8, ((exp / 10) + '0'_u8)))
        dst.addNative(cast(u8, ((exp % 10) + '0'_u8)))

    default:
        dst.addNative(cast(u8, ((exp / 100) + '0'_u8)))
        dst.addNative(cast(u8, (((exp / 10) % 10) + '0'_u8)))
        dst.addNative(cast(u8, ((exp % 10) + '0'_u8)))
    }
}

func fmtF(dst: *ConcatBuffer, neg, forceSign: bool, d: DecimalSlice, prec: s64, numberFormat: NumberFormatInfo)
{
    // sign
    if neg
    {
        dst.addNative(numberFormat.negativeSign)
    }
    else if forceSign
    {
        dst.addNative(numberFormat.positiveSign)
    }

    // integer, padded with zeros as needed.
    if d.dp > 0
    {
        var m = Math.min(d.nd, d.dp)
        dst.addBytes(Swag.makeSlice(ref d.d[0], m))
        while m < d.dp
        {
            dst.addNative('0'_u8)
            m += 1
        }
    }
    else
    {
        dst.addNative('0'_u8)
    }

    // fraction
    if prec > 0
    {
        dst.addNative(numberFormat.decimalSeparator)
        for i in prec
        {
            var ch = '0'_u8
            let j  = d.dp + i
            if 0 <= j and j < d.nd
            {
                ch = d.d[j]
            }

            dst.addNative(ch)
        }
    }
}

// roundShortest rounds d (= mant * 2^exp) to the shortest number of digits
// that will let the original floating point value be precisely reconstructed.
// Formatting uses `ryuShortest`; this exact multiprecision path is its reference.
func roundShortest(d: *Decimal, mant: u64, exp: s64)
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
    var upper: Decimal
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

    var lower: Decimal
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

        // If it's okay to: either, then round to the nearest one.
        // If it's okay to: only one,: it.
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

// Appends the text of `val` to `buf`, in the format `fmt` with `precision` digits.
//
// The format `fmt` is one of:
// | e | -d.dddde±dd, a decimal exponent
// | E | -d.ddddE±dd, a decimal exponent
// | f | -ddd.dddd, no exponent
// | g | 'e' for large exponents, 'f' otherwise
// | G | 'E' for large exponents, 'f' otherwise
//
// A negative `precision` writes only as many digits as `val` needs to be exact. `forceSign` also
// writes the sign of a positive value. A NaN is written `NaN` and an infinity `+Inf` or `-Inf`.
public func append(buf: *ConcatBuffer, val: f64, fmt: u8, precision: s64, forceSign: bool)
{
    appendWithFormat(buf, val, fmt, precision, forceSign, g_CultureInfo.numberFormat)
}

// Appends a float with JSON's culture-independent decimal point and signs.
public func appendInvariant(buf: *ConcatBuffer, val: f64, fmt: u8, precision: s64, forceSign: bool)
{
    var numberFormat: NumberFormatInfo
    appendWithFormat(buf, val, fmt, precision, forceSign, numberFormat)
}

func appendWithFormat(buf: *ConcatBuffer, val: f64, fmt: u8, precision: s64, forceSign: bool, numberFormat: NumberFormatInfo)
{
    let bits: u64 = cast #bit (u64, val)

    var prec = precision
    let neg  = bits >> (Swag.F64.ExpBits + Swag.F64.MantBits) != 0
    var exp  = cast(s64, (bits >> Swag.F64.MantBits)) & ((1 << Swag.F64.ExpBits) - 1)
    var mant = bits & ((1_u64 << Swag.F64.MantBits) - 1)

    switch exp
    {
    case (1 << Swag.F64.ExpBits) - 1:
        var s: string
        switch
        {
        case mant != 0: s = "NaN"
        case neg:       s = "-Inf"
        default:        s = "+Inf"
        }

        buf.addBytes(s)
        return

    case 0:
        exp += 1

    default:
        mant |= 1_u64 << Swag.F64.MantBits
    }

    exp += Swag.F64.Bias

    var ok       = false
    let shortest = prec < 0
    if shortest
    {
        // Shortest g/G uses fixed notation below 10^6. Such exact integers occupy
        // at most 20 significant bits, so nonzero low mantissa bits rule them out.
        const MaxFixedExponent = 19
        const FractionMask     = (1_u64 << (Swag.F64.MantBits - MaxFixedExponent)) - 1
        if not (bits & FractionMask) and
           (fmt == 'g' or fmt == 'G') and
           (not mant or (exp >= 0 and exp <= MaxFixedExponent))
        {
            let shift   = mant ? cast(u32, Swag.F64.MantBits - exp) : 0_u32
            let integer = mant >> shift
            if integer < 1_000_000 and integer << shift == mant
            {
                var digits: [8] u8
                let end   = cast([*] u8, ref digits[0]) + digits.count
                var start = StrConv.writeAsciiDecimal(end, integer, false)
                if neg or forceSign
                {
                    start       -= 1
                    deref start = neg ? numberFormat.negativeSign : numberFormat.positiveSign
                }

                buf.addBytes(Swag.makeSlice(start, cast(u64, end - start)), contiguous: false)
                return
            }
        }

        // Shortest digits fill at most 18 bytes; the rest lets the general format copy 24 at once.
        var tmp:  [48] u8
        var digs: DecimalSlice
        digs.d   = tmp
        digs.nd  = 0
        digs.dp  = 0
        digs.neg = false
        ryuShortest(ref digs, mant, exp - cast(s64, Swag.F64.MantBits))
        if fmt == 'g' or fmt == 'G'
        {
            return formatShortestGeneral(buf, neg, forceSign, digs, fmt, numberFormat)
        }

        // Precision for shortest representation mode.
        switch fmt
        {
        case 'e'_u8, 'E'_u8: prec = Math.max(digs.nd - 1, 0)
        case 'f'_u8:         prec = Math.max(digs.nd - digs.dp, 0)
        case 'g'_u8, 'G'_u8: prec = digs.nd
        }

        return formatDigits(buf, shortest, neg, forceSign, digs, prec, fmt, numberFormat)
    }
    else if fmt != 'f'_u8
    {
        // Fixed number of digits.
        var digits = prec
        switch fmt
        {
        case 'e'_u8, 'E'_u8:
            digits += 1

        case 'g'_u8, 'G'_u8:
            if prec == 0
            {
                prec = 1
            }

            digits = prec
        }

        // try fast algorithm when the number of digits is reasonable.
        if digits <= 15
        {
            var tmp:  [24] u8
            var digs: DecimalSlice
            digs.d   = tmp
            digs.nd  = 0
            digs.dp  = 0
            digs.neg = false
            var f = FloatExt{mant, exp - cast(s64, Swag.F64.MantBits), neg}
            ok = f.fixedDecimal(ref digs, digits)
            if ok
            {
                return formatDigits(buf, shortest, neg, forceSign, digs, prec, fmt, numberFormat)
            }
        }
    }

    return dtoa(buf, prec, fmt, neg, forceSign, mant, exp, numberFormat)
}
