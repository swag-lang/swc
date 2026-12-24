#global private

struct TypedVariadicPair
{
    a: s32
    b: s32
}

struct TypedVariadicPayload
{
    arr:  [3] s32
    flag: bool
    tag:  u8
}

enum TypedVariadicKind: u16
{
    A = 11
    B = 29
}

alias TypedVariadicAlias = s32

#test
{
    func variadicTyped(_: s32...)->s32 { return 78 }
    const V0 = #run variadicTyped()
    const V1 = #run variadicTyped(1, 2, 3, 4)
    #assert(V0 == 78)
    #assert(V1 == 78)
}

#test
{
    func variadicTypedWithHead(a: s32, _: s32...)->s32 { return a }
    const V0 = #run variadicTypedWithHead(79)
    const V1 = #run variadicTypedWithHead(79, 10, 20, 30)
    #assert(V0 == 79)
    #assert(V1 == 79)
}

#test
{
    func variadicTyped(values: s32...)->s32 { return values[0] + values[1] + values[2] + values[3] }
    const V0 = #run variadicTyped(1, 2, 3, 4)
    #assert(V0 == 10)
}

#test
{
    func variadicTyped(values: s64...)->s64 { return values[0] + values[1] + values[2] + values[3] }
    const V0 = #run variadicTyped(10_s64, 20_s64, 30_s64, 40_s64)
    #assert(#typeof(V0) == s64)
    #assert(V0 == 100_s64)
}

#test
{
    func variadicTypedWithHead(a: s64, values: s64...)->s64 { return a + values[0] + values[1] }
    const V0 = #run variadicTypedWithHead(100_s64, 7_s64, 8_s64)
    #assert(#typeof(V0) == s64)
    #assert(V0 == 115_s64)
}

#test
{
    func variadicTyped(values: u32...)->u32 { return values[0] + values[1] + values[2] + values[3] }
    const V0 = #run variadicTyped(1_u32, 2_u32, 3_u32, 4_u32)
    #assert(#typeof(V0) == u32)
    #assert(V0 == 10_u32)
}

#test
{
    func variadicTypedWithHead(a: u32, values: u32...)->u32 { return a + values[0] + values[1] }
    const V0 = #run variadicTypedWithHead(50_u32, 60_u32, 70_u32)
    #assert(#typeof(V0) == u32)
    #assert(V0 == 180_u32)
}

#test
{
    func variadicTyped(values: f32...)->f32 { return values[0] + values[1] + values[2] }
    const V0 = #run variadicTyped(1.5_f32, 2.0_f32, 3.25_f32)
    #assert(#typeof(V0) == f32)
    #assert(V0 == 6.75_f32)
}

#test
{
    func variadicTypedWithHead(a: f32, values: f32...)->f32 { return a + values[0] + values[1] }
    const V0 = #run variadicTypedWithHead(4.0_f32, 0.25_f32, 1.75_f32)
    #assert(#typeof(V0) == f32)
    #assert(V0 == 6.0_f32)
}

#test
{
    func variadicTyped(values: f64...)->f64 { return values[0] + values[1] + values[2] + values[3] }
    const V0 = #run variadicTyped(1.0_f64, 2.0_f64, 3.0_f64, 4.0_f64)
    #assert(#typeof(V0) == f64)
    #assert(V0 == 10.0_f64)
}

#test
{
    func variadicTypedWithHead(a: f64, values: f64...)->f64 { return a + values[0] + values[1] }
    const V0 = #run variadicTypedWithHead(10.0_f64, 0.5_f64, 1.25_f64)
    #assert(#typeof(V0) == f64)
    #assert(V0 == 11.75_f64)
}

#test
{
    func variadicTyped(values: bool...)->s32 { return cast(s32, values[0]) + cast(s32, values[1]) + cast(s32, values[2]) + cast(s32, values[3]) }
    const V0 = #run variadicTyped(true, false, true, true)
    #assert(V0 == 3)
}

#test
{
    func variadicTypedWithHead(a: bool, values: bool...)->s32 { return cast(s32, a) + cast(s32, values[0]) + cast(s32, values[1]) }
    const V0 = #run variadicTypedWithHead(false, true, true)
    #assert(V0 == 2)
}

#test
{
    func variadicTyped(values: rune...)->s32 { return cast(s32, values[0]) + cast(s32, values[1]) + cast(s32, values[2]) }
    const V0 = #run variadicTyped('A', 'B', 'C')
    #assert(V0 == 198)
}

#test
{
    func variadicTypedWithHead(a: rune, values: rune...)->s32 { return cast(s32, a) + cast(s32, values[0]) + cast(s32, values[1]) }
    const V0 = #run variadicTypedWithHead('a', 'b', 'c')
    #assert(V0 == 294)
}

#test
{
    func variadicTypedWithHead(_: rune, values: rune...)->u64 { return values.count }
    const V0 = #run variadicTypedWithHead('a', 'b', 'c')
    #assert(V0 == 2)
}

#test
{
    func variadicTyped(values: string...)->string { return values[0] }
    const V0 = #run variadicTyped("ab")
    #assert(V0 == "ab")
}

#test
{
    func variadicTyped(values: string...)->u8 { return cast #wrap(u8, (cast(u16, values[0][0]) + cast(u16, values[1][0]) + cast(u16, values[2][0]))) }
    const V0 = #run variadicTyped("ab", "cd", "ef")
    #assert(#typeof(V0) == u8)
    #assert(V0 == 41_u8)
}

#test
{
    func variadicTypedWithHead(a: string, values: string...)->u8 { return a[0] + values[0][0] + values[1][0] }
    const V0 = #run variadicTypedWithHead("Az", "By", "Cx")
    #assert(#typeof(V0) == u8)
    #assert(V0 == 198_u8)
}

#test
{
    func variadicTyped(values: TypedVariadicAlias...)->s32
    {
        return values[0] + values[1] + values[2]
    }

    const V0 = #run variadicTyped(10, 20, 30)
    #assert(V0 == 60)
}

#test
{
    func variadicTyped(values: s32...)->bool
    {
        return #typeof(values[0]) == s32 and #typeof(values[1]) == s32 and #typeof(values[2]) == s32
    }

    const V0 = #run variadicTyped(4, 5, 6)
    #assert(V0)
}

#test
{
    func variadicTypedWithHead(a: s32, values: TypedVariadicPair...)->s32
    {
        return a + values[0].a + values[0].b + values[1].a + values[1].b
    }

    const p0: TypedVariadicPair = TypedVariadicPair{a: 2, b: 3}
    const p1: TypedVariadicPair = TypedVariadicPair{a: 5, b: 7}
    const V0 = #run variadicTypedWithHead(1, p0, p1)
    #assert(V0 == 18)
}

#test
{
    func variadicTyped(values: TypedVariadicPair...)->s32
    {
        return values[0].a + values[0].b + values[1].a + values[1].b
    }

    const p0: TypedVariadicPair = TypedVariadicPair{a: 2, b: 3}
    const p1: TypedVariadicPair = TypedVariadicPair{a: 5, b: 7}
    const V0 = #run variadicTyped(p0, p1)
    #assert(V0 == 17)
}

#test
{
    func variadicTyped(values: [4] s32...)->s32
    {
        return values[0][0] + values[0][3] + values[1][1] + values[1][2]
    }

    const a0: [4] s32 = [1, 2, 3, 4]
    const a1: [4] s32 = [10, 20, 30, 40]
    const V0 = #run variadicTyped(a0, a1)
    #assert(V0 == 55)
}

#test
{
    func variadicTyped(values: TypedVariadicKind...)->u16
    {
        return cast(u16, values[0]) + cast(u16, values[1])
    }

    const V0 = #run variadicTyped(TypedVariadicKind.A, TypedVariadicKind.B)
    #assert(#typeof(V0) == u16)
    #assert(V0 == 40_u16)
}

#test
{
    func variadicTyped(values: TypedVariadicPayload...)->u64
    {
        return cast(u64, values[0].arr[1]) + cast(u64, values[0].flag) + cast(u64, values[0].tag) + cast(u64, values[1].arr[0]) + cast(u64, values[1].tag)
    }

    const v0: TypedVariadicPayload = TypedVariadicPayload{arr: [9, 8, 7], flag: true, tag: 5_u8}
    const v1: TypedVariadicPayload = TypedVariadicPayload{arr: [3, 2, 1], flag: false, tag: 4_u8}
    const V0 = #run variadicTyped(v0, v1)
    #assert(#typeof(V0) == u64)
    #assert(V0 == 21_u64)
}

#test
{
    func variadicTyped(values: maybe *void...)->bool
    {
        return values[0] == cast(*void, 0x1234_u64) and values[1] == null
    }

    const V0 = #run variadicTyped(cast(*void, 0x1234_u64), null)
    #assert(V0)
}

#test
{
    func variadicTyped(values: TypedVariadicKind...)->bool
    {
        return #typeof(values[0]) == TypedVariadicKind and #typeof(values[1]) == TypedVariadicKind
    }

    const V0 = #run variadicTyped(TypedVariadicKind.A, TypedVariadicKind.B)
    #assert(V0)
}

#test
{
    func variadicTypedStressCount(values: s32...)->s32
    {
        var acc: s32 = 0

        for v, i in values
        {
            acc += v * cast(s32, (i + 1))
        }

        return acc
    }

    const V0 = #run variadicTypedStressCount(1, 2, 3, 4, 5, 6, 7, 8, 9, 10)
    #assert(V0 == 385)
}

#test
{
    func variadicTypedStressKind(values: TypedVariadicKind...)->bool
    {
        if values.count != 6
        {
            return false
        }

        for v, i in values
        {
            if (i & 1) == 0 and v != TypedVariadicKind.A
            {
                return false
            }
            if (i & 1) == 1 and v != TypedVariadicKind.B
            {
                return false
            }
        }

        return true
    }

    const V0 = #run variadicTypedStressKind(TypedVariadicKind.A, TypedVariadicKind.B, TypedVariadicKind.A, TypedVariadicKind.B, TypedVariadicKind.A, TypedVariadicKind.B)
    #assert(V0)
}

#test
{
    func variadicTypedStressPayload(values: TypedVariadicPayload...)->u64
    {
        var acc: u64 = 0

        for v, i in values
        {
            acc += cast(u64, v.arr[0]) + cast(u64, v.arr[1]) + cast(u64, v.arr[2])
            acc += cast(u64, v.flag) + cast(u64, v.tag) + i
        }

        return acc
    }

    const p0: TypedVariadicPayload = TypedVariadicPayload{arr: [1, 2, 3], flag: true, tag: 4_u8}
    const p1: TypedVariadicPayload = TypedVariadicPayload{arr: [5, 6, 7], flag: false, tag: 8_u8}
    const p2: TypedVariadicPayload = TypedVariadicPayload{arr: [9, 10, 11], flag: true, tag: 12_u8}
    const V0 = #run variadicTypedStressPayload(p0, p1, p2)
    #assert(V0 == 83_u64)
}

#test
{
    func variadicTypedInner(values: s32...)->s32
    {
        var acc: s32 = 0
        for value in values
        {
            acc += value
        }
        return acc
    }

    func variadicTypedForward(values: s32...)->s32
    {
        return variadicTypedInner(values)
    }

    const V0 = #run variadicTypedForward(10, 20, 30)
    #assert(V0 == 60)
}

#test
{
    func variadicTypedPairInner(values: TypedVariadicPair...)->s32
    {
        return values[0].a + values[0].b + values[1].a + values[1].b
    }

    func variadicTypedPairForward(values: TypedVariadicPair...)->s32
    {
        return variadicTypedPairInner(values)
    }

    const p0: TypedVariadicPair = TypedVariadicPair{a: 2, b: 3}
    const p1: TypedVariadicPair = TypedVariadicPair{a: 5, b: 7}
    const V0 = #run variadicTypedPairForward(p0, p1)
    #assert(V0 == 17)
}
