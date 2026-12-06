#global namespace Globalization

using Swag

// Provides culture-specific signs, separators, grouping, and numeric formatting.
public struct NumberFormatInfo
{
    public
    {
        negativeSign:     u8     = '-'        // Sign written before negative values.
        positiveSign:     u8     = '+'        // Sign written before positive values when requested.
        decimalSeparator: u8     = '.'        // Separator between the integer and fractional parts.
        groupSeparator:   rune   = ','        // Unicode separator between groups in the integer part.
        groupSizes:       [2] u8 = [3, 0]     // Group widths from right to left; the last non-zero width repeats.
        groupSizeCount:   u8     = 1          // Number of entries of `groupSizes` that participate in grouping.
    }
}

public impl NumberFormatInfo
{
    internal mtd const groupSize(index: u64)->u64
    {
        if not .groupSizeCount
        {
            return 0
        }

        let safeCount = Math.min(cast(u64, .groupSizeCount), (.groupSizes).count)
        let safeIndex = Math.min(index, safeCount - 1)
        return .groupSizes[safeIndex]
    }

    internal mtd const isGroupBoundary(remainingDigits: u64)->bool
    {
        if not .groupSizeCount or not .groupSeparator
        {
            return false
        }

        var boundary = .groupSize(0)
        var index    = 1_u64
        while boundary and boundary <= 64
        {
            if remainingDigits == boundary
            {
                return true
            }

            let next = .groupSize(index)
            if not next
            {
                return false
            }

            boundary += next
            index    += 1
        }

        return false
    }

    internal mtd const appendUnsigned(result: *String, value: u64, grouped: bool)
    {
        var digits: [20] u8
        var count   = 0_u64
        var current = value
        while true
        {
            digits[count] = cast(u8, ('0'_u8 + current % 10))
            count         += 1
            current       /= 10
            if not current
            {
                break
            }
        }

        for i in count
        {
            let remaining = count - i
            if grouped and i and .isGroupBoundary(remaining)
            {
                result.append(.groupSeparator)
            }

            result.append(digits[remaining - 1])
        }
    }

    // Formats an unsigned decimal integer, optionally applying this culture's grouping rules.
    mtd const format(value: u64, grouped = false)->String
    {
        var result: #returntype
        .appendUnsigned(ref result, value, grouped)
        return result
    }

    // Formats a signed decimal integer, optionally applying this culture's grouping rules.
    mtd const format(value: s64, grouped = false)->String
    {
        var result: #returntype
        if value < 0
        {
            result.append(.negativeSign)
            let magnitude = cast(u64, (-(value + 1))) + 1
            .appendUnsigned(ref result, magnitude, grouped)
        }
        else
        {
            .appendUnsigned(ref result, cast(u64, value), grouped)
        }

        return result
    }

    // Returns whether `value` rounds to zero at `decimals` fractional digits, and so prints without a sign.
    internal mtd const roundsToZero(value: f64, decimals: u8)->bool
    {
        var scale = 1.0_f64
        for decimals
        {
            scale *= 10
        }

        return Math.round(Math.abs(value) * scale) == 0
    }

    // Formats a finite decimal value with a fixed number of fractional digits.
    //
    // `decimals` must be at most 18. Values are rounded to the nearest representable
    // unit at that precision before grouping is applied to the integer part.
    mtd const format(value: f64, decimals = 2_u8, grouped = false)->String
    {
        Swag.assert(decimals <= 18, "numeric precision is too large")
        Swag.assert(Math.isFinite(value), "cannot format a non-finite number")

        var scale = 1_u64
        for decimals
        {
            scale *= 10
        }

        let negative = value < 0
        let absolute = Math.abs(value)
        Swag.assert(absolute <= cast(f64, Swag.U64.Max) / cast(f64, scale), "numeric value is too large at the requested precision")
        let rounded = Math.round(absolute * cast(f64, scale))
        Swag.assert(rounded < cast(f64, Swag.U64.Max), "numeric value is too large at the requested precision")
        let scaled   = cast(u64, rounded)
        let whole    = decimals ? scaled / scale : scaled
        let fraction = decimals ? scaled % scale : 0

        // A value that rounds to zero prints without a sign: '-0.00' is not a number anyone wrote.
        var result: #returntype
        if negative and scaled != 0
        {
            result.append(.negativeSign)
        }

        .appendUnsigned(ref result, whole, grouped)
        if decimals
        {
            result.append(.decimalSeparator)
            var divisor = scale / 10
            for decimals
            {
                result.append(cast(u8, ('0'_u8 + (fraction / divisor) % 10)))
                divisor /= 10
            }
        }

        return result
    }
}
