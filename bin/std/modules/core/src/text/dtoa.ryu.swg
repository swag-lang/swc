// @LICENCE: BSD-3-Clause
// @ORIGIN: Go standard library, https://github.com/golang/go
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /bin/THIRDPARTY.md#go-standard-library

#global namespace StrConv
#global namespace Dtoa
#global #[Swag.Safety(.Overflow, false)]

// Stores in `d` the shortest digits of `mant * 2^exp` that read back as the same binary64.
// Among several shortest candidates, the one closest to the value is chosen. This is the Ryu
// algorithm: the bounds of the rounding interval are scaled once by a 128-bit power of ten,
// then trimmed by constant divisors.
func ryuShortest(d: *DecimalSlice, mant: u64, exp: s64)
{
    if mant == 0
    {
        d.nd = 0
        d.dp = 0
        return
    }

    // An exact integer narrower than the mantissa has no admissible neighbour.
    if exp <= 0 and cast(s64, Swag.trailingZeros(mant)) >= -exp
    {
        let integer = mant >> cast(u32, -exp)
        ryuDigits(d, integer, integer, integer, true, false)
        return
    }

    // The interval (ml, mu) * 2^e2 rounds to the value mc * 2^e2. At the border of an exponent,
    // the lower neighbour is twice as close.
    var ml, mc, mu: u64
    var e2:         s64
    if mant != 1_u64 << Swag.F64.MantBits or exp == Swag.F64.Bias + 1 - cast(s64, Swag.F64.MantBits)
    {
        ml = 2 * mant - 1
        mc = 2 * mant
        mu = 2 * mant + 1
        e2 = exp - 1
    }
    else
    {
        ml = 4 * mant - 1
        mc = 4 * mant
        mu = 4 * mant + 2
        e2 = exp - 2
    }

    if e2 == 0
    {
        ryuDigits(d, ml, mc, mu, true, false)
        return
    }

    // Find 10^q larger than 2^-e2, then multiply the three bounds by it with 128-bit precision.
    // floor(x * log10(2)) is (x * 78913) >> 18 and floor(x * log2(10)) is (x * 108853) >> 15.
    let q = ((-e2 * 78913) >> 18) + 1

    var dl, dc, du:    u64
    var dl0, dc0, du0: bool
    if q == 0
    {
        // The power is 2^127, exact.
        dl  = ml << 8
        dc  = mc << 8
        du  = mu << 8
        e2  -= 8
        dl0 = true
        dc0 = true
        du0 = true
    }
    else
    {
        const PowersOfTenMinExp10 = -348
        var powLo = Atod.PowersOfTen[q - PowersOfTenMinExp10, 0]
        let powHi = Atod.PowersOfTen[q - PowersOfTenMinExp10, 1]

        // Inverse powers of ten must be rounded up.
        if q < 0
        {
            powLo += 1
        }

        e2 += ((q * 108853) >> 15) - 127 + 119

        #[Swag.Inline]
        func mul128(m, lo, hi: u64)->{ value: u64, exact: bool }
        {
            let {hi: l1, lo: l0} = Math.mulU64(m, lo)
            var {hi: h1, lo: h0} = Math.mulU64(m, hi)
            let mid = l1 + h0
            if mid < l1
            {
                h1 += 1
            }

            return {(h1 << 9) | (mid >> 55), mid << 9 == 0 and l0 == 0}
        }

        let rl = mul128(ml, powLo, powHi)
        let rc = mul128(mc, powLo, powHi)
        let ru = mul128(mu, powLo, powHi)
        dl  = rl.value
        dc  = rc.value
        du  = ru.value
        dl0 = rl.exact
        dc0 = rc.exact
        du0 = ru.exact
    }

    // Large positive powers of ten are not exact.
    if q > 55
    {
        dl0 = false
        dc0 = false
        du0 = false
    }

    // Division by a power of ten may be exact: 5^25 needs 59 bits, so beyond that it never is.
    if q < 0 and q >= -24
    {
        func divisibleByPower5(m: u64, k: s64)->bool
        {
            var v = m
            for k
            {
                if v % 5 != 0
                {
                    return false
                }

                v /= 5
            }

            return true
        }

        dl0 = dl0 or divisibleByPower5(ml, -q)
        dc0 = dc0 or divisibleByPower5(mc, -q)
        du0 = du0 or divisibleByPower5(mu, -q)
    }

    // Express (dl, dc, du) * 2^e2 as integers: remove the extra bits and keep rounding hints.
    let extra     = cast(u32, -e2)
    let extraMask = (1_u64 << extra) - 1
    let fracl     = dl & extraMask
    let fracc     = dc & extraMask
    let fracu     = du & extraMask
    dl >>= extra
    dc >>= extra
    du >>= extra

    // `du` is allowed when it is a truncation, or when it is exact and the mantissa is even.
    if du0 and fracu == 0 and mant & 1 != 0
    {
        du -= 1
    }

    // Is `dc` the correctly rounded mantissa, or should it be `dc + 1`? An exact product rounds
    // the half to even, otherwise `dc` is a lower truncation of the ideal result.
    let half = 1_u64 << (extra - 1)
    let cup  = dc0 ? (fracc > half or (fracc == half and dc & 1 == 1)) : (fracc >> (extra - 1) == 1)

    // `dl` is allowed only when it is exact and the mantissa is even.
    if not (dl0 and fracl == 0 and mant & 1 == 0)
    {
        dl += 1
    }

    // Whether the trimmed digits of `dc` are zero.
    let c0 = dc0 and fracc == 0
    ryuDigits(d, dl, dc, du, c0, cup)
    d.dp -= q
}

private const DigitPairs = "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899"

// Writes the shortest digits of `central` between `lower` and `upper`, nine at a time.
private func ryuDigits(d: *DecimalSlice, lower, central, upper: u64, c0, cup: bool)
{
    let lhi = lower / 1_000_000_000
    let llo = cast(u32, lower - lhi * 1_000_000_000)
    let chi = central / 1_000_000_000
    let clo = cast(u32, central - chi * 1_000_000_000)
    let uhi = upper / 1_000_000_000
    let ulo = cast(u32, upper - uhi * 1_000_000_000)

    if uhi == 0
    {
        // Only low digits, for denormals.
        d.nd = 0
        ryuDigits32(d, llo, clo, ulo, c0, cup, 8)
    }
    else if lhi < uhi
    {
        // Truncate nine digits at once.
        ryuDigits32(d, cast(u32, llo ? lhi + 1 : lhi), cast(u32, chi), cast(u32, uhi), c0 and clo == 0, clo > 500_000_000 or (clo == 500_000_000 and cup), 8)
        d.dp += 9
    }
    else
    {
        // Emit the high part, then the low part after it.
        let digits = d.d.buffer
        var n      = 9_u64
        var v      = cast(u32, chi)
        while v >= 100
        {
            let v1   = v / 100
            let pair = (v - v1 * 100) * 2
            n             -= 2
            digits[n]     = DigitPairs[pair]
            digits[n + 1] = DigitPairs[pair + 1]
            v             = v1
        }

        if v >= 10
        {
            n             -= 2
            digits[n]     = DigitPairs[v * 2]
            digits[n + 1] = DigitPairs[v * 2 + 1]
        }
        else if v
        {
            n         -= 1
            digits[n] = cast(u8, v) + '0'
        }

        d.d  = Swag.makeSlice(d.d.buffer + n, d.d.count - n)
        d.nd = cast(s64, 9 - n)
        ryuDigits32(d, llo, clo, ulo, c0, cup, d.nd + 8)
    }

    // Trim trailing zeros.
    while d.nd > 0 and d.d[d.nd - 1] == '0'
    {
        d.nd -= 1
    }

    // Trim leading zeros.
    var lead = 0_u64
    while cast(s64, lead) < d.nd and d.d[lead] == '0'
    {
        lead += 1
    }

    if lead
    {
        d.d  = Swag.makeSlice(d.d.buffer + lead, d.d.count - lead)
        d.nd -= cast(s64, lead)
        d.dp -= cast(s64, lead)
    }
}

// Writes the digits of a `central` below 10^9, ending at index `endIndex` of `d`.
private func ryuDigits32(d: *DecimalSlice, lowerp, centralp, upperp: u32, c0p, cupp: bool, endIndex: s64)
{
    if upperp == 0
    {
        d.dp = endIndex + 1
        return
    }

    var lower   = lowerp
    var central = centralp
    var upper   = upperp
    var c0      = c0p
    var cup     = cupp

    // Remember the last trimmed digit to decide rounding, and c0 whether the digits after it are zero.
    var trimmed    = 0_s64
    var cNextDigit = 0_u32
    while upper > 0
    {
        // Compute l = ceil(lower / 10), c = round(central / 10), u = floor(upper / 10), and stop
        // when c leaves the interval (l, u).
        let l      = (lower + 9) / 10
        var c      = central / 10
        var cdigit = central - c * 10
        let u      = upper / 10
        if l > u
        {
            break
        }

        // `central` is just below an integer ending with many zeros: do not cross the lower bound.
        if l == c + 1 and c < u
        {
            c      += 1
            cdigit = 0
            cup    = false
        }

        trimmed    += 1
        c0         = c0 and cNextDigit == 0
        cNextDigit = cdigit
        lower      = l
        central    = c
        upper      = u
    }

    if trimmed > 0
    {
        cup = cNextDigit > 5 or (cNextDigit == 5 and (not c0 or central & 1 == 1))
    }

    if central < upper and cup
    {
        central += 1
    }

    // The number ends at a known index: fill the digits backwards.
    let digits = d.d.buffer
    let start  = d.nd
    let end    = endIndex - trimmed
    var v      = central
    var n      = end
    while n > start
    {
        let v1   = v / 100
        let pair = (v - v1 * 100) * 2
        digits[n]     = DigitPairs[pair + 1]
        digits[n - 1] = DigitPairs[pair]
        n             -= 2
        v             = v1
    }

    if n == start
    {
        digits[n] = cast(u8, v) + '0'
    }

    d.nd = end + 1
    d.dp = d.nd + trimmed
}
