#global internal
#global namespace Viewers.Table

using Core

// Beyond this magnitude a `f64` no longer tells neighbouring integers apart.
const ExactLimit = 9_007_199_254_740_992.0_f64

// Reports whether `text`, a cell that reads as a quantity, spells an integer: digits with a sign,
// grouping commas, spaces, a percent sign, and at most a fraction made of zeros.
func isWholeText(text: string)->bool
{
    var grouped, fraction: bool
    for byte in text
    {
        switch byte
        {
        case '0':                fallthrough
        case ' ', '%', '+', '-': break
        case ',':                grouped = true
        case '.':                fraction = true
        default:
            if fraction or not Latin1.isDigit(byte)
            {
                return false
            }
        }
    }

    return not grouped or isThousands(text)
}

// The significant digits of the integer part of `text`, and how many there are.
private func wholeDigitCount(text: [..] const u8)->u64
{
    var result: u64
    for byte in text
    {
        if byte == '.'
        {
            break
        }

        if Latin1.isDigit(byte) and (result or byte != '0')
        {
            result += 1
        }
    }

    return result
}

// Orders the magnitudes of two integers accepted by [[isWholeText]], however many digits they have.
func compareWholeMagnitudes(a, b: [..] const u8)->s32
{
    let count = wholeDigitCount(a)
    let order = count <=> wholeDigitCount(b)
    if order != 0
    {
        return order
    }

    var left, right: u64
    for _ in count
    {
        while not Latin1.isDigit(a[left]) or a[left] == '0' and not wholeDigitCount(a[0 until left])
        {
            left += 1
        }

        while not Latin1.isDigit(b[right]) or b[right] == '0' and not wholeDigitCount(b[0 until right])
        {
            right += 1
        }

        let digit = a[left] <=> b[right]
        if digit != 0
        {
            return digit
        }

        left  += 1
        right += 1
    }

    return 0
}

// Reads the integer `text` spells into `result`. Reports false for a fraction, and for an integer
// beyond the range of `s64`.
private func wholeOf(text: string, result: *s64)->bool
{
    if not isWholeText(text)
    {
        return false
    }

    var magnitude: s64
    var negative:  bool
    for byte in text
    {
        if byte == '.'
        {
            break
        }

        if byte == '-'
        {
            negative = true
        }

        if not Latin1.isDigit(byte)
        {
            continue
        }

        let digit = cast(s64, byte - '0')
        if magnitude > (Swag.S64.Max - digit) / 10
        {
            return false
        }

        magnitude = magnitude * 10 + digit
    }

    deref result = negative ? -magnitude : magnitude
    return true
}

// One quantity read from a cell: exact when it is an integer in the range of `s64`.
struct Quantity
{
    value: f64
    whole: s64
    exact: bool
}

impl Quantity
{
    func from(text: string, value: f64)->Quantity
    {
        var result = Quantity{value: value}
        result.exact = wholeOf(text, ref result.whole)
        return result
    }

    mtd const compare(other: Quantity)->s32
    {
        let order = .value <=> other.value
        return order != 0 or not .exact or not other.exact ? order : .whole <=> other.whole
    }

    mtd const text(decimal: bool)->String
    {
        return .exact ? groupWhole(.whole, decimal) : approximateText(.value, decimal)
    }
}

// The sum of the quantities of a column. It stays exact while every quantity is an integer and the
// running total fits `s64`; past that it is a floating-point sum, marked when it can have lost units.
struct ColumnTotal
{
    value:   f64
    whole:   s64
    inexact: bool     // A quantity had a fraction, or an integer or the total left the `s64` range.
}

impl ColumnTotal
{
    mtd add(text: string, value: f64)
    {
        .value += value
        if .inexact
        {
            return
        }

        var whole: s64
        if not wholeOf(text, ref whole) or
           whole > 0 and .whole > Swag.S64.Max - whole or
           whole < 0 and .whole < Swag.S64.Min - whole
        {
            .inexact = true
            return
        }

        .whole += whole
    }

    mtd const text(decimal: bool)->String
    {
        return .inexact ? approximateText(.value, decimal) : groupWhole(.whole, decimal)
    }
}

// Writes an integer with its thousands grouped, with zero cents in a `decimal` column.
func groupWhole(value: s64, decimal: bool)->String
{
    let magnitude = value < 0 ? cast(u64, -(value + 1)) + 1 : cast(u64, value)
    var result    = groupDigits(Format.toString("%", magnitude))
    if decimal
    {
        result += ".00"
    }

    return value < 0 ? Format.toString("-%", result) : result
}

// Writes a floating-point quantity, marked approximate where `f64` cannot hold every integer.
func approximateText(value: f64, decimal: bool)->String
{
    if Math.abs(value) < ExactLimit
    {
        return groupThousands(value, decimal)
    }

    // Past the range of `u64` the digits cannot be grouped.
    if not (Math.abs(value) < 1.0e19)
    {
        return Format.toString("\u2248 %", value)
    }

    return Format.toString("\u2248 %", groupThousands(value, false))
}
