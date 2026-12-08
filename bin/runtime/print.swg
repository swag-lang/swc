using Swag

#[Discardable, Safety(.All, false)]
func __itoa(result: [*] u8, value: s64)->[*] u8
{
    const conv = "zyxwvutsrqponmlkjihgfedcba9876543210123456789abcdefghijklmnopqrstuvwxyz"

    var ptr      = result
    var orgValue = value
    for
    {
        let tmpValue = orgValue
        orgValue  /= 10
        deref ptr = conv[35 + (tmpValue - (orgValue * 10))]
        ptr       += 1
        if not orgValue
        {
            break
        }
    }

    if value < 0
    {
        deref ptr = '-'
        ptr       += 1
    }

    let retVal = ptr
    deref ptr = 0
    ptr       -= 1

    var ptr1 = result
    while ptr1 < ptr
    {
        let tmpChar = deref ptr
        deref ptr  = deref ptr1
        ptr        -= 1
        deref ptr1 = tmpChar
        ptr1       += 1
    }

    return retVal
}

#[Discardable, Safety(.All, false)]
func __utoa(result: [*] u8, value: u64)->[*] u8
{
    const conv = "zyxwvutsrqponmlkjihgfedcba9876543210123456789abcdefghijklmnopqrstuvwxyz"

    var ptr      = result
    var orgValue = value
    for
    {
        let tmpValue = orgValue
        orgValue  /= 10_u64
        deref ptr = conv[35_u64 + (tmpValue - (orgValue * 10_u64))]
        ptr       += 1
        if not orgValue
        {
            break
        }
    }

    let retVal = ptr
    deref ptr = 0
    ptr       -= 1

    var ptr1 = result
    while ptr1 < ptr
    {
        let tmpChar = deref ptr
        deref ptr  = deref ptr1
        ptr        -= 1
        deref ptr1 = tmpChar
        ptr1       += 1
    }

    return retVal
}

#[Safety(.All, false)]
private func __ftoaScientific(result: [*] u8, value: f64)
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
    for 16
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

    __itoa(ptr, exponent)
}

#[Safety(.All, false)]
func __ftoa(result: [*] u8, value: f64)
{
    if value != value
    {
        Swag.memcpy(result, "nan".buffer, 4)
        return
    }

    if value > Swag.F64.Max or value < -Swag.F64.Max
    {
        if value < 0
        {
            Swag.memcpy(result, "-inf".buffer, 5)
        }
        else
        {
            Swag.memcpy(result, "inf".buffer, 4)
        }

        return
    }

    // The fixed-point path converts the integer part to s64. Large finite floats still
    // have a meaningful decimal form, but must not pass through that narrowing cast.
    if value >= cast(f64, Swag.S64.Max) or value < cast(f64, Swag.S64.Min)
    {
        __ftoaScientific(result, value)
        return
    }

    var ipart = cast(s64, value)
    var fpart = value - cast(f64, ipart)

    const AfterFracN = 8
    var afterPoint = AfterFracN
    if fpart < 0
    {
        fpart = -fpart
    }

    while afterPoint
    {
        fpart      *= 10
        afterPoint -= 1
    }

    var fractional = cast(s64, fpart)
    if fpart - fractional > 0.5
    {
        fractional += 1
    }

    if fractional == 100000000
    {
        if value < 0
        {
            ipart -= 1
        }
        else
        {
            ipart += 1
        }

        fractional = 0
    }

    var n = result
    if ipart == 0
    {
        if value < 0
        {
            deref n = '-'
            n       += 1
        }

        n[0] = '0'
        n    += 1
    }
    else
    {
        n = __itoa(result, ipart)
    }

    n[0] = '.'
    n    += 1

    // Count padding after rounding: a carry can consume a leading fractional zero.
    var leadingZeros = 0
    if fractional
    {
        var place = 10000000_s64
        while fractional < place
        {
            leadingZeros += 1
            place        /= 10
        }
    }

    while leadingZeros
    {
        n[0]         = '0'
        n            += 1
        leadingZeros -= 1
    }

    __itoa(n, fractional)
}

func __printU64(value: u64)
{
    var buf: [100] u8
    __utoa(ref buf[0], value)
    let str = cast(string, Swag.makeSlice(ref buf[0], cast(cstring, ref buf[0]).count))
    __printString(str)
}

func __printS64(value: s64)
{
    var buf: [100] u8
    __itoa(ref buf[0], value)
    let str = cast(string, Swag.makeSlice(ref buf[0], cast(cstring, ref buf[0]).count))
    __printString(str)
}

func __printF64(value: f64)
{
    var buf: [100] u8
    __ftoa(ref buf[0], value)
    let str = cast(string, Swag.makeSlice(ref buf[0], cast(cstring, ref buf[0]).count))
    __printString(str)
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

// Compares the content of two slices, and returns 'true' if they hold the same elements.
// '==' between two slices of the same element type lowers to this call, so it answers the
// same question as 'Swag.stringCmp' does for two strings.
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
