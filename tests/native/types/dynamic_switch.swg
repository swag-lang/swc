#global private

struct SwitchDynamicValue
{
    value: s32 = 17
}

struct SwitchDynamicOther {}

func readDynamicCase(value: const any)->s32
{
    switch value
    {
    case SwitchDynamicOther:
        return -1
    case SwitchDynamicValue as item where item.value < 0:
        return -2
    case SwitchDynamicValue as item:
        return item.value
    case s32 as number:
        return deref number
    default:
        return 0
    }
}

#test
{
    var value: SwitchDynamicValue
    Swag.require(readDynamicCase(ref value) == 17)
    Swag.require(readDynamicCase(42_s32) == 42)
    Swag.require(readDynamicCase(false) == 0)
}

func inspectCaseCalls(value: const any, calls: *s32)->maybe *const s32
{
    deref calls += 1
    return (catch cast(maybe *const s32, value) orelse null)
}

func readCompleteDynamicCase(value: const any)->s32
{
    switch #complete value
    {
    case s64 as number where true:
        return cast(s32, deref number)
    case s32 as number where true:
        return deref number
    }
}

#test
{
    Swag.require(readCompleteDynamicCase(17_s32) == 17)
    Swag.require(readCompleteDynamicCase(42_s64) == 42)
}

#test
{
    var calls  = 0
    var result = 0
    let value: const any = 42_s32
    switch
    {
    case let number = inspectCaseCalls(false, ref calls) where deref number == 0:
        result = -1
    case let number = inspectCaseCalls(value, ref calls) where deref number == 42:
        result = deref number
    case let number = inspectCaseCalls(value, ref calls):
        discard number
        result = -2
    }
    Swag.require(calls == 2)
    Swag.require(result == 42)
}

#test
{
    var result = 0
    let value: const any = 42_s32
    switch value
    {
    default:
        result = 1
        fallthrough
    case s64:
        result = -1
    case s32 as number:
        result += deref number
    }
    Swag.require(result == 43)
}
