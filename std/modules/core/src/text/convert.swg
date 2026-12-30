#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public
#global namespace StrConv

using Swag, Globalization

// Writes an ASCII decimal magnitude at the end of `target`, with an optional minus sign, and returns the text. 20 bytes hold every one.
internal func writeAsciiDecimal(target: [..] u8, value: u64, negative: bool)->[..] u8
    where result from target
{
    const DigitPairs = "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899"
    var current   = target.count
    var remaining = value
    while remaining >= 100
    {
        let quotient = remaining / 100
        let pair     = (remaining - quotient * 100) * 2
        current             -= 2
        target[current]     = DigitPairs[pair]
        target[current + 1] = DigitPairs[pair + 1]
        remaining           = quotient
    }

    if remaining < 10
    {
        current         -= 1
        target[current] = '0'_u8 + cast(u8, remaining)
    }
    else
    {
        current             -= 2
        target[current]     = DigitPairs[remaining * 2]
        target[current + 1] = DigitPairs[remaining * 2 + 1]
    }

    if negative
    {
        current         -= 1
        target[current] = '-'
    }

    return target[current to]
}

// Holds the default formats of the numbers a conversion writes.
struct ConvertFormat
{
    public
    {
        formatInt:   ConvertFormatInt       // Format of integers.
        formatFloat: ConvertFormatFloat     // Format of floating-point numbers.
    }
}

// Describes how a floating-point number is converted to text.
struct ConvertFormatFloat
{
    public
    {
        precision: s8 = -1         // Digits after the decimal point, or -1 for as many as the value needs.
        fmt:       u8 = 'f'_u8     // Output format: 'e', 'E', 'f', 'g' or 'G'.
        forceSign: bool            // Whether a positive number also gets a sign.
    }
}

impl ConvertFormatFloat
{
    // Sets the options that the user format `strFormat` specifies, leaving the others unchanged.
    //
    // The format is `[+][fmt][precision]`:
    // + '+'
    //     Forces the sign of a positive number.
    // + 'fmt'
    //     Selects the output format:
    //     | e | -d.dddde±dd, a decimal exponent
    //     | E | -d.ddddE±dd, a decimal exponent
    //     | f | -ddd.dddd, no exponent
    //     | g | 'e' for large exponents, 'f' otherwise
    //     | G | 'E' for large exponents, 'f' otherwise
    // + 'precision'
    //     Sets the number of digits after the decimal point.
    mtd setFormat(strFormat: maybe string)
    {
        if not strFormat.count
        {
            return
        }

        let options = unwrap strFormat
        var cursor  = 0_u64
        if options[0] == '+'
        {
            .forceSign = true
            cursor     += 1
        }

        if cursor < options.count
        {
            switch options[cursor]
            {
            case 'e'_u8, 'E'_u8, 'f'_u8, 'g'_u8, 'G'_u8:
                .fmt   = options[cursor]
                cursor += 1
            }
        }

        if cursor < options.count
        {
            let {value: precision, eat: _, ovf: _} = expect parseU64(options[cursor to])
            Swag.assert(precision <= cast(u64, Swag.S8.Max), "precision overflow")
            .precision = cast(s8, precision)
        }
    }
}

// Describes how an integer is converted to text.
struct ConvertFormatInt
{
    public
    {
        base:      u32 = 10     // Numeric base, from 2 to 16.
        padding:   u8           // ASCII character that pads the output to `width`, or 0 for none.
        width:     u8           // Minimum width of the padded output, sign included, in characters.
        forceSign: bool         // Whether a positive number also gets a sign.
    }
}

impl ConvertFormatInt
{
    // Sets the options that the user format `strFormat` specifies, leaving the others unchanged.
    //
    // The format is `[+][fmt][padding][width]`:
    // + '+'
    //     Forces the sign of a positive number.
    // + 'fmt'
    //     Selects the output format:
    //     | B | Binary
    //     | D | Decimal
    //     | X | Hexadecimal
    // + 'padding'
    //     Sets the ASCII padding character, which must come before a width.
    // + 'width'
    //     Sets the minimum width of the output, in characters.
    mtd setFormat(strFormat: maybe string)
    {
        if not strFormat.count
        {
            return
        }

        let options = unwrap strFormat
        var cursor  = 0_u64
        if options[0] == '+'
        {
            .forceSign = true
            cursor     += 1
        }

        if cursor < options.count
        {
            let previousCursor = cursor
            cursor += 1
            switch options[previousCursor]
            {
            case 'B'_u8: .base = 2
            case 'D'_u8: .base = 10
            case 'X'_u8: .base = 16
            default:     cursor = previousCursor
            }
        }

        if cursor < options.count
        {
            .padding = options[cursor]
            cursor   += 1
        }

        if cursor < options.count
        {
            let {value: width, eat: _, ovf: _} = expect parseU64(options[cursor to])
            Swag.assert(width <= Swag.U8.Max, "padding width overflow")
            .width = cast(u8, width)
        }
    }
}

// Returns the value of `number` without its sign.
internal func magnitudeOf(number: s64)->u64
{
    // The magnitude of `S64.Min` does not fit an `s64`.
    return number < 0 ? ~cast #bit(u64, number) + 1 : cast(u64, number)
}

// Appends the text of an integer to `buf`, from its sign and its value without a sign, formatted by `fmt`.
internal func convertMagnitude(buf: *ConcatBuffer, value: u64, negative: bool, fmt: ConvertFormatInt)
    where ends buf.firstBucket
{
    Swag.assert(2 <= fmt.base and fmt.base <= 16, "invalid convert base")

    // 255 is the maximum supported width. Leave index 0 available as a leading-sign slot.
    var tmp: [256] u8
    var cpt       = 255_u32
    var magnitude = value

    if fmt.base == 10
    {
        // Decimal digits go two at a time, each pair from a division by a constant.
        cpt = 255 - cast(u32, writeAsciiDecimal(tmp, magnitude, false).count)
    }
    else
    {
        const Digits = "0123456789ABCDEF"
        for
        {
            tmp[cpt]  = Digits[magnitude % fmt.base]
            cpt       -= 1
            magnitude /= cast(u64, fmt.base)
            if not magnitude
            {
                break
            }
        }
    }

    // Fill the remaining place with the padding character, so that the total result,
    // including an eventual sign, is 'fmt.width' long.
    if fmt.padding
    {
        let signWidth = negative or fmt.forceSign ? 1_u32 : 0_u32
        while 255 - cpt + signWidth < fmt.width
        {
            tmp[cpt] = fmt.padding
            cpt      -= 1
        }
    }

    // Prepend the negative character
    if negative
    {
        tmp[cpt] = cast(u8, currentNumberFormat().negativeSign)
        cpt      -= 1
    }
    else if fmt.forceSign
    {
        tmp[cpt] = cast(u8, currentNumberFormat().positiveSign)
        cpt      -= 1
    }

    buf.addBytes(tmp[cpt + 1 to])
}

// Appends `true` or `false` to `buf`.
func convertBool(buf: *ConcatBuffer, value: bool)
    where ends buf.firstBucket
{
    buf.addBytes(value ? "true" : "false")
}

// Appends the UTF-8 encoding of `value` to `buf`, or '?' for the zero rune.
func convertRune(buf: *ConcatBuffer, value: rune)
    where ends buf.firstBucket
{
    var arr: [4] u8
    if not value
    {
        buf.addBytes("?")
    }
    else
    {
        let count = Utf8.encodeRune(arr, value)
        buf.addBytes(arr[until count])
    }
}

// Appends the text of `value` to `buf`, choosing the conversion from the type `T` at compile time.
//
// An integer or a floating-point number uses its default format overridden by `strFormat`, and
// ignores `convFmt`. Other types go through [[Core.StrConv.convertAny]].
func convert!{T}(buf: *ConcatBuffer, value: T, convFmt: ConvertFormat, strFormat: maybe string)
    where ends buf.firstBucket
    where buf.firstBucket apart from value, strFormat
{
    #static if Reflection.isInteger(T)
    {
        var fmt: ConvertFormatInt
        fmt.setFormat(strFormat)
        #static if T == s8 or T == s16 or T == s32 or T == s64
        {
            convertMagnitude(buf, magnitudeOf(cast(s64, value)), value < 0, fmt)
        }
        else
        {
            convertMagnitude(buf, cast(u64, value), false, fmt)
        }
    }
    else if Reflection.isFloat(T)
    {
        var fmt: ConvertFormatFloat
        fmt.setFormat(strFormat)
        Dtoa.append(buf, cast(f64, value), fmt.fmt, cast(s64, fmt.precision), fmt.forceSign)
    }
    else if Reflection.isBool(T)
    {
        convertBool(buf, value)
    }
    else if Reflection.isRune(T)
    {
        convertRune(buf, value)
    }
    else if Reflection.isString(T)
    {
        buf.addBytes(value)
    }
    else if Reflection.isFunction(T)
    {
        // A function has no text, and its closure stays with the caller.
        buf.addBytes("?")
    }
    else
    {
        convertAny(buf, value, convFmt, strFormat)
    }
}
