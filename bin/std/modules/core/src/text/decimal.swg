// @LICENCE: BSD-3-Clause
// @ORIGIN: Go standard library, https://github.com/golang/go
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /bin/THIRDPARTY.md#go-standard-library

#global namespace StrConv
#global #[Swag.Safety(.Overflow, false)]

using Globalization, Errors

struct Decimal
{
    d:        [800] u8     // Digits, most significant first.
    nd:       s64          // Number of digits used.
    dp:       s64          // Position of the decimal point.
    neg:      bool         // Whether the number is negative.
    bigtrunc: bool         // Whether nonzero digits were dropped because `d` is full.
    mantissa: u64          // The leading digits, as an integer.
    trunc:    bool         // Whether nonzero digits were dropped from `mantissa`.
    exp:      s64          // Decimal exponent of `mantissa`.
}

struct DecimalSlice
{
    d:      [..] u8     // Digits, most significant first.
    nd, dp: s64         // Number of digits used, and position of the decimal point.
    neg:    bool        // Whether the number is negative.
}

struct LeftCheat
{
    delta:  s64        // number of new digits
    cutoff: string     // minus one digit if original < a.
}

var LeftCheats: [?] LeftCheat = [
    LeftCheat{0, ""},
    LeftCheat{1, "5"},                                               // * 2
    LeftCheat{1, "25"},                                              // * 4
    LeftCheat{1, "125"},                                             // * 8
    LeftCheat{2, "625"},                                             // * 16
    LeftCheat{2, "3125"},                                            // * 32
    LeftCheat{2, "15625"},                                           // * 64
    LeftCheat{3, "78125"},                                           // * 128
    LeftCheat{3, "390625"},                                          // * 256
    LeftCheat{3, "1953125"},                                         // * 512
    LeftCheat{4, "9765625"},                                         // * 1024
    LeftCheat{4, "48828125"},                                        // * 2048
    LeftCheat{4, "244140625"},                                       // * 4096
    LeftCheat{4, "1220703125"},                                      // * 8192
    LeftCheat{5, "6103515625"},                                      // * 16384
    LeftCheat{5, "30517578125"},                                     // * 32768
    LeftCheat{5, "152587890625"},                                    // * 65536
    LeftCheat{6, "762939453125"},                                    // * 131072
    LeftCheat{6, "3814697265625"},                                   // * 262144
    LeftCheat{6, "19073486328125"},                                  // * 524288
    LeftCheat{7, "95367431640625"},                                  // * 1048576
    LeftCheat{7, "476837158203125"},                                 // * 2097152
    LeftCheat{7, "2384185791015625"},                                // * 4194304
    LeftCheat{7, "11920928955078125"},                               // * 8388608
    LeftCheat{8, "59604644775390625"},                               // * 16777216
    LeftCheat{8, "298023223876953125"},                              // * 33554432
    LeftCheat{8, "1490116119384765625"},                             // * 67108864
    LeftCheat{9, "7450580596923828125"},                             // * 134217728
    LeftCheat{9, "37252902984619140625"},                            // * 268435456
    LeftCheat{9, "186264514923095703125"},                           // * 536870912
    LeftCheat{10, "931322574615478515625"},                          // * 1073741824
    LeftCheat{10, "4656612873077392578125"},                         // * 2147483648
    LeftCheat{10, "23283064365386962890625"},                        // * 4294967296
    LeftCheat{10, "116415321826934814453125"},                       // * 8589934592
    LeftCheat{11, "582076609134674072265625"},                       // * 17179869184
    LeftCheat{11, "2910383045673370361328125"},                      // * 34359738368
    LeftCheat{11, "14551915228366851806640625"},                     // * 68719476736
    LeftCheat{12, "72759576141834259033203125"},                     // * 137438953472
    LeftCheat{12, "363797880709171295166015625"},                    // * 274877906944
    LeftCheat{12, "1818989403545856475830078125"},                   // * 549755813888
    LeftCheat{13, "9094947017729282379150390625"},                   // * 1099511627776
    LeftCheat{13, "45474735088646411895751953125"},                  // * 2199023255552
    LeftCheat{13, "227373675443232059478759765625"},                 // * 4398046511104
    LeftCheat{13, "1136868377216160297393798828125"},                // * 8796093022208
    LeftCheat{14, "5684341886080801486968994140625"},                // * 17592186044416
    LeftCheat{14, "28421709430404007434844970703125"},               // * 35184372088832
    LeftCheat{14, "142108547152020037174224853515625"},              // * 70368744177664
    LeftCheat{15, "710542735760100185871124267578125"},              // * 140737488355328
    LeftCheat{15, "3552713678800500929355621337890625"},             // * 281474976710656
    LeftCheat{15, "17763568394002504646778106689453125"},            // * 562949953421312
    LeftCheat{16, "88817841970012523233890533447265625"},            // * 1125899906842624
    LeftCheat{16, "444089209850062616169452667236328125"},           // * 2251799813685248
    LeftCheat{16, "2220446049250313080847263336181640625"},          // * 4503599627370496
    LeftCheat{16, "11102230246251565404236316680908203125"},         // * 9007199254740992
    LeftCheat{17, "55511151231257827021181583404541015625"},         // * 18014398509481984
    LeftCheat{17, "277555756156289135105907917022705078125"},        // * 36028797018963968
    LeftCheat{17, "1387778780781445675529539585113525390625"},       // * 72057594037927936
    LeftCheat{18, "6938893903907228377647697925567626953125"},       // * 144115188075855872
    LeftCheat{18, "34694469519536141888238489627838134765625"},      // * 288230376151711744
    LeftCheat{18, "173472347597680709441192448139190673828125"},     // * 576460752303423488
    LeftCheat{19, "867361737988403547205962240695953369140625"}]

impl Decimal
{
    // If we chop a at nd digits, should we round up?
    mtd shouldRoundUp(nd1: s64)->bool
    {
        if nd1 < 0 or nd1 >= .nd
        {
            return false
        }

        if .d[nd1] == '5' and nd1 + 1 == .nd     // exactly halfway - round to even
        {
            // if we truncated, a little higher than what's recorded - always round up
            if .trunc
            {
                return true
            }

            return nd1 > 0 and (.d[nd1 - 1] - '0') % 2 != 0
        }

        // not halfway - digit tells all
        return .d[nd1] >= '5'
    }

    // Round a to nd digits (or fewer).
    // If nd is zero, it means we're rounding
    // just to the left of the digits, as in
    // 0.09 -> 0.1.
    mtd round(nd1: s64)
    {
        if nd1 < 0 or nd1 >= .nd
        {
            return
        }

        if .shouldRoundUp(nd1)
        {
            .roundUp(nd1)
        }
        else
        {
            .roundDown(nd1)
        }
    }

    // Round a down to nd digits (or fewer).
    mtd roundDown(nd1: s64)
    {
        if nd1 < 0 or nd1 >= .nd
        {
            return
        }

        .nd = nd1
        .trim()
    }

    // Round a up to nd digits (or fewer).
    mtd roundUp(nd1: s64)
    {
        if nd1 < 0 or nd1 >= .nd
        {
            return
        }

        // round up
        for var i = nd1 - 1; i >= 0; i -= 1
        {
            let c = .d[i]
            if c < '9'     // can stop after this digit
            {
                .d[i] += 1
                .nd   = i + 1
                return
            }
        }

        // Number is all 9s.
        // Change to single 1 with adjusted decimal point.
        .d[0] = '1'
        .nd   = 1
        .dp   += 1
    }

    mtd assign(mant: u64)
    {
        var buf: [24] u8

        // Write reversed decimal in buf.
        var v = mant
        var n = 0
        while v > 0
        {
            let v1 = v / 10
            v      -= 10 * v1
            buf[n] = cast(u8, (v + '0'))
            n      += 1
            v      = v1
        }

        // Reverse again to produce forward decimal in a.d.
        .nd = 0
        n   -= 1
        while n >= 0
        {
            .d[.nd] = buf[n]
            .nd     += 1
            n       -= 1
        }

        .dp = .nd
        .trim()
    }

    mtd trim()
    {
        while .nd > 0 and .d[.nd - 1] == '0'
        {
            .nd -= 1
        }

        if .nd == 0
        {
            .dp = 0
        }
    }

    const MaxShift: u32 = 64 - 4

    mtd rightShift(k: u32)
    {
        var r = 0     // read pointer
        var w = 0     // write pointer

        // Pick up enough leading digits to cover first shift.
        var n: u64
        while n >> k == 0
        {
            if r >= .nd
            {
                if n == 0
                {
                    .nd = 0
                    return
                }

                while n >> k == 0
                {
                    n = n * 10
                    r += 1
                }

                break
            }

            let c = cast(u64, .d[r])
            n = (n * 10) + c - '0'
            r += 1
        }

        .dp -= r - 1

        let mask: u64 = (1_u64 << k) - 1

        // Pick up a digit, put down a digit.
        while r < .nd
        {
            let c   = cast(u64, .d[r])
            let dig = n >> k
            n     &= mask
            .d[w] = cast(u8, (dig + '0'))
            w     += 1
            n     = (n * 10) + c - '0'
            r     += 1
        }

        // Put down extra digits.
        while n > 0
        {
            let dig = n >> k
            n &= mask
            if w < (.d).count
            {
                .d[w] = cast(u8, (dig + '0'))
                w     += 1
            }
            else if dig > 0
            {
                .trunc = true
            }

            n *= 10
        }

        .nd = w
        .trim()
    }

    func prefixIsLessThan(b: [..] const u8, s: string)->bool
    {
        for i in s.count
        {
            if i >= b.count
            {
                return true
            }

            if b[i] != s[i]
            {
                return b[i] < s[i]
            }
        }

        return false
    }

    mtd leftShift(k: u32)
    {
        var delta = LeftCheats[k].delta
        if prefixIsLessThan(Swag.makeSlice(ref .d[0], .nd), LeftCheats[k].cutoff)
        {
            delta -= 1
        }

        var r = .nd             // read index
        var w = .nd + delta     // write index

        // Pick up a digit, put down a digit.
        var n: u64
        r -= 1
        while r >= 0
        {
            n += (cast(u64, .d[r]) - '0') << k
            let quo = n / 10
            let rem = n - (10 * quo)
            w -= 1
            if w < (.d).count
            {
                .d[w] = cast(u8, (rem + '0'))
            }
            else if rem != 0
            {
                .trunc = true
            }

            n = quo
            r -= 1
        }

        // Put down extra digits.
        while n > 0
        {
            let quo = n / 10
            let rem = n - (10 * quo)
            w -= 1
            if w < (.d).count
            {
                .d[w] = cast(u8, (rem + '0'))
            }
            else if rem != 0
            {
                .trunc = true
            }

            n = quo
        }

        .nd += delta
        if .nd >= (.d).count
        {
            .nd = cast(s32, (.d).count)
        }

        .dp += delta
        .trim()
    }

    mtd shift(kk: s32)
    {
        var k = kk
        switch
        {
        case .nd == 0:
            break

        case k > 0:
            while k > MaxShift
            {
                .leftShift(MaxShift)
                k -= MaxShift
            }

            .leftShift(cast(u32, k))

        case k < 0:
            while k < -cast(s32, MaxShift)
            {
                .rightShift(MaxShift)
                k += MaxShift
            }

            .rightShift(cast(u32, -k))
        }
    }

    mtd readF64(str: [..] const u8)->u32 fail => try .readF64(str, g_CultureInfo.numberFormat)

    mtd readF64(str: [..] const u8, numberFormat: NumberFormatInfo)->u32 fail
    {
        var cpt     = 0_u32
        let countof = str.count
        var buffer  = str.buffer

        let negSign  = numberFormat.negativeSign
        let plusSign = numberFormat.positiveSign
        let dotSign  = numberFormat.decimalSeparator

        var c = deref buffer
        if c == negSign
        {
            buffer, cpt += 1
            .neg        = true
            if cpt == countof
            {
                fail ParseIncompleteError{}
            }
        }
        else if c == plusSign
        {
            buffer, cpt += 1
            if cpt == countof
            {
                fail ParseIncompleteError{}
            }
        }

        // digits
        let maxMantDigits = 19     // 10^19 fits in u64
        var sawdot        = false
        var sawDigits     = false
        var ndMant        = 0
        var integerDigits = 0_s64

        .nd = 0
        .dp = 0

        while cpt < countof
        {
            c = deref buffer
            if c == dotSign
            {
                if sawdot
                {
                    break
                }

                sawdot = true
                .dp    = integerDigits
            }
            else if '0' <= c and c <= '9'
            {
                sawDigits = true
                if c == '0' and .nd == 0
                {
                    .dp -= 1
                }
                else
                {
                    if not sawdot
                    {
                        integerDigits += 1
                    }

                    if .nd < (.d).count
                    {
                        .d[.nd] = c
                        .nd     += 1

                        if ndMant < maxMantDigits
                        {
                            .mantissa *= 10
                            .mantissa += cast(u64, (c - '0'))
                            ndMant    += 1
                        }
                        else if c != '0'
                        {
                            .trunc = true
                        }
                    }
                    else if c != '0'
                    {
                        .bigtrunc = true
                    }
                }
            }
            else
            {
                break
            }

            if cpt == Swag.U32.Max
            {
                fail Errors.OverflowError{"floating-point token exceeds the supported length"}
            }

            cpt, buffer += 1
        }

        if not sawDigits
        {
            fail SyntaxError{}
        }

        if not sawdot
        {
            .dp = integerDigits
        }

        // Exponent
        if cpt < countof
        {
            c = deref buffer
        }

        if cpt < countof and (c | 32) == 'e'
        {
            if cpt == Swag.U32.Max
            {
                fail Errors.OverflowError{"floating-point token exceeds the supported length"}
            }

            cpt, buffer += 1
            if cpt >= countof
            {
                fail ParseIncompleteError{}
            }

            var esign = 1
            c = deref buffer
            if c == negSign
            {
                if cpt == Swag.U32.Max
                {
                    fail Errors.OverflowError{"floating-point token exceeds the supported length"}
                }

                buffer, cpt += 1
                if cpt >= countof
                {
                    fail ParseIncompleteError{}
                }

                esign = -1
                c     = deref buffer
            }
            else if c == plusSign
            {
                if cpt == Swag.U32.Max
                {
                    fail Errors.OverflowError{"floating-point token exceeds the supported length"}
                }

                buffer, cpt += 1
                if cpt >= countof
                {
                    fail ParseIncompleteError{}
                }

                c = deref buffer
            }

            if cpt >= countof or c < '0' or c > '9'
            {
                fail SyntaxError{}
            }

            var e = 0
            while cpt < countof
            {
                c = deref buffer
                if c < '0' or c > '9'
                {
                    break
                }

                if e < 10000
                {
                    e = e * 10 + (c - '0')
                }

                if cpt == Swag.U32.Max
                {
                    fail Errors.OverflowError{"floating-point token exceeds the supported length"}
                }

                buffer, cpt += 1
            }

            .dp += e * esign
        }

        if .mantissa != 0
        {
            .exp = .dp - ndMant
        }

        return cpt
    }

    mtd floatBits!{T}()->{ b: u64, overflow: bool }
    {
        #assert(T == f32 or T == f64)
        const MantBits        = T == f32 ? Swag.F32.MantBits : Swag.F64.MantBits
        const ExpBits         = T == f32 ? Swag.F32.ExpBits : Swag.F64.ExpBits
        const Bias            = T == f32 ? Swag.F32.Bias : Swag.F64.Bias
        const MantissaMask    = (1_u64 << MantBits) - 1
        const ExponentMask    = (1_s64 << ExpBits) - 1
        const PowTab: [?] s64 = [1, 3, 6, 9, 13, 16, 19, 23, 26]
        var mant: u64

        // Zero is always a special case.
        var overflow = false
        for
        {
            if .nd == 0
            {
                mant = 0
                .exp = Bias
                break
            }

            // These bounds contain the entire f64 range and also cover f32.
            if .dp > 310
            {
                overflow = true
                break
            }

            if .dp < -330
            {
                // zero
                mant = 0
                .exp = Bias
                break
            }

            // Scale by powers of two until in range [0.5, 1.0)
            .exp = 0
            while .dp > 0
            {
                var n: s64
                if .dp >= PowTab.count
                {
                    n = 27
                }
                else
                {
                    n = PowTab[.dp]
                }

                .shift(-cast(s32, n))
                .exp += n
            }

            while .dp < 0 or .dp == 0 and .d[0] < '5'
            {
                var n: s64
                if -.dp >= PowTab.count
                {
                    n = 27
                }
                else
                {
                    n = PowTab[-.dp]
                }

                .shift(cast(s32, n))
                .exp -= n
            }

            // Our range is [0.5,1) but floating point range is [1,2).
            .exp -= 1

            // Minimum representable exponent is flt.bias+1.
            // If the exponent is smaller, #move it up and
            // adjust d accordingly.
            if .exp < Bias + 1
            {
                let n = Bias + 1 - .exp
                .shift(-cast(s32, n))
                .exp += n
            }

            if .exp - Bias >= ExponentMask
            {
                overflow = true
                break
            }

            // Extract the mantissa, including its leading bit.
            .shift(cast(s32, (1 + MantBits)))
            mant = .roundedInteger()

            // Rounding might have added a bit; shift down.
            if mant == 2_u64 << MantBits
            {
                mant >>= 1
                .exp += 1
                if .exp - Bias >= ExponentMask
                {
                    overflow = true
                    break
                }
            }

            // Denormalized?
            if mant & (1_u64 << MantBits) == 0
            {
                .exp = Bias
            }

            break
        }

        if overflow
        {
            mant = 0
            .exp = ExponentMask + Bias
        }

        // Assemble bits.
        var result: #returntype
        var bits = mant & MantissaMask
        bits |= cast(u64, ((.exp - Bias) & ExponentMask)) << MantBits
        if .neg
        {
            bits |= 1_u64 << (MantBits + ExpBits)
        }

        result.b        = bits
        result.overflow = overflow
        return result
    }

    mtd roundedInteger()->u64
    {
        if .dp > 20
        {
            return 0xFFFFFFFFFFFFFFFF
        }

        var i = 0_s64
        var n = 0_u64
        while i < .dp and i < .nd
        {
            n = (n * 10) + cast(u64, (.d[i] - '0'))
            i += 1
        }

        while i < .dp
        {
            n *= 10
            i += 1
        }

        if .shouldRoundUp(.dp)
        {
            n += 1
        }

        return n
    }
}
