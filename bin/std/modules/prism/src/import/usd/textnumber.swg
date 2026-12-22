#global namespace Usd

using Core

// Powers of ten that a double holds exactly and that the scaled form of an `f32` needs.
private const PowersOfTen: [13] f64 = [1, 10, 100, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12]

// Rounds a double the way a C cast does: beyond the largest `f32`, only the numbers closer to the
// next power of two are infinite.
#[Swag.Inline, Swag.Safety(.NaN | .Overflow, false)]
func toSingle(value: f64)->f32
{
    const OverflowMidpoint = 3.4028235677973366e38_f64

    let magnitude = Math.abs(value)
    if not (magnitude > Swag.F32.Max)
    {
        return cast(f32, value)
    }

    let rounded = magnitude < OverflowMidpoint ? Swag.F32.Max : Swag.F32.Inf
    return value < 0 ? -rounded : rounded
}

// Appends the shortest text that reads back as the same double.
func appendDouble(output: *ConcatBuffer, value: f64)
{
    const ExponentMask = 0x7FF0_0000_0000_0000_u64

    let bits = cast #bit(u64, value)
    if bits & ExponentMask != ExponentMask
    {
        // Integers of a usual size read better without an exponent.
        let magnitude = Math.abs(value)
        if magnitude >= 1 and magnitude < 1e15 and Math.trunc(value) == value
        {
            appendInteger(output, cast(u64, magnitude), value < 0)
            return
        }

        StrConv.Dtoa.appendInvariant(output, value, 'g', -1, false)
        return
    }

    let isNaN = (bits & ~ExponentMask) << 1 != 0
    let word  = isNaN ? "nan" : bits >> 63 ? "-inf" : "inf"
    output.addBytes(word, contiguous: false)
}

// Appends the shortest text that reads back as the same `f32`.
//
// The number is rounded to six digits, then up to nine, until a reader would find it again. The
// check is the arithmetic a reader does, as the scaled number and the power of ten are both exact.
#[Swag.Safety(.NaN, false)]
func appendSingle(output: *ConcatBuffer, value: f32)
{
    let magnitude  = cast(f64, cast #bit(f32, cast #bit(u32, value) & 0x7FFF_FFFF))
    let isInteger  = magnitude < 1e9 and Math.trunc(magnitude) == magnitude
    let isOrdinary = magnitude >= 1e-4 and magnitude < 1e6
    if isInteger or not (magnitude <= Swag.F32.Max)
    {
        appendDouble(output, cast(f64, value))
        return
    }

    if not isOrdinary
    {
        // Rare magnitudes take the general conversion. A subnormal needs less than six digits.
        for precision in 1 to 9
        {
            var candidate: ConcatBuffer
            StrConv.Dtoa.appendInvariant(ref candidate, cast(f64, value), 'g', precision, false)
            let text   = candidate.toString()
            let parsed = expect StrConv.parseF64Invariant(text)
            if toSingle(parsed.value) == value
            {
                output.addBytes(text, contiguous: false)
                return
            }
        }
    }

    // Decimals that give six significant digits.
    var decimals = 5_u32
    if magnitude >= 1
    {
        while magnitude >= PowersOfTen[6 - decimals]
        {
            decimals -= 1
        }
    }
    else
    {
        while magnitude * PowersOfTen[decimals - 5] < 1
        {
            decimals += 1
        }
    }

    var scaled = Math.round(magnitude * PowersOfTen[decimals])
    for 3 where cast(f32, scaled / PowersOfTen[decimals]) != cast(f32, magnitude)
    {
        decimals += 1
        scaled   = Math.round(magnitude * PowersOfTen[decimals])
    }

    // Digits from the last one, without the trailing zeros of the fraction.
    var digits: [24] u8
    var start  = digits.count
    var number = cast(u64, scaled)
    while decimals and number % 10 == 0
    {
        number   /= 10
        decimals -= 1
    }

    for position in cast(u32, digits.count) where number or position <= decimals
    {
        if position == decimals and decimals
        {
            start         -= 1
            digits[start] = '.'
        }

        start         -= 1
        digits[start] = '0'_u8 + cast(u8, number % 10)
        number        /= 10
    }

    if value < 0
    {
        start         -= 1
        digits[start] = '-'
    }

    output.addBytes(digits[start to], contiguous: false)
}

// Appends an integer given by its magnitude.
func appendInteger(output: *ConcatBuffer, magnitude: u64, isNegative: bool)
{
    var digits: [24] u8
    var start  = digits.count
    var number = magnitude
    for
    {
        start         -= 1
        digits[start] = '0'_u8 + cast(u8, number % 10)
        number        /= 10
        if not number
        {
            break
        }
    }

    if isNegative
    {
        start         -= 1
        digits[start] = '-'
    }

    output.addBytes(digits[start to], contiguous: false)
}
