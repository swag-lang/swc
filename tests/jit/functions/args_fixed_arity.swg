#global private

struct FixedPair
{
    a: s32
    b: s32
}

enum FixedKind: u8
{
    A = 5
    B = 9
}

#test
{
    func callOne(_: s32)->s32 { return 41 }
    const V = #run callOne(1)
    #assert(V == 41)
}

#test
{
    func callManyInts(
        _: s32, _: s32, _: s32, _: s32,
        _: s32, _: s32, _: s32, _: s32,
        _: s32, _: s32, _: s32, _: s32)->s32
    {
        return 42
    }

    const V = #run callManyInts(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12)
    #assert(V == 42)
}

#test
{
    func callTwo(_: s32, _: s32)->s32 { return 42 }
    const V = #run callTwo(1, 2)
    #assert(V == 42)
}

#test
{
    func callThree(_: s32, _: s32, _: s32)->s32 { return 43 }
    const V = #run callThree(1, 2, 3)
    #assert(V == 43)
}

#test
{
    func callFour(_: s32, _: s32, _: s32, _: s32)->s32 { return 44 }
    const V = #run callFour(1, 2, 3, 4)
    #assert(V == 44)
}

#test
{
    func callFourMixed(_: s32, _: f32, _: s64, _: f64)->s32 { return 45 }
    const V = #run callFourMixed(1, 2.0_f32, 3_s64, 4.0_f64)
    #assert(V == 45)
}

#test
{
    func callBoolRune(_: bool, _: rune, _: bool, _: rune)->s32 { return 46 }
    const V = #run callBoolRune(true, 'A', false, 'Z')
    #assert(V == 46)
}

#test
{
    func callFiveInts(_: s32, _: s32, _: s32, _: s32, _: s32)->s32 { return 47 }
    const V = #run callFiveInts(1, 2, 3, 4, 5)
    #assert(V == 47)
}

#test
{
    func callEightInts(_: s32, _: s32, _: s32, _: s32, _: s32, _: s32, _: s32, _: s32)->s32 { return 48 }
    const V = #run callEightInts(1, 2, 3, 4, 5, 6, 7, 8)
    #assert(V == 48)
}

#test
{
    func callTenInts(
        _: s32, _: s32, _: s32, _: s32, _: s32,
        _: s32, _: s32, _: s32, _: s32, _: s32)->s32
    {
        return 49
    }

    const V = #run callTenInts(1, 2, 3, 4, 5, 6, 7, 8, 9, 10)
    #assert(V == 49)
}

#test
{
    func callMixedNumeric(
        _: s32, _: f32, _: s32, _: f32,
        _: s64, _: f64, _: u32, _: f32,
        _: u64, _: f64)->s32
    {
        return 43
    }

    const V = #run callMixedNumeric(1, 2.0_f32, 3, 4.0_f32, 5_s64, 6.0_f64, 7_u32, 8.0_f32, 9_u64, 10.0_f64)
    #assert(V == 43)
}

#test
{
    func callSmallInts(_: s8, _: s16, _: s32, _: s64, _: u8, _: u16, _: u32, _: u64)->s32
    {
        return 44
    }

    const V = #run callSmallInts(-1_s8, -2_s16, -3_s32, -4_s64, 5_u8, 6_u16, 7_u32, 8_u64)
    #assert(V == 44)
}

#test
{
    func callBoolRune(_: bool, _: rune, _: bool, _: rune, _: bool, _: rune)->s32
    {
        return 45
    }

    const V = #run callBoolRune(true, 'A', false, 'Z', true, '0')
    #assert(V == 45)
}

#test
{
    func tooFew(_: s32, _: s32)->s32 { return 1 }
    const V = #run tooFew(1)     // swc-expected-error {{sema_err_too_few_arguments}}
}

#test
{
    func tooMany()->s32 { return 1 }
    const V = #run tooMany(1)     // swc-expected-error {{sema_err_too_many_arguments}}
}

#test
{
    func wrongType(_: s32, _: s32, _: s32)->s32 { return 1 }
    const V = #run wrongType(1, "bad", 3)     // swc-expected-error {{sema_err_cannot_cast}}
}

#test
{
    func callAggregate(a: FixedPair, b: [3] s32, c: string)->s32
    {
        return a.a + a.b + b[0] + b[2] + cast(s32, c[1])
    }

    const V = #run callAggregate({a: 2, b: 4}, [10, 20, 30], "Az")
    #assert(V == 168)
}

#test
{
    func callPointerEnum(a: maybe *void, b: FixedKind, c: s32)->u64
    {
        return cast(u64, (a != null)) + cast(u64, cast(u8, b)) + cast(u64, c)
    }

    const V0 = #run callPointerEnum(null, FixedKind.A, 3)
    const V1 = #run callPointerEnum(cast(*void, 0x45_u64), FixedKind.B, 7)
    #assert(V0 == 8_u64)
    #assert(V1 == 17_u64)
}

#test
{
    func callKindof(a: FixedPair, b: [3] s32, c: string, d: *void, e: FixedKind)->bool
    {
        return #typeof(a) == FixedPair and
               #typeof(b[0]) == s32 and
               #typeof(c) == string and
               #typeof(d) == *void and
               #typeof(e) == FixedKind
    }

    const V = #run callKindof({a: 1, b: 2}, [3, 4, 5], "ok", cast(*void, 0x10_u64), FixedKind.B)
    #assert(V)
}
