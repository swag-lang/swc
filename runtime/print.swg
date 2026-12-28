using Swag

// Writes `value` in decimal followed by a null terminator, and returns the terminator's address.
#[Discardable, Safety(.All, false)]
func __utoa(result: [*] u8, value: u64)->[*] u8
{
    var cursor    = result
    var remaining = value
    for
    {
        let quotient = remaining / 10
        deref cursor = cast(u8, '0') + cast(u8, remaining - quotient * 10)
        cursor       += 1
        remaining    = quotient
        if not remaining
        {
            break
        }
    }

    let terminator = cursor
    deref terminator = 0

    // The digits came out lowest first.
    var first = result
    var last  = terminator - 1
    while first < last
    {
        let digit = deref first
        deref first = deref last
        deref last  = digit
        first       += 1
        last        -= 1
    }

    return terminator
}

// Writes `value` like [[__utoa]], with a leading minus sign when it is negative.
#[Discardable, Safety(.All, false)]
func __itoa(result: [*] u8, value: s64)->[*] u8
{
    if value >= 0
    {
        return __utoa(result, cast(u64, value))
    }

    // Negating the bits rather than the value keeps the smallest `s64` representable.
    deref result = '-'
    return __utoa(result + 1, 0_u64 - #wrap cast #bit (u64, value))
}

#[Safety(.All, false)]
private func __ftoaScientific(result: [*] u8, value: f64)->[*] u8
{
    var mantissa = value < 0 ? -value : value
    var exponent = 0_s64
    while mantissa >= 10
    {
        mantissa /= 10
        exponent += 1
    }

    var ptr = result
    if value < 0
    {
        deref ptr = '-'
        ptr       += 1
    }

    let firstDigit = cast(u8, mantissa)
    deref ptr = cast(u8, '0') + firstDigit
    ptr       += 1
    mantissa  = (mantissa - firstDigit) * 10
    deref ptr = '.'
    ptr       += 1

    // Seventeen significant digits retain the useful precision of an f64.
    for _ in 16
    {
        let digit = cast(u8, mantissa)
        deref ptr = cast(u8, '0') + digit
        ptr       += 1
        mantissa  = (mantissa - digit) * 10
    }

    deref ptr = 'e'
    ptr       += 1
    if exponent >= 0
    {
        deref ptr = '+'
        ptr       += 1
    }

    return __itoa(ptr, exponent)
}

// Writes `value` with eight fractional digits, or in scientific notation when its integer part does
// not fit in an `s64`. The text ends with a null terminator, whose address is returned.
#[Safety(.All, false)]
func __ftoa(result: [*] u8, value: f64)->[*] u8
{
    if value != value
    {
        Swag.memcpy(result, "nan".buffer, 4)
        return result + 3
    }

    if value > Swag.F64.Max or value < -Swag.F64.Max
    {
        if value < 0
        {
            Swag.memcpy(result, "-inf".buffer, 5)
            return result + 4
        }

        Swag.memcpy(result, "inf".buffer, 4)
        return result + 3
    }

    // The fixed-point path converts the integer part to s64. Large finite floats still
    // have a meaningful decimal form, but must not pass through that narrowing cast.
    if value >= cast(f64, Swag.S64.Max) or value < cast(f64, Swag.S64.Min)
    {
        return __ftoaScientific(result, value)
    }

    const FractionDigits = 8
    const FractionScale  = 100_000_000_s64

    var integer  = cast(s64, value)
    var fraction = value - cast(f64, integer)
    if fraction < 0
    {
        fraction = -fraction
    }

    for _ in FractionDigits
    {
        fraction *= 10
    }

    var decimals = cast(s64, fraction)
    if fraction - decimals > 0.5
    {
        decimals += 1
    }

    if decimals == FractionScale
    {
        integer  += value < 0 ? -1 : 1
        decimals = 0
    }

    // An integer part of zero carries no sign of its own.
    var cursor = result
    if integer == 0 and value < 0
    {
        deref cursor = '-'
        cursor       += 1
    }

    cursor       = __itoa(cursor, integer)
    deref cursor = '.'
    cursor       += 1

    // Count padding after rounding: a carry can consume a leading fractional zero.
    if decimals
    {
        var place = FractionScale / 10
        while decimals < place
        {
            deref cursor = '0'
            cursor       += 1
            place        /= 10
        }
    }

    return __itoa(cursor, decimals)
}

func __printU64(value: u64)
{
    var buffer: [32] u8
    let text:   [*] u8 = ref buffer[0]
    __printString(Swag.makeString(text, cast(u64, __utoa(text, value) - text)))
}

func __printS64(value: s64)
{
    var buffer: [32] u8
    let text:   [*] u8 = ref buffer[0]
    __printString(Swag.makeString(text, cast(u64, __itoa(text, value) - text)))
}

func __printF64(value: f64)
{
    var buffer: [64] u8
    let text:   [*] u8 = ref buffer[0]
    __printString(Swag.makeString(text, cast(u64, __ftoa(text, value) - text)))
}

// Basic print to console function
func print(params: ...)
{
    for it in params
    {
        var v  = it
        var ko = Swag.kindOf(v)

        if ko.flags & TypeInfoFlags.PointerRef
        {
            let ptr = cast(*const TypeInfoPointer, cast(*const void, ko))
            ko = cast(typeinfo, ptr.pointedType)
            let val = cast(**u64, v.buffer)
            v = Swag.makeAny(deref val, ko)
        }

        if ko.flags & TypeInfoFlags.PointerTypeInfo
        {
            #[Safety(.Assume, false)]
            let ptr = deref cast(*const (*const TypeInfo), v.buffer)
            __printString(ptr.name)
            continue
        }

        if ko.flags & TypeInfoFlags.CString
        {
            #[Safety(.Assume, false)]
            let ptr = deref cast(*const ([*] const u8), v.buffer)
            let len = cast(const cstring, ptr).count
            __printString(Swag.makeString(ptr, len))
            continue
        }

        if ko.kind == .Pointer
        {
            #[Safety(.Assume, false)]
            __printU64(deref cast(*const u64, v.buffer))
            continue
        }

        // Dispatch on the native kind, not on type identity: a qualified payload such as
        // 'maybe string' carries its own typeinfo, so matching the bare type would send it to
        // the '?' fallback and silently drop the value it was asked to print.
        if ko.kind == .Native
        {
            let native = cast(*const TypeInfoNative, cast(*const void, ko))
            let data   = v.buffer
            switch native.nativeKind
            {
            case .S8:     __printS64(cast(s64, deref cast(*const s8, data)))
            case .S16:    __printS64(cast(s64, deref cast(*const s16, data)))
            case .S32:    __printS64(cast(s64, deref cast(*const s32, data)))
            case .S64:    __printS64(deref cast(*const s64, data))
            case .U8:     __printU64(cast(u64, deref cast(*const u8, data)))
            case .U16:    __printU64(cast(u64, deref cast(*const u16, data)))
            case .U32:    __printU64(cast(u64, deref cast(*const u32, data)))
            case .U64:    __printU64(deref cast(*const u64, data))
            case .Rune:   __printU64(cast(u64, deref cast(*const rune, data)))
            case .F32:    __printF64(deref cast(*const f32, data))
            case .F64:    __printF64(deref cast(*const f64, data))
            case .String: __printString(deref cast(*const string, data))
            case .Bool:   __printString(deref cast(*const bool, data) ? "true" : "false")
            default:      __printString("?")
            }

            continue
        }

        __printString("?")
    }
}

// Compares two strings, and returns 'true' if they are equal.
func stringCmp(str1: maybe string, str2: maybe string)->bool
{
    let num1 = str1.count
    let num2 = str2.count
    if num1 != num2
    {
        return false
    }

    let data1 = str1.buffer
    let data2 = str2.buffer
    if num1 == 0 or data1 == data2
    {
        return true
    }

    // Different data cannot be equal when either side is null: an equal pair was answered above.
    if data1 == null or data2 == null
    {
        return false
    }

    // Short contents, the common case for names and keys, are compared in place.
    if num1 <= 32
    {
        return __memoryEqualSmall(data1, data2, num1)
    }

    return __memoryEqualLarge(data1, data2, num1)
}

// Compares the content of two slices, and returns 'true' if they hold the same bytes.
// '==' between two slices lowers to this call when their elements compare as bytes, so it
// answers the same question as 'Swag.stringCmp' does for two strings.
func __sliceCmp(data1, data2: maybe [*] const void, count1, count2, sizeOf: u64)->bool
{
    if count1 != count2
    {
        return false
    }

    if count1 == 0
    {
        return true
    }

    if data1 == null or data2 == null
    {
        return data1 == data2
    }

    if data1 == data2
    {
        return true
    }

    return __memoryEqualLarge(data1, data2, count1 * sizeOf)
}
