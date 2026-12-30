using Swag

// Copies the decimal text and its terminator into the caller's raw buffer.
// Returns the address of the terminator.
#[Discardable, Safety(.All, false)]
func __utoa(result: [*] u8, value: u64)->[*] u8
{
    var buffer: [IntegerTextCapacity] u8
    let count = __writeUnsignedText(ref buffer, value)
    Swag.memcpy(result, ref buffer[0], count + 1)
    return result + count
}

// Copies the signed decimal text and its terminator into the caller's raw buffer.
// Returns the address of the terminator.
#[Discardable, Safety(.All, false)]
func __itoa(result: [*] u8, value: s64)->[*] u8
{
    var buffer: [IntegerTextCapacity] u8
    let count = __writeSignedText(ref buffer, value)
    Swag.memcpy(result, ref buffer[0], count + 1)
    return result + count
}

// Copies the floating-point text and its terminator into the caller's raw buffer.
// Returns the address of the terminator.
#[Safety(.All, false)]
func __ftoa(result: [*] u8, value: f64)->[*] u8
{
    var buffer: [FloatTextCapacity] u8
    let count = __writeFloatText(ref buffer, value)
    Swag.memcpy(result, ref buffer[0], count + 1)
    return result + count
}

func __printU64(value: u64)
{
    var buffer: [IntegerTextCapacity] u8
    let count = __writeUnsignedText(ref buffer, value)
    __printString(cast(string, buffer[until count]))
}

func __printS64(value: s64)
{
    var buffer: [IntegerTextCapacity] u8
    let count = __writeSignedText(ref buffer, value)
    __printString(cast(string, buffer[until count]))
}

func __printF64(value: f64)
{
    var buffer: [FloatTextCapacity] u8
    let count = __writeFloatText(ref buffer, value)
    __printString(cast(string, buffer[until count]))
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
