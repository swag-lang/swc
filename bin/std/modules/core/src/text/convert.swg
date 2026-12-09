#global public
#global namespace StrConv

using Swag, Globalization

// Writes an ASCII decimal magnitude backwards from `end`, with an optional minus sign.
internal func writeAsciiDecimal(end: [*] u8, value: u64, negative: bool)->[*] u8
{
    const DigitPairs = "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899"
    var current   = end
    var remaining = value
    while remaining >= 100
    {
        let quotient = remaining / 100
        let pair     = (remaining - quotient * 100) * 2
        current    -= 2
        current[0] = DigitPairs[pair]
        current[1] = DigitPairs[pair + 1]
        remaining  = quotient
    }

    if remaining < 10
    {
        current       -= 1
        deref current = '0'_u8 + cast(u8, remaining)
    }
    else
    {
        current    -= 2
        current[0] = DigitPairs[remaining * 2]
        current[1] = DigitPairs[remaining * 2 + 1]
    }

    if negative
    {
        current       -= 1
        deref current = '-'
    }

    return current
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
        let buffer  = strFormat.buffer
        let countof = strFormat.count
        if buffer == null or countof == 0
        {
            return
        }

        var cpt = 0_u32

        // Force sign for positive numbers
        if buffer[cpt] == '+'_u8
        {
            .forceSign = true
            cpt        += 1
        }

        // Format
        if cpt < countof
        {
            switch buffer[cpt]
            {
            case 'e'_u8, 'E'_u8, 'f'_u8, 'g'_u8, 'G'_u8:
                .fmt = buffer[cpt]
                cpt  += 1
            }
        }

        // Precision
        if cpt < countof
        {
            let {value: userWidth, eat: eatCount, ovf: _} = expect parseU64(Swag.makeString(buffer + cpt, cast(u64, (countof - cpt))))
            Swag.assert(userWidth <= cast(u64, Swag.S8.Max), "precision overflow")
            if eatCount
            {
                .precision = cast(s8, userWidth)
            }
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
        let buffer  = strFormat.buffer
        let countof = strFormat.count
        if buffer == null or countof == 0
        {
            return
        }

        var cpt = 0_u32

        // Force sign for positive numbers
        if buffer[cpt] == '+'_u8
        {
            .forceSign = true
            cpt        += 1
        }

        // Base
        if cpt >= countof
        {
            return
        }

        switch buffer[cpt]
        {
        case 'B'_u8:
            .base = 2
            cpt   += 1

        case 'D'_u8:
            .base = 10
            cpt   += 1

        case 'X'_u8:
            .base = 16
            cpt   += 1
        }

        // Next comes the padding characters
        if cpt >= countof
        {
            return
        }

        .padding = buffer[cpt]
        cpt      += 1

        // Next comes the padding width
        if cpt >= countof
        {
            return
        }

        let {value: userWidth, eat: eatCount, ovf: _} = expect parseU64(Swag.makeString(buffer + cpt, cast(u64, countof) - cpt))
        Swag.assert(userWidth <= 255, "padding width overflow")
        if eatCount
        {
            .width = cast(u8, userWidth)
        }
    }
}

// Appends the text of `value` to `buf`, formatted by `convFmt` and the user format `strFormat`.
//
// Numbers follow their format, a pointer is written in hexadecimal, an enum value by name, a
// slice or an array as a bracketed list, and a struct through [[Core.StrConv.convertStruct]].
// A type the conversion does not know is written as '?'.
func convertAny(buf: *ConcatBuffer, value: maybe const any, convFmt: ConvertFormat, strFormat: maybe string)
{
    var valueData = value.buffer
    var type      = Reflection.resolveAliases(Swag.kindOf(value))

    // A reference
    if Reflection.isPointerRef(type)
    {
        let ptrType = assume cast(*const TypeInfoPointer, type)
        valueData = deref cast(*const (*void), unwrap valueData)
        type      = ptrType.pointedType
    }

    let concreteValue = Swag.makeAny(valueData, type)

    // This is a type
    if Reflection.isType(type)
    {
        let ptrType = deref cast(*const maybe typeinfo, unwrap valueData)
        if ptrType
        {
            buf.addBytes(ptrType.fullname)
        }
        else
        {
            buf.addBytes("null")
        }

        return
    }

    // A pointer, whatever type
    if Reflection.isPointer(type)
    {
        if type.flags & TypeInfoFlags.CString
        {
            let ptr = deref cast(*const ([*] u8), unwrap valueData)
            let len = cast(maybe cstring, ptr).count
            buf.addBytes(Swag.makeSlice(ptr, len))
            return
        }

        var fmt: ConvertFormatInt
        fmt.base    = 16
        fmt.width   = 16
        fmt.padding = '0'_u8
        fmt.setFormat(strFormat)
        convertInt(buf, deref cast(*const u64, unwrap valueData), fmt)
        return
    }

    // An enum value
    if Reflection.isEnum(type)
    {
        let enumName = Reflection.enumName(type, valueData)
        if not enumName.isEmpty()
        {
            buf.addBytes(enumName.toSlice())
        }
        else
        {
            buf.addBytes("?")
        }

        return
    }

    // A struct
    if Reflection.isStruct(type)
    {
        convertStruct(buf, concreteValue, convFmt, strFormat)
        return
    }

    // A slice
    if Reflection.isSlice(type)
    {
        let ptrSlice = assume cast(*const TypeInfoSlice, type)
        buf.addBytes("[")

        let sl       = cast(maybe [..] const u8, valueData)
        var bufSlice = sl.buffer
        for index in sl.count
        {
            if index
            {
                buf.addBytes(", ")
            }

            let v = Swag.makeAny(bufSlice, ptrSlice.pointedType)
            convertAny(buf, v, convFmt, strFormat)
            bufSlice += ptrSlice.pointedType.sizeof
        }

        buf.addBytes("]")
        return
    }

    // A static array
    if Reflection.isStaticArray(type)
    {
        let ptrArr = assume cast(*const TypeInfoArray, type)
        var bufArr = cast(maybe [*] const u8, valueData)

        buf.addBytes("[")
        for index in ptrArr.count
        {
            if index
            {
                buf.addBytes(", ")
            }

            let v = Swag.makeAny(bufArr, ptrArr.pointedType)
            convertAny(buf, v, convFmt, strFormat)
            bufArr += ptrArr.pointedType.sizeof
        }

        buf.addBytes("]")
        return
    }

    if Reflection.isInteger(type)
    {
        convertIntAny(buf, concreteValue, convFmt, strFormat)
        return
    }

    if Reflection.isFloat(type)
    {
        convertFloatAny(buf, concreteValue, convFmt, strFormat)
        return
    }

    // Any
    if Reflection.isAny(type)
    {
        let ptrAny = cast(* const maybe any, unwrap valueData)
        buf.addBytes("{type = ")
        let typeAny = Swag.kindOf(deref ptrAny)
        convertAny(buf, typeAny, convFmt, strFormat)
        buf.addBytes(", value = ")
        if (deref ptrAny).buffer
        {
            convertAny(buf, unwrap deref ptrAny, convFmt, strFormat)
        }
        else
        {
            buf.addBytes("null")
        }

        buf.addBytes("}")
        return
    }

    // `const any` keeps qualifiers on native payload types, so exact typeinfo
    // matching is too strict here. Switch on the native kind instead.
    if Reflection.isNative(type)
    {
        let typeNative = assume cast(*const TypeInfoNative, type)
        switch typeNative.nativeKind
        {
        case .Bool:
            convertBool(buf, deref cast(*const bool, unwrap valueData))
            return

        case .Rune:
            convertRune(buf, deref cast(*const rune, unwrap valueData))
            return

        case .String:
            buf.addBytes(deref cast(*const string, unwrap valueData))
            return

        default:
            break
        }
    }

    buf.addBytes("?")
}

// Appends the text of the struct `value` to `buf`.
//
// A [[Core.String]] is written as is, a struct that implements [[Core.StrConv.IConvert]] writes
// itself, and any other struct is written as `{field = value, ...}`.
func convertStruct(buf: *ConcatBuffer, value: maybe const any, convFmt: ConvertFormat, strFormat: maybe string)
{
    let kindof = assume cast(*const Swag.TypeInfoStruct, Swag.kindOf(value))
    Swag.assert(kindof.kind == TypeInfoKind.Struct, "this is not a structure")
    let ptr = cast(maybe [*] const u8, value.buffer)

    // Core.String
    if kindof == String
    {
        let ptrStr = cast(*const String, unwrap ptr)
        buf.addBytes(ptrStr.toSlice())
        return
    }

    // A structure with an implementation of IConvert
    if let itf = Swag.makeInterface(ptr, kindof, IConvert)
    {
        itf.convert(buf, convFmt, strFormat)
        return
    }

    // Do it field by field
    buf.addBytes("{")
    for field, index in kindof.fields
    {
        if index
        {
            buf.addBytes(", ")
        }

        buf.addBytes(field.name())
        buf.addBytes(" = ")
        let val = Swag.makeAny(ptr + field.offset, field.pointedType())
        convertAny(buf, val, convFmt, strFormat)
    }

    buf.addBytes("}")
}

// Appends the text of the floating-point `value` to `buf`, formatted by `fmt`.
func convertFloat(buf: *ConcatBuffer, value: maybe const any, fmt: ConvertFormatFloat)
{
    let kindof = assume cast(*const Swag.TypeInfoNative, Swag.kindOf(value))
    Swag.assert(kindof.flags & TypeInfoFlags.Float != 0, "value to convert is not a float")

    let dataof = value.buffer

    var value64: f64
    switch kindof.nativeKind
    {
    case .F32: value64 = cast(f64, deref cast(*const f32, unwrap dataof))
    case .F64: value64 = deref cast(*const f64, unwrap dataof)
    default:   break
    }

    Dtoa.append(buf, value64, fmt.fmt, cast(s64, fmt.precision), fmt.forceSign)
}

// Appends a floating-point value using invariant signs and a decimal point.
public func convertFloatInvariant(buf: *ConcatBuffer, value: maybe const any, fmt: ConvertFormatFloat)
{
    let kindof = assume cast(*const Swag.TypeInfoNative, Swag.kindOf(value))
    Swag.assert(kindof.flags & TypeInfoFlags.Float != 0, "value to convert is not a float")

    let dataof = value.buffer
    var value64: f64
    switch kindof.nativeKind
    {
    case .F32: value64 = cast(f64, deref cast(*const f32, unwrap dataof))
    case .F64: value64 = deref cast(*const f64, unwrap dataof)
    default:   break
    }

    Dtoa.appendInvariant(buf, value64, fmt.fmt, cast(s64, fmt.precision), fmt.forceSign)
}

// Appends the text of the integer `value` to `buf`, formatted by `fmt`.
func convertInt(buf: *ConcatBuffer, value: maybe const any, fmt: ConvertFormatInt)
{
    let kindof = assume cast(*const Swag.TypeInfoNative, Swag.kindOf(value))
    Swag.assert(kindof.flags & TypeInfoFlags.Integer != 0, "value to convert is not an integer")
    Swag.assert(0 < fmt.base and fmt.base <= 16, "invalid convert base")

    let dataof = value.buffer
    var bits   = kindof.sizeof * 8

    var value64:     u64
    var signedValue: s64

    var overflowS64 = false
    switch kindof.nativeKind
    {
    case .S8:
        signedValue = cast(s64, deref cast(*const s8, unwrap dataof))
        value64     = cast(u64, Math.abs(signedValue))

    case .S16:
        signedValue = cast(s64, deref cast(*const s16, unwrap dataof))
        value64     = cast(u64, Math.abs(signedValue))

    case .S32:
        signedValue = cast(s64, deref cast(*const s32, unwrap dataof))
        value64     = cast(u64, Math.abs(signedValue))

    case .S64:
        signedValue = deref cast(*const s64, unwrap dataof)
        if signedValue == Swag.S64.Min
        {
            overflowS64 = true
        }
        else
        {
            value64 = cast(u64, Math.abs(signedValue))
        }

    case .U8:
        value64 = cast(u64, deref cast(*const u8, unwrap dataof))

    case .U16:
        value64 = cast(u64, deref cast(*const u16, unwrap dataof))

    case .U32:
        value64 = cast(u64, deref cast(*const u32, unwrap dataof))

    case .U64:
        value64 = deref cast(*const u64, unwrap dataof)

    default:
        break
    }

    const Tbl = "0123456789ABCDEF"

    // 255 is the maximum supported width. Leave index 0 available as a leading-sign slot.
    var tmp: [256] u8
    var cpt = 255_u32

    if fmt.base == 10
    {
        // Decimal digits go two at a time, each pair from a division by a constant.
        let magnitude = overflowS64 ? cast(u64, Swag.S64.Max) + 1 : value64
        let end       = cast([*] u8, ref tmp[0]) + tmp.count
        let start     = writeAsciiDecimal(end, magnitude, false)
        cpt = 255 - cast(u32, end - start)
    }
    else
    {
        // Special case for the lower digit of Swag.S64.Min
        // We have 9_223_372_036_854_775_807, and we want -9_223_372_036_854_775_808
        // So use '8' instead of '7'
        if overflowS64
        {
            let c = Tbl[8 % fmt.base]
            tmp[cpt]  = c
            cpt, bits -= 1
            switch fmt.base
            {
            case 2:  value64 = 4611686018427387904
            case 16: value64 = 576460752303423488
            }
        }

        for bits
        {
            let c = Tbl[value64 % fmt.base]
            tmp[cpt] = c
            cpt      -= 1
            value64  /= cast(u64, fmt.base)
            if not value64
            {
                break
            }
        }
    }

    // Fill the remaining place with the padding character, so that the total result,
    // including an eventual sign, is 'fmt.width' long.
    if fmt.padding
    {
        let signWidth = signedValue < 0 or fmt.forceSign ? 1_u32 : 0_u32
        var curWidth  = 255 - cpt
        while curWidth < fmt.width and cpt > signWidth
        {
            if curWidth + signWidth >= fmt.width
            {
                break
            }

            tmp[cpt] = fmt.padding
            curWidth += 1
            cpt      -= 1
        }
    }

    // Prepend the negative character
    if signedValue < 0
    {
        tmp[cpt] = cast(u8, g_CultureInfo.numberFormat.negativeSign)
        cpt      -= 1
    }
    else if fmt.forceSign
    {
        tmp[cpt] = cast(u8, g_CultureInfo.numberFormat.positiveSign)
        cpt      -= 1
    }

    buf.addBytes(tmp[cpt + 1 to])
}

// Appends the text of the floating-point `value` to `buf`, formatted by `convFmt` and the user format `strFormat`.
func convertFloatAny(buf: *ConcatBuffer, value: maybe const any, convFmt: ConvertFormat, strFormat: maybe string)
{
    Swag.assert(Swag.kindOf(value).flags & TypeInfoFlags.Float != 0, "value to convert is not a float")

    var fmt = convFmt.formatFloat
    fmt.setFormat(strFormat)
    convertFloat(buf, value, fmt)
}

// Appends the text of the integer `value` to `buf`, formatted by `convFmt` and the user format `strFormat`.
func convertIntAny(buf: *ConcatBuffer, value: maybe const any, convFmt: ConvertFormat, strFormat: maybe string)
{
    Swag.assert(Swag.kindOf(value).flags & TypeInfoFlags.Integer != 0, "value to convert is not an integer")

    var fmt = convFmt.formatInt
    fmt.setFormat(strFormat)
    convertInt(buf, value, fmt)
}

// Appends `true` or `false` to `buf`.
func convertBool(buf: *ConcatBuffer, value: bool)
{
    buf.addBytes(value ? "true" : "false")
}

// Appends the UTF-8 encoding of `value` to `buf`, or '?' for the zero rune.
func convertRune(buf: *ConcatBuffer, value: rune)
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
{
    #static if Reflection.isInteger(T)
    {
        var fmt: ConvertFormatInt
        fmt.setFormat(strFormat)
        convertInt(buf, value, fmt)
    }
    else if Reflection.isFloat(T)
    {
        var fmt: ConvertFormatFloat
        fmt.setFormat(strFormat)
        convertFloat(buf, value, fmt)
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
    else
    {
        convertAny(buf, value, convFmt, strFormat)
    }
}
