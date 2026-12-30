#global #[Swag.StrictSafety, Swag.NeverLocks]

// @LICENCE: BSD-3-Clause
// @ORIGIN: Go standard library, https://github.com/golang/go
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#go-standard-library

#global namespace StrConv
#global namespace Dtoa
#global #[Swag.Safety(.Overflow | .NaN, false)]

using Globalization

// Formats `mant * 2^exp`, rounded to `prec` digits with exact multiprecision arithmetic.
func dtoa(dst: *ConcatBuffer, prec: s64, fmt: u8, neg, forceSign: bool, mant: u64, exp: s64, numberFormat: NumberFormatInfo)
    where ends dst.firstBucket
{
    var d: Decimal
    d.assign(mant)
    d.shift(cast(s32, exp) - Swag.F64.MantBits)

    switch fmt
    {
    case 'e'_u8, 'E'_u8: d.round(prec + 1)
    case 'f'_u8:         d.round(d.dp + prec)
    case 'g'_u8, 'G'_u8: d.round(prec == 0 ? 1 : prec)
    }

    formatDigits(dst, neg, forceSign, DecimalSlice{d.d, d.nd, d.dp}, prec, fmt, numberFormat)
}

// Writes the sign of a number, if it has one to show.
private func addSign(dst: *ConcatBuffer, neg, forceSign: bool, numberFormat: NumberFormatInfo)
    where ends dst.firstBucket
{
    if neg or forceSign
    {
        dst.addNative(neg ? numberFormat.negativeSign : numberFormat.positiveSign)
    }
}

// Copies `count` digits of `d` from index `from` to the index `at` of `target`, which has room for 24 bytes there.
// Shortest digits number at most 17, so three 8-byte moves copy them when `d` has 24 bytes there.
#[Swag.Inline]
private func copyDigits(target: [..] u8, at: u64, d: DecimalSlice, from, count: s64)
{
    let source = cast(u64, from)
    if source + 24 <= d.d.count
    {
        Slice.storeAt(target, at, Slice.loadAt!{u64}(d.d, source))
        Slice.storeAt(target, at + 8, Slice.loadAt!{u64}(d.d, source + 8))
        Slice.storeAt(target, at + 16, Slice.loadAt!{u64}(d.d, source + 16))
    }
    else
    {
        let size = cast(u64, count)
        Slice.copy(target[at until at + size], d.d[source until source + size])
    }
}

// Shortest binary64 has at most 17 digits, and general notation bounds the padding.
func formatShortestGeneral(dst: *ConcatBuffer, neg, forceSign: bool, d: DecimalSlice, fmt: u8, numberFormat: NumberFormatInfo)
    where ends dst.firstBucket
{
    // A token fits in 32 bytes, and a digit copy starting within it may write 24 bytes.
    var token: [48] u8
    var next = 0_u64
    if neg or forceSign
    {
        token[next] = neg ? numberFormat.negativeSign : numberFormat.positiveSign
        next        += 1
    }

    let exponent = d.dp - 1
    if exponent < -4 or exponent >= 6
    {
        token[next] = d.nd ? d.d[0] : '0'_u8
        next        += 1
        if d.nd > 1
        {
            token[next] = numberFormat.decimalSeparator
            copyDigits(token, next + 1, d, 1, d.nd - 1)
            next += cast(u64, d.nd)
        }

        let magnitude = cast(u64, exponent < 0 ? -exponent : exponent)
        token[next]     = fmt + 'e'_u8 - 'g'_u8
        token[next + 1] = exponent < 0 ? '-'_u8 : '+'_u8
        next            += 2
        if magnitude >= 100
        {
            token[next] = '0'_u8 + cast(u8, magnitude / 100)
            next        += 1
        }

        token[next]     = '0'_u8 + cast(u8, (magnitude / 10) % 10)
        token[next + 1] = '0'_u8 + cast(u8, magnitude % 10)
        next            += 2
    }
    else
    {
        let point         = Math.max(d.dp, 0)
        let integerDigits = Math.min(point, d.nd)
        if integerDigits
        {
            copyDigits(token, next, d, 0, integerDigits)
            next += cast(u64, integerDigits)
        }

        let integerZeros = cast(u64, Math.max(d.dp, 1) - integerDigits)
        if integerZeros
        {
            Slice.fill(token[next until next + integerZeros], '0')
            next += integerZeros
        }

        if d.nd > point
        {
            token[next] = numberFormat.decimalSeparator
            next        += 1
            let leadingZeros = cast(u64, -Math.min(d.dp, 0))
            if leadingZeros
            {
                Slice.fill(token[next until next + leadingZeros], '0')
                next += leadingZeros
            }

            let fractionDigits = cast(u64, d.nd - point)
            copyDigits(token, next, d, point, cast(s64, fractionDigits))
            next += fractionDigits
        }
    }

    dst.addBytes(token[until next], contiguous: false)
}

func formatDigits(dst: *ConcatBuffer, neg, forceSign: bool, digs: DecimalSlice, precision: s64, fmt: u8, numberFormat: NumberFormatInfo)
    where ends dst.firstBucket
{
    var prec = precision
    switch fmt
    {
    case 'e'_u8, 'E'_u8:
        return fmtE(dst, neg, forceSign, digs, prec, fmt, numberFormat)

    case 'f'_u8:
        return fmtF(dst, neg, forceSign, digs, prec, numberFormat)

    case 'g'_u8, 'G'_u8:

        // trailing fractional zeros in 'e' form will be trimmed.
        var eprec = prec
        if eprec > digs.nd and digs.nd >= digs.dp
        {
            eprec = digs.nd
        }

        // %e is used if the exponent from the conversion
        // is less than -4 or greater than or equal to the precision.
        let exp = digs.dp - 1
        if exp < -4 or exp >= eprec
        {
            prec = Math.min(prec, digs.nd)
            return fmtE(dst, neg, forceSign, digs, prec - 1, fmt + 'e'_u8 - 'g'_u8, numberFormat)
        }

        if prec > digs.dp
        {
            prec = digs.nd
        }

        return fmtF(dst, neg, forceSign, digs, Math.max(prec - digs.dp, 0), numberFormat)
    }
}

func fmtE(dst: *ConcatBuffer, neg, forceSign: bool, d: DecimalSlice, prec: s64, fmt: u8, numberFormat: NumberFormatInfo)
    where ends dst.firstBucket
    where dst.firstBucket apart from d
{
    addSign(dst, neg, forceSign, numberFormat)

    // first digit
    dst.addNative(d.nd ? d.d[0] : '0'_u8)

    // .moredigits
    if prec > 0
    {
        dst.addNative(numberFormat.decimalSeparator)
        let written = Math.min(d.nd, prec + 1)
        if written > 1
        {
            dst.addBytes(d.d[1 until written])
        }

        for _ in Math.max(written, 1) until prec + 1
        {
            dst.addNative('0'_u8)
        }
    }

    // e±
    dst.addNative(fmt)
    let exponent  = d.nd ? d.dp - 1 : 0
    let magnitude = Math.abs(exponent)
    dst.addNative(exponent < 0 ? '-'_u8 : '+'_u8)

    // dd or ddd
    if magnitude >= 100
    {
        dst.addNative(cast(u8, magnitude / 100 + '0'))
    }

    dst.addNative(cast(u8, (magnitude / 10) % 10 + '0'))
    dst.addNative(cast(u8, magnitude % 10 + '0'))
}

func fmtF(dst: *ConcatBuffer, neg, forceSign: bool, d: DecimalSlice, prec: s64, numberFormat: NumberFormatInfo)
    where ends dst.firstBucket
    where dst.firstBucket apart from d
{
    addSign(dst, neg, forceSign, numberFormat)

    // integer, padded with zeros as needed.
    if d.dp > 0
    {
        let written = Math.min(d.nd, d.dp)
        dst.addBytes(d.d[until written])
        for _ in written until d.dp
        {
            dst.addNative('0'_u8)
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
            let j = d.dp + i
            dst.addNative(0 <= j and j < d.nd ? d.d[j] : '0'_u8)
        }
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
    where ends buf.firstBucket
{
    appendWithFormat(buf, val, fmt, precision, forceSign, deref currentNumberFormat())
}

// Appends a float with JSON's culture-independent decimal point and signs.
public func appendInvariant(buf: *ConcatBuffer, val: f64, fmt: u8, precision: s64, forceSign: bool)
    where ends buf.firstBucket
{
    appendWithFormat(buf, val, fmt, precision, forceSign, NumberFormatInfo{})
}

func appendWithFormat(buf: *ConcatBuffer, val: f64, fmt: u8, precision: s64, forceSign: bool, numberFormat: NumberFormatInfo)
    where ends buf.firstBucket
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

    if prec < 0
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
                var start = digits.count - StrConv.writeAsciiDecimal(digits, integer, false).count
                if neg or forceSign
                {
                    start         -= 1
                    digits[start] = neg ? numberFormat.negativeSign : numberFormat.positiveSign
                }

                buf.addBytes(digits[start to], contiguous: false)
                return
            }
        }

        // Shortest digits fill at most 18 bytes; the rest lets the general format copy 24 at once.
        var tmp: [48] u8
        var digs = DecimalSlice{tmp, 0, 0}
        ryuShortest(ref digs, mant, exp - cast(s64, Swag.F64.MantBits))
        if fmt == 'g' or fmt == 'G'
        {
            return formatShortestGeneral(buf, neg, forceSign, digs, fmt, numberFormat)
        }

        prec = Math.max(fmt == 'f' ? digs.nd - digs.dp : digs.nd - 1, 0)
        return formatDigits(buf, neg, forceSign, digs, prec, fmt, numberFormat)
    }

    if fmt != 'f'_u8
    {
        // Fixed number of digits.
        let isGeneral = fmt == 'g' or fmt == 'G'
        if isGeneral
        {
            prec = Math.max(prec, 1)
        }

        // try fast algorithm when the number of digits is reasonable.
        let digits = isGeneral ? prec : prec + 1
        if digits <= 15
        {
            var tmp: [24] u8
            var digs = DecimalSlice{tmp, 0, 0}
            var f    = FloatExt{mant, exp - cast(s64, Swag.F64.MantBits)}
            if f.fixedDecimal(ref digs, digits)
            {
                return formatDigits(buf, neg, forceSign, digs, prec, fmt, numberFormat)
            }
        }
    }

    return dtoa(buf, prec, fmt, neg, forceSign, mant, exp, numberFormat)
}
