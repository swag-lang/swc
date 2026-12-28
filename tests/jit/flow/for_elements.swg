#global private

#[Swag.Strict]
alias ForeachStrictArray = [3] s32

#[Swag.Strict]
alias ForeachStrictSlice = [..] s32

struct ForeachVariadicPayload
{
    arr:  [3] s32
    flag: bool
    tag:  u8
}

enum ForeachIndexedSlot: u8
{
    Third  = 2
    First  = 0
    Second = 1
}

#test
{
    func foreachStrictArrayAlias()->s32
    {
        var raw: [3] s32 = [4, 5, 6]
        var arr: ForeachStrictArray = cast(ForeachStrictArray, raw)
        var acc: s32     = 0

        for v, i in arr
        {
            acc += v * cast(s32, (i + 1))
        }

        return acc
    }

    const V = #run foreachStrictArrayAlias()
    #assert(V == 32)
}

#test
{
    func foreachStrictSliceAlias()->s32
    {
        var arr: [3] s32 = [7, 8, 9]
        var rawSl        = cast([..] s32, arr)
        var sl:  ForeachStrictSlice = cast(ForeachStrictSlice, rawSl)
        var acc: s32     = 0

        for v, i in sl
        {
            acc += v + cast(s32, i)
        }

        return acc
    }

    const V = #run foreachStrictSliceAlias()
    #assert(V == 27)
}

#test
{
    func foreachArrayValueIndex()->s32
    {
        var arr: [5] s32 = [1, 2, 3, 4, 5]
        var acc: s32     = 0

        for v, i in arr
        {
            acc += v + cast(s32, i)
        }

        return acc
    }

    const V = #run foreachArrayValueIndex()
    #assert(V == 25)
}

#test
{
    func foreachWhereControl()->s32
    {
        var arr: [8] s32 = [1, 2, 3, 4, 5, 6, 7, 8]
        var acc: s32     = 0

        for v in arr where (v & 1) == 0
        {
            if v == 6
            {
                continue
            }
            if v == 8
            {
                break
            }
            acc += v
        }

        return acc
    }

    const V = #run foreachWhereControl()
    #assert(V == 6)
}

#test
{
    func foreachByAddressRead()->s32
    {
        var arr: [4] s32 = [1, 2, 3, 4]
        var sum: s32     = 0

        for ref v, i in arr
        {
            sum += deref v + cast(s32, i)
        }

        return sum
    }

    const V = #run foreachByAddressRead()
    #assert(V == 16)
}

#test
{
    func foreachNoAlias()->u64
    {
        var arr:   [3] s32 = [11, 22, 33]
        var count: u64     = 0

        for _ in arr
        {
            count += 1
        }

        return count
    }

    const V = #run foreachNoAlias()
    #assert(V == 3)
}

#test
{
    func foreachStringValueIndex()->u32
    {
        var text: string = "ABC"
        var acc:  u32    = 0

        for v, i in text
        {
            acc += cast(u32, v) + cast(u32, i)
        }

        return acc
    }

    const V = #run foreachStringValueIndex()
    #assert(V == 201_u32)
}

#test
{
    func foreachStringValueMask()->u32
    {
        const values: [1] string = ["1 blue"]

        for value in values
        {
            return value[0] & 15
        }

        return 0
    }

    const V = #run foreachStringValueMask()
    #assert(V == 1_u32)
}

#test
{
    func foreachSliceValueIndex()->s32
    {
        var arr: [4] s32 = [5, 6, 7, 8]
        var sl           = cast([..] s32, arr)
        var acc: s32     = 0

        for v, i in sl
        {
            acc += v + cast(s32, i)
        }

        return acc
    }

    const V = #run foreachSliceValueIndex()
    #assert(V == 32)
}

#test
{
    func foreachSliceWeighted()->s32
    {
        var arr: [4] s32 = [5, 6, 7, 8]
        var sl           = cast([..] s32, arr)
        var acc: s32     = 0
        for v, i in sl
        {
            acc += v * cast(s32, (i + 1))
        }

        return acc
    }

    const V = #run foreachSliceWeighted()
    #assert(V == 70)
}

#test
{
    func foreachUntypedVariadic(values: ...)->s32
    {
        var acc: s32 = 0

        for v, i in values
        {
            let p = cast(*s32, v.buffer)
            acc += deref p + cast(s32, i)
        }

        return acc
    }

    const V = #run foreachUntypedVariadic(3_s32, 4_s32, 5_s32)
    #assert(V == 15)
}

#test
{
    func foreachTypedVariadic(values: s32...)->s32
    {
        var acc: s32 = 0

        for v, i in values
        {
            acc += v * cast(s32, (i + 1))
        }

        return acc
    }

    const V = #run foreachTypedVariadic(2, 3, 4)
    #assert(V == 20)
}

#test
{
    func foreachTypedVariadicPayload(values: ForeachVariadicPayload...)->u64
    {
        var acc: u64 = 0

        for v, i in values
        {
            acc += cast(u64, v.arr[0]) + cast(u64, v.arr[2]) + cast(u64, v.flag) + cast(u64, v.tag) + i
        }

        return acc
    }

    const p0: ForeachVariadicPayload = ForeachVariadicPayload{arr: [7, 8, 9], flag: true, tag: 2_u8}
    const p1: ForeachVariadicPayload = ForeachVariadicPayload{arr: [1, 2, 3], flag: false, tag: 4_u8}
    const V = #run foreachTypedVariadicPayload(p0, p1)
    #assert(V == 28_u64)
}

#test
{
    func foreachNestedWithWhere(values: s32...)->s32
    {
        var acc: s32 = 0

        for v, i in values where (v & 1) == 1
        {
            for w, j in values
            {
                if j == i
                {
                    continue
                }
                acc += v + w + cast(s32, i) + cast(s32, j)
            }
        }

        return acc
    }

    const V = #run foreachNestedWithWhere(1, 2, 3, 4, 5)
    #assert(V == 120)
}

#test
{
    func foreachUntypedMixed(values: ...)->s32
    {
        var acc: s32 = 0

        for v, i in values
        {
            if Swag.kindOf(v) == s32
            {
                let p = cast(*s32, v.buffer)
                acc += deref p * cast(s32, (i + 1))
                continue
            }

            if Swag.kindOf(v) == bool
            {
                let p = cast(*bool, v.buffer)
                acc += cast(s32, deref p) * 10
                continue
            }

            if Swag.kindOf(v) == rune
            {
                let p = cast(*rune, v.buffer)
                acc += cast(s32, deref p)
            }
        }

        return acc
    }

    const V = #run foreachUntypedMixed(2_s32, true, cast(rune, 'A'), 4_s32, false)
    #assert(V == 93)
}

#test
{
    func foreachTypedLarge(values: s32...)->s32
    {
        var acc: s32 = 0

        for v, i in values
        {
            if (i & 1) == 0
            {
                acc += v * cast(s32, (i + 1))
            }
            else
            {
                acc -= v * cast(s32, (i + 1))
            }
        }

        return acc
    }

    const V = #run foreachTypedLarge(10, 9, 8, 7, 6, 5, 4, 3, 2, 1)
    #assert(V == 0)
}

#test
{
    func foreachIndexOnly()->u64
    {
        let values = [10, 20, 30]
        var signature: u64

        for _, index in values
        {
            #assert(#typeof(index) == u64)
            signature = signature * 10 + index
        }

        return signature
    }

    const V = #run foreachIndexOnly()
    #assert(V == 12)
}

#test
{
    func foreachEnumIndexedArray()->s32
    {
        let values:  [ForeachIndexedSlot] s32 = [10, 20, 30]
        var byIndex: s32
        var byValue: s32

        for _, slot in values
        {
            #assert(#typeof(slot) == ForeachIndexedSlot)
            byIndex = byIndex * 100 + values[slot]
        }

        for value, slot in values
        {
            #assert(#typeof(value) == s32)
            #assert(#typeof(slot) == ForeachIndexedSlot)
            Swag.assert(value == values[slot])
            byValue += value
        }

        return byIndex + byValue
    }

    const V = #run foreachEnumIndexedArray()
    #assert(V == 102090)
}
