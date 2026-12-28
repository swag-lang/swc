#global internal

using Core, Core.Math

// Reads the plain decimal numbers that fill the text formats, without the generality and the cost
// of `StrConv`. Whatever they refuse has to go through `StrConv`, which gives the same values.

// Characters of the digits and the decimal point of a number. Digits so few fit a `u64`.
private const MaxDigits = 19_u64

private const BlockBytes = #sizeof(Simd.U8x16)

// Returns the number that 16 decimal digits spell, most significant first, given their values.
#[Swag.Inline]
private func foldDigits(digits: Simd.U8x16)->u64
{
    const Tens         = cast(Simd.S8x16, [10_s8, 1, 10, 1, 10, 1, 10, 1, 10, 1, 10, 1, 10, 1, 10, 1])
    const Hundreds     = cast(Simd.S16x8, [100_s16, 1, 100, 1, 100, 1, 100, 1])
    const TenThousands = cast(Simd.S16x8, [10000_s16, 1, 10000, 1, 10000, 1, 10000, 1])
    let pairs  = Simd.mulAddPairs(digits, Tens)
    let fours  = Simd.mulAddPairs(pairs, Hundreds)
    let eights = Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.packUnsigned(fours, fours)), TenThousands)
    let halves = cast #bit(Simd.U64x2, eights)[0]
    return (halves & 0xFFFF_FFFF) * 100_000_000 + (halves >> 32)
}

// The digits at the start of a text, and where they end.
private struct DigitRun
{
    value: u64
    end:   u64
    point: u64 = Swag.U64.Max     // Offset of the decimal point among them.
}

// Reads the digits at `start`, up to `MaxDigits` characters, with a decimal point when
// `HasPoint` allows one.
#[Swag.Inline]
private func readDigits!{HasPoint: bool}(text: [..] const u8, start: u64)->DigitRun
{
    var result = DigitRun{0, start}
    if text.count >= BlockBytes and start <= text.count - BlockBytes
    {
        const Lanes = cast(Simd.S8x16, [0_s8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
        let digits = Simd.load(text.buffer + start) - Simd.splat('0'_u8)
        let others = Simd.bitmask(digits > Simd.splat(9_u8)) | (1 << BlockBytes)
        var count  = Math.trailingZeros(others)

        // Move the digits to the end of the vector. Places below zero give zeros.
        var places = Lanes - Simd.splat(cast(s8, BlockBytes))
        #static if HasPoint
        {
            let point = count
            if text[start + Math.min(point, cast(u32, BlockBytes - 1))] == '.'
            {
                // The digits before the point move one place more, over it.
                count        = Math.trailingZeros(others & (others - 1))
                places       += Simd.splat(cast(s8, count))
                places       += cast #bit(Simd.S8x16, places <= Simd.splat(cast(s8, point)))
                result.point = start + point
            }
            else
            {
                places += Simd.splat(cast(s8, count))
            }
        }
        else
        {
            places += Simd.splat(cast(s8, count))
        }

        result.value = foldDigits(Simd.shuffle(digits, cast #bit(Simd.U8x16, places)))
        result.end   = start + count
        if count < BlockBytes
        {
            return result
        }
    }

    // The end of the text, or of a long number.
    while result.end < text.count and result.end - start < MaxDigits
    {
        let c = text[result.end]
        if Latin1.isDigit(c)
        {
            result.value = result.value * 10 + (c - '0')
        }
        else if HasPoint and c == '.' and result.point == Swag.U64.Max
        {
            result.point = result.end
        }
        else
        {
            break
        }

        result.end += 1
    }

    return result
}

// Reads the number at `start` when its digits and its power of ten are both exact as an `f64`: one
// operation on them then rounds correctly. Returns where the number ends, or zero for any other
// text. A number is an optional minus sign, digits that can hold one decimal point, and an optional
// exponent.
#[Swag.Inline]
func plainF64(text: [..] const u8, start: u64)->struct {value: f64, end: u64}
{
    const Pow10: [?] f64 = [
        1e0_f64, 1e1_f64, 1e2_f64, 1e3_f64, 1e4_f64, 1e5_f64, 1e6_f64, 1e7_f64, 1e8_f64, 1e9_f64, 1e10_f64, 1e11_f64,
        1e12_f64, 1e13_f64, 1e14_f64, 1e15_f64, 1e16_f64, 1e17_f64, 1e18_f64, 1e19_f64, 1e20_f64, 1e21_f64, 1e22_f64]
    const MaxPower    = cast(s64, Pow10.count - 1)
    const MaxMantissa = 1_u64 << 53
    let isSigned = start < text.count and text[start] == '-'
    let first    = isSigned ? start + 1 : start
    let digits   = readDigits!{true}(text, first)
    let hasPoint = digits.point != Swag.U64.Max
    var position = digits.end
    if position - first == (hasPoint ? 1_u64 : 0) or digits.value > MaxMantissa
    {
        return {0, 0}
    }

    var power = hasPoint ? cast(s64, digits.point + 1) - cast(s64, position) : 0
    if position < text.count and text[position] | 0x20 == 'e'
    {
        position += 1
        let isNegative = position < text.count and text[position] == '-'
        if isNegative or (position < text.count and text[position] == '+')
        {
            position += 1
        }

        let exponentStart = position
        var exponent      = 0_s64
        while position < text.count and Latin1.isDigit(text[position]) and position - exponentStart < 3
        {
            exponent = exponent * 10 + (text[position] - '0')
            position += 1
        }

        if position == exponentStart
        {
            return {0, 0}
        }

        power += isNegative ? -exponent : exponent
    }

    if power < -MaxPower or power > MaxPower
    {
        return {0, 0}
    }

    let mantissa = cast(f64, cast(s64, digits.value))
    let value    = power < 0 ? mantissa / Pow10[cast(u64, -power)] : mantissa * Pow10[cast(u64, power)]
    return {isSigned ? -value : value, position}
}

// Reads the number at `start` as the closest `f32`, under the conditions of [[plainF64]].
#[Swag.Inline]
func plainF32(text: [..] const u8, start: u64)->struct {value: f32, end: u64}
{
    let number = plainF64(text, start)

    // The closest `f64` gives the closest `f32`, unless it is halfway between two of them.
    const LostBits = (1_u64 << 29) - 1
    const Halfway  = 1_u64 << 28
    let magnitude   = Math.abs(number.value)
    let isUncertain = (cast #bit(u64, number.value) & LostBits) == Halfway or
                      magnitude > Swag.F32.Max or
                      (magnitude < Swag.F32.MinNormal and magnitude != 0)
    return isUncertain ? {0, 0} : {cast(f32, number.value), number.end}
}

// Reads the integer at `start`, an optional minus sign and up to 18 digits. Returns where it ends,
// or zero for any other text.
#[Swag.Inline]
func plainInteger(text: [..] const u8, start: u64)->struct {value: s64, end: u64}
{
    let isSigned = start < text.count and text[start] == '-'
    let first    = isSigned ? start + 1 : start
    let digits   = readDigits!{false}(text, first)
    if digits.end == first or digits.end - first == MaxDigits
    {
        return {0, 0}
    }

    let magnitude = cast(s64, digits.value)
    return {isSigned ? -magnitude : magnitude, digits.end}
}
