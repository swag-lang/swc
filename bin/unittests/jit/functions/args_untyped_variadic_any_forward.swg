#global private

#[Swag.Strict]
alias VariadicStrictAny = any

struct VariadicAnyBox
{
    value: s32
}

struct VariadicAnyPair
{
    left:  u64
    right: u64
}

func anyIsS32(value: any)->bool
{
    return Swag.kindOf(value) == s32 and assume cast(s32, value) == 42
}

func anyIsBool(value: any)->bool
{
    return Swag.kindOf(value) == bool and assume cast(bool, value)
}

func anyIsString(value: any)->bool
{
    return Swag.kindOf(value) == string and assume cast(string, value) == "variadic-any"
}

func anyIsBox(value: any)->bool
{
    if Swag.kindOf(value) != VariadicAnyBox
    {
        return false
    }

    let box = assume cast(VariadicAnyBox, value)
    return box.value == 314
}

func anyIsPair(value: any)->bool
{
    if Swag.kindOf(value) != VariadicAnyPair
    {
        return false
    }

    let pair = assume cast(VariadicAnyPair, value)
    return pair.left == 0x1122334455667788_u64 and pair.right == 0x99AABBCCDDEEFF00_u64
}

func anyDataS32(value: any)->s32
{
    let ptr = cast(*s32, value.buffer)
    return deref ptr
}

func relayAny(value: any)->any
{
    return value
}

func variadicFirstAnyIsS32(values: ...)->bool
{
    return anyIsS32(values[0])
}

func variadicSecondAnyIsString(values: ...)->bool
{
    return anyIsString(values[1])
}

func variadicFirstAnyIsBox(values: ...)->bool
{
    return anyIsBox(values[0])
}

func variadicFirstAnyDataS32(values: ...)->s32
{
    return anyDataS32(values[0])
}

#test
{
    func variadicIndexedAnyToAny(values: ...)->bool
    {
        return anyIsS32(values[0]) and
               anyIsBool(values[1]) and
               anyIsString(values[2]) and
               anyIsBox(values[3]) and
               anyIsPair(values[4])
    }

    const box:  VariadicAnyBox  = VariadicAnyBox{value: 314}
    const pair: VariadicAnyPair = VariadicAnyPair{left: 0x1122334455667788_u64, right: 0x99AABBCCDDEEFF00_u64}
    const ok = #run variadicIndexedAnyToAny(42_s32, true, "variadic-any", box, pair)
    #assert(ok)
}

#test
{
    func variadicIndexedAnyRelay(values: ...)->bool
    {
        let v0 = relayAny(values[0])
        let v1 = relayAny(values[1])
        let v2 = relayAny(values[2])
        return Swag.kindOf(v0) == s32 and
               assume cast(s32, v0) == 42 and
               Swag.kindOf(v1) == string and
               assume cast(string, v1) == "relay" and
               Swag.kindOf(v2) == VariadicAnyBox and
               assume cast(VariadicAnyBox, v2).value == 314
    }

    const box: VariadicAnyBox = VariadicAnyBox{value: 314}
    const ok = #run variadicIndexedAnyRelay(42_s32, "relay", box)
    #assert(ok)
}

#test
{
    func variadicIndexedAnyData(value: any)->s32
    {
        return anyDataS32(value)
    }

    func variadicIndexedAnyDataForward(values: ...)->s32
    {
        return variadicIndexedAnyData(values[0])
    }

    const value = #run variadicIndexedAnyDataForward(1234_s32)
    #assert(value == 1234)
}

#test
{
    func variadicDynamicIndexedAnyToAny(values: ...)->bool
    {
        var index: u64 = 0
        if not anyIsS32(values[index])
        {
            return false
        }

        index += 1
        if not anyIsString(values[index])
        {
            return false
        }

        index += 1
        if not anyIsBox(values[index])
        {
            return false
        }

        return true
    }

    const box: VariadicAnyBox = VariadicAnyBox{value: 314}
    const ok = #run variadicDynamicIndexedAnyToAny(42_s32, "variadic-any", box)
    #assert(ok)
}

#test
{
    func variadicForeachAnyToAny(values: ...)->bool
    {
        for value, index in values
        {
            if index == 0 and not anyIsS32(value)
            {
                return false
            }
            if index == 1 and not anyIsString(value)
            {
                return false
            }
            if index == 2 and not anyIsBox(value)
            {
                return false
            }
        }

        return values.count == 3
    }

    const box: VariadicAnyBox = VariadicAnyBox{value: 314}
    const ok = #run variadicForeachAnyToAny(42_s32, "variadic-any", box)
    #assert(ok)
}

#test
{
    func boxedAnyThroughVariadic()->bool
    {
        var boxed: any = 42_s32
        return anyIsS32(boxed) and variadicFirstAnyIsS32(boxed)
    }

    const ok = #run boxedAnyThroughVariadic()
    #assert(ok)
}

#test
{
    func boxedAnyDataThroughVariadic()->s32
    {
        var value: s32 = 1234
        let boxed: any = Swag.makeAny(ref value, s32)
        return variadicFirstAnyDataS32(boxed)
    }

    const value = #run boxedAnyDataThroughVariadic()
    #assert(value == 1234)
}

#test
{
    func boxedAnyInSecondVariadicSlot()->bool
    {
        var boxed: any = "variadic-any"
        return anyIsString(boxed) and variadicSecondAnyIsString(42_s32, boxed)
    }

    const ok = #run boxedAnyInSecondVariadicSlot()
    #assert(ok)
}

#test
{
    func boxedAnyRelayThroughVariadic()->bool
    {
        var boxed: any = 42_s32
        let relayed    = relayAny(boxed)
        return anyIsS32(relayed) and variadicFirstAnyIsS32(relayed)
    }

    const ok = #run boxedAnyRelayThroughVariadic()
    #assert(ok)
}

#test
{
    func boxedAnyStructThroughVariadic()->bool
    {
        var box:   VariadicAnyBox = VariadicAnyBox{value: 314}
        var boxed: any = box
        return anyIsBox(boxed) and variadicFirstAnyIsBox(boxed)
    }

    const ok = #run boxedAnyStructThroughVariadic()
    #assert(ok)
}

#test
{
    func variadicForeachSeesBoxedAny(values: ...)->bool
    {
        for value, index in values
        {
            if index == 0
            {
                return anyIsS32(value)
            }
        }

        return false
    }

    func boxedAnyForeachThroughVariadic()->bool
    {
        var boxed: any = 42_s32
        return variadicForeachSeesBoxedAny(boxed)
    }

    const ok = #run boxedAnyForeachThroughVariadic()
    #assert(ok)
}

#test
{
    func strictAnyCastThroughVariadic()->bool
    {
        let boxed = cast(VariadicStrictAny, 42_s32)
        return variadicFirstAnyIsS32(boxed)
    }

    const ok = #run strictAnyCastThroughVariadic()
    #assert(ok)
}

#test
{
    func strictAnyViewThroughVariadic()->bool
    {
        var raw: any = 42_s32
        let boxed    = deref cast(*const VariadicStrictAny, (ref raw))
        return variadicFirstAnyIsS32(boxed)
    }

    const ok = #run strictAnyViewThroughVariadic()
    #assert(ok)
}

#test
{
    func strictAnySecondSlotThroughVariadic()->bool
    {
        let boxed = cast(VariadicStrictAny, "variadic-any")
        return variadicSecondAnyIsString(42_s32, boxed)
    }

    const ok = #run strictAnySecondSlotThroughVariadic()
    #assert(ok)
}

#test
{
    func strictAnyDataThroughVariadic()->s32
    {
        var value: s32 = 1234
        var raw:   any = Swag.makeAny(ref value, s32)
        let boxed      = deref cast(*const VariadicStrictAny, (ref raw))
        return variadicFirstAnyDataS32(boxed)
    }

    const value = #run strictAnyDataThroughVariadic()
    #assert(value == 1234)
}
