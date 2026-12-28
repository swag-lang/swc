#global namespace Usd

using Core

// Powers of ten that a double holds exactly and that the scaled form of an `f32` needs.
private const PowersOfTen: [13] f64 = [1, 10, 100, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12]

private const IntegerPowersOfTen: [13] u64 = [1, 10, 100, 1_000, 10_000, 100_000, 1_000_000, 10_000_000, 100_000_000,
                                              1_000_000_000, 10_000_000_000, 100_000_000_000, 1_000_000_000_000]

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

// The longest text of a number, with room to spare: a sign, 17 digits, a point and an exponent.
const MaxNumberText = 32_u64

// Two digits for each number below a hundred.
private const DigitPairs = #run buildDigitPairs()

private func buildDigitPairs()->[200] u8
{
    var result: #returntype
    for number in 100_u64
    {
        result[number * 2]     = '0'_u8 + cast(u8, number / 10)
        result[number * 2 + 1] = '0'_u8 + cast(u8, number % 10)
    }

    return result
}

// Writes numbers as text into storage of its own.
//
// The storage has room for [[Prism.Usd.MaxNumberText]] bytes more whenever a number is written;
// [[reserve]] makes it so.
struct NumberText
{
    bytes:   Array!{u8}
    scratch: ConcatBuffer     // Where the general conversion of Core writes.
}

impl NumberText
{
    // Makes room for `size` more bytes.
    mtd reserve(size: u64)
    {
        if .bytes.capacity - .bytes.count < size
        {
            .bytes.reserve(Math.max(.bytes.capacity * 2, .bytes.count + size))
        }
    }

    // Returns the storage after the text written so far, which has to have `size` bytes.
    #[Swag.Inline]
    private mtd room(size: u64)->[*] u8
    {
        #static if #safety(Swag.SafetyWhat.BoundCheck)
        {
            Swag.assert(.bytes.capacity - .bytes.count >= size, "number text without room")
        }
        else
        {
            discard size
        }

        return .bytes.storage() + .bytes.count
    }

    #[Swag.Inline]
    mtd put(byte: u8)
    {
        .room(1)[0]  = byte
        .bytes.count += 1
    }

    // Writes a separator of a few bytes.
    #[Swag.Inline]
    mtd putText(text: string)
    {
        for index in text.count
        {
            .put(text[index])
        }
    }

    // Writes the decimal digits of `number`, at least `width` of them.
    #[Swag.Inline]
    mtd putDigits(number: u64, width: u32 = 1)
    {
        var digits: [24] u8
        var start = digits.count
        var rest  = number
        while rest >= 100
        {
            let pair = rest % 100 * 2
            rest              /= 100
            start             -= 2
            digits[start]     = DigitPairs[pair]
            digits[start + 1] = DigitPairs[pair + 1]
        }

        if rest >= 10
        {
            start             -= 2
            digits[start]     = DigitPairs[rest * 2]
            digits[start + 1] = DigitPairs[rest * 2 + 1]
        }
        else
        {
            start         -= 1
            digits[start] = '0'_u8 + cast(u8, rest)
        }

        while digits.count - start < width
        {
            start         -= 1
            digits[start] = '0'
        }

        let count  = digits.count - start
        let target = .room(count)
        for index in count
        {
            target[index] = digits[start + index]
        }

        .bytes.count += count
    }

    // Writes an integer given by its magnitude.
    #[Swag.Inline]
    mtd putInteger(magnitude: u64, isNegative: bool)
    {
        if isNegative
        {
            .put('-')
        }

        .putDigits(magnitude)
    }

    // Writes the shortest text that reads back as the same double.
    mtd putDouble(value: f64)
    {
        const ExponentMask = 0x7FF0_0000_0000_0000_u64

        let bits = cast #bit(u64, value)
        if bits & ExponentMask != ExponentMask
        {
            // Integers of a usual size read better without an exponent.
            let magnitude = Math.abs(value)
            if magnitude >= 1 and magnitude < 1e15 and Math.trunc(value) == value
            {
                .putInteger(cast(u64, magnitude), value < 0)
                return
            }

            .putGeneral(value, -1)
            return
        }

        let isNaN = (bits & ~ExponentMask) << 1 != 0
        .putText(isNaN ? "nan" : bits >> 63 ? "-inf" : "inf")
    }

    // Writes `value` with `precision` significant digits, or the fewest that tell it apart for -1.
    private mtd putGeneral(value: f64, precision: s64)
    {
        .scratch.clear()
        StrConv.Dtoa.appendInvariant(ref .scratch, value, 'g', precision, false)
        for bucket in .scratch
        {
            Memory.copy(.room(bucket.count), unwrap bucket.data, bucket.count)
            .bytes.count += bucket.count
        }
    }

    // Writes the shortest text that reads back as the same `f32`.
    //
    // The number is rounded to six digits, then up to nine, until a reader would find it again.
    // The check is the arithmetic a reader does, as the scaled number and the power of ten are
    // both exact.
    #[Swag.Safety(.NaN, false)]
    mtd putSingle(value: f32)
    {
        let single     = cast #bit(f32, cast #bit(u32, value) & 0x7FFF_FFFF)
        let magnitude  = cast(f64, single)
        let isInteger  = magnitude < 1e9 and Math.trunc(magnitude) == magnitude
        let isOrdinary = magnitude >= 1e-4 and magnitude < 1e6
        if isInteger or not (magnitude <= Swag.F32.Max)
        {
            .putDouble(cast(f64, value))
            return
        }

        if not isOrdinary
        {
            // Rare magnitudes take the general conversion. A subnormal needs less than six digits.
            let start = .bytes.count
            for precision in 1 to 9
            {
                .putGeneral(cast(f64, value), precision)
                let parsed = expect StrConv.parseF64Invariant(cast(string, .bytes[start until .bytes.count]))
                if toSingle(parsed.value) == value
                {
                    return
                }

                .bytes.count = start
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
        for _ in 3 where cast(f32, scaled / PowersOfTen[decimals]) != single
        {
            decimals += 1
            scaled   = Math.round(magnitude * PowersOfTen[decimals])
        }

        // The digits, without the trailing zeros of the fraction.
        var number = cast(u64, scaled)
        while decimals and number % 10 == 0
        {
            number   /= 10
            decimals -= 1
        }

        if value < 0
        {
            .put('-')
        }

        let unit = IntegerPowersOfTen[decimals]
        .putDigits(number / unit)
        if decimals
        {
            .put('.')
            .putDigits(number % unit, decimals)
        }
    }
}
