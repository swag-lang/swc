#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Returns the shortest text that gives back a number, with an exponent when it is shorter than its digits.
//
// `isShort` tells that the number is a `f32`, which needs fewer digits.
func floatText(value: f64, isShort: bool)->String
{
    if value != value or value == Swag.F64.Inf or value == -Swag.F64.Inf
    {
        return Format.toString("%", value)
    }

    var result: String
    let bits = cast #bit (u64, value)
    result.append(bits >> 63 != 0 ? "-" : "")
    if value == 0.0
    {
        result.append("0")
        return result
    }

    var digits: String
    let exponent = decimalDigits(value < 0 ? -value : value, ref digits)
    var shown    = exponent
    if isShort
    {
        for count in 1 until digits.count
        {
            var fewer = digits
            let moved = exponent + roundDigits(ref fewer, count)
            var parsed: f64
            let text  = Format.toString("%e%", fewer, moved - cast(s32, fewer.count) + 1)
            if parseFloat(text, ref parsed) and cast(f32, parsed) == cast(f32, value < 0 ? -value : value)
            {
                digits = #move fewer
                shown  = moved
                break
            }
        }
    }

    let count = cast(s32, digits.count)
    if shown < -4 or shown >= count
    {
        result.append(digits[0])
        if count > 1
        {
            result.append(".")
            result.append(digits.toString()[1 until digits.count])
        }

        let size = cast(u32, shown < 0 ? -shown : shown)
        result.append(shown < 0 ? "e-" : "e+")
        result.append(size < 10 ? "0" : "")
        result.append(Format.toString("%", size))
        return result
    }

    if shown < 0
    {
        result.append("0.")
        for _ in -shown - 1
        {
            result.append("0")
        }

        result.append(digits.toString())
        return result
    }

    for c, i in digits.toString()
    {
        result.append(i == cast(u64, shown) + 1 ? "." : "")
        result.append(c)
    }

    return result
}

// Gives the shortest digits of a number above zero, without zeros at the ends. Returns the power of ten of the first one.
private func decimalDigits(value: f64, digits: *String)->s32
{
    let text     = Format.toString("%", value)
    var exponent = 0_s32
    var point    = -1_s32
    var first    = -1_s32
    var place    = 0_s32
    for c, i in text.toString()
    {
        if c == '.'
        {
            point = place
            continue
        }

        if c == 'e' or c == 'E'
        {
            exponent = catch StrConv.toS32(text.toString()[i + (text[i + 1] == '+' ? 2_u64 : 1_u64) until text.count]) orelse 0
            break
        }

        if first == -1 and c != '0'
        {
            first = place
        }

        if first != -1
        {
            digits.append(c)
        }

        place += 1
    }

    while digits.count > 1 and digits.back() == '0'
    {
        digits.removeBack()
    }

    return (point == -1 ? place : point) - first - 1 + exponent
}

// Keeps `count` digits, rounded. Returns one when a digit was added before the first one.
private func roundDigits(digits: *String, count: u64)->s32
{
    let isUp = digits[count] >= '5'
    while digits.count > count
    {
        digits.removeBack()
    }

    var i = count
    while isUp
    {
        if i == 0
        {
            digits.clear()
            digits.append("1")
            return 1
        }

        i -= 1
        if digits[i] != '9'
        {
            digits[i] += 1
            break
        }

        digits.removeBack()
    }

    return 0
}
