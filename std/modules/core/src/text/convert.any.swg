// The conversions of a value whose type is known only when the program runs. They read what the type of the value says, through its
// address, so this source is not strict. The conversions of a value that has a type of its own are in convert.swg.
#global public
#global namespace StrConv

using Swag, Globalization

// Appends `count` contiguous values of type `type` as a bracketed list.
private func convertElements(buf: *ConcatBuffer, values: maybe [*] const u8, count: u64, type: typeinfo, convFmt: ConvertFormat, strFormat: maybe string)
{
    buf.addBytes("[")
    var current = values
    for index in count
    {
        if index
        {
            buf.addBytes(", ")
        }

        convertAny(buf, Swag.makeAny(current, type), convFmt, strFormat)
        current += type.sizeof
    }

    buf.addBytes("]")
}

// Appends the text of `value` to `buf`, formatted by `convFmt` and the user format `strFormat`.
//
// Numbers follow their format, a pointer is written in hexadecimal, an enum value by name, a
// slice or an array as a bracketed list, and a struct through [[Core.StrConv.convertStruct]].
// A type the conversion does not know is written as '?'.
func convertAny(buf: *ConcatBuffer, value: maybe const any, convFmt: ConvertFormat, strFormat: maybe string)
    where ends buf.firstBucket
    where buf.firstBucket apart from value, strFormat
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
        let sliceType = assume cast(*const TypeInfoSlice, type)
        let slice     = cast(maybe [..] const u8, valueData)
        convertElements(buf, slice.buffer, slice.count, sliceType.pointedType, convFmt, strFormat)
        return
    }

    // A static array
    if Reflection.isStaticArray(type)
    {
        let arrayType = assume cast(*const TypeInfoArray, type)
        convertElements(buf, cast(maybe [*] const u8, valueData), arrayType.count, arrayType.pointedType, convFmt, strFormat)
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
    where ends buf.firstBucket
    where buf.firstBucket apart from value, strFormat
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

// Returns the `f32` or `f64` that `value` holds.
private func floatValue(value: maybe const any)->f64
{
    let type = assume cast(*const Swag.TypeInfoNative, Swag.kindOf(value))
    Swag.assert(type.flags & TypeInfoFlags.Float != 0, "value to convert is not a float")
    let data = unwrap value.buffer
    return type.nativeKind == .F32 ? cast(f64, deref cast(*const f32, data)) : deref cast(*const f64, data)
}

// Appends the text of the floating-point `value` to `buf`, formatted by `fmt`.
func convertFloat(buf: *ConcatBuffer, value: maybe const any, fmt: ConvertFormatFloat)
    where ends buf.firstBucket
    where buf.firstBucket apart from value
{
    Dtoa.append(buf, floatValue(value), fmt.fmt, cast(s64, fmt.precision), fmt.forceSign)
}

// Appends a floating-point value using invariant signs and a decimal point.
public func convertFloatInvariant(buf: *ConcatBuffer, value: maybe const any, fmt: ConvertFormatFloat)
    where ends buf.firstBucket
    where buf.firstBucket apart from value
{
    Dtoa.appendInvariant(buf, floatValue(value), fmt.fmt, cast(s64, fmt.precision), fmt.forceSign)
}

// Appends the text of the integer `value` to `buf`, formatted by `fmt`.
func convertInt(buf: *ConcatBuffer, value: maybe const any, fmt: ConvertFormatInt)
    where ends buf.firstBucket
    where buf.firstBucket apart from value
{
    let kindof = assume cast(*const Swag.TypeInfoNative, Swag.kindOf(value))
    Swag.assert(kindof.flags & TypeInfoFlags.Integer != 0, "value to convert is not an integer")

    let data = unwrap value.buffer
    var signedValue: s64
    var magnitude:   u64
    switch kindof.nativeKind
    {
    case .S8:  signedValue = cast(s64, deref cast(*const s8, data))
    case .S16: signedValue = cast(s64, deref cast(*const s16, data))
    case .S32: signedValue = cast(s64, deref cast(*const s32, data))
    case .S64: signedValue = deref cast(*const s64, data)
    case .U8:  magnitude = cast(u64, deref cast(*const u8, data))
    case .U16: magnitude = cast(u64, deref cast(*const u16, data))
    case .U32: magnitude = cast(u64, deref cast(*const u32, data))
    case .U64: magnitude = deref cast(*const u64, data)
    default:   break
    }

    if signedValue
    {
        magnitude = magnitudeOf(signedValue)
    }

    convertMagnitude(buf, magnitude, signedValue < 0, fmt)
}

// Appends the text of the floating-point `value` to `buf`, formatted by `convFmt` and the user format `strFormat`.
func convertFloatAny(buf: *ConcatBuffer, value: maybe const any, convFmt: ConvertFormat, strFormat: maybe string)
    where ends buf.firstBucket
    where buf.firstBucket apart from value, strFormat
{
    Swag.assert(Swag.kindOf(value).flags & TypeInfoFlags.Float != 0, "value to convert is not a float")

    var fmt = convFmt.formatFloat
    fmt.setFormat(strFormat)
    convertFloat(buf, value, fmt)
}

// Appends the text of the integer `value` to `buf`, formatted by `convFmt` and the user format `strFormat`.
func convertIntAny(buf: *ConcatBuffer, value: maybe const any, convFmt: ConvertFormat, strFormat: maybe string)
    where ends buf.firstBucket
    where buf.firstBucket apart from value, strFormat
{
    Swag.assert(Swag.kindOf(value).flags & TypeInfoFlags.Integer != 0, "value to convert is not an integer")

    var fmt = convFmt.formatInt
    fmt.setFormat(strFormat)
    convertInt(buf, value, fmt)
}
