#global private

func variadicAnyOnly(values: ...)->u64
{
    return values.count
}

func variadicAnyWithHead(a: s32, values: ...)->s32
{
    return a + cast(s32, values.count)
}

func variadicAnyS32(values: ...)->s32
{
    let p0 = cast(*s32, values[0].buffer)
    let p1 = cast(*s32, values[1].buffer)
    let p2 = cast(*s32, values[2].buffer)
    let p3 = cast(*s32, values[3].buffer)
    return deref p0 + deref p1 + deref p2 + deref p3
}

func variadicAnyF64(a: f64, values: ...)->f64
{
    let p0 = cast(*f64, values[0].buffer)
    let p1 = cast(*f64, values[1].buffer)
    return a + deref p0 + deref p1
}

func variadicAnyBool(a: bool, values: ...)->s32
{
    let p0 = cast(*bool, values[0].buffer)
    let p1 = cast(*bool, values[1].buffer)
    return cast(s32, a) + cast(s32, deref p0) + cast(s32, deref p1)
}

func variadicAnyRune(a: rune, values: ...)->s32
{
    let p0 = cast(*rune, values[0].buffer)
    let p1 = cast(*rune, values[1].buffer)
    return cast(s32, a) + cast(s32, deref p0) + cast(s32, deref p1)
}

func variadicAnyString(values: ...)->u8
{
    let s0 = assume cast(string, values[0])
    let s1 = assume cast(string, values[1])
    let s2 = assume cast(string, values[2])
    return cast #wrap(u8, (cast(u16, s0[0]) + cast(u16, s1[0]) + cast(u16, s2[0])))
}

enum VariadicStrictFlag: u32
{
    A,
    B,
    C
}

#[Swag.Strict]
alias VariadicStrictFlagAlias = VariadicStrictFlag

#[Swag.Strict]
alias VariadicStrictF32Alias  = f32

func variadicAnyStrictFlag(values: ...)->bool
{
    return Swag.kindOf(values[0]) == VariadicStrictFlagAlias and assume cast(VariadicStrictFlagAlias, values[0]) == cast(VariadicStrictFlagAlias, VariadicStrictFlag.B)
}

func variadicAnyStrictF32(values: ...)->bool
{
    return Swag.kindOf(values[0]) == VariadicStrictF32Alias and assume cast(VariadicStrictF32Alias, values[0]) == cast(VariadicStrictF32Alias, 1.5)
}

func variadicAnyWideIntArray(values: ...)->bool
{
    if values.count != 1
    {
        return false
    }
    if Swag.kindOf(values[0]) != #type [2] s64
    {
        return false
    }

    let arr = assume cast([2] s64, values[0])
    var sum = 0_s64
    for v in arr
    {
        sum += v
    }
    return sum == 5_000_000_001_s64
}

#test
{
    Swag.require(variadicAnyOnly() == 0)
    Swag.require(variadicAnyOnly(1, 2, 3, 4) == 4)
    Swag.require(variadicAnyWithHead(42) == 42)
    Swag.require(variadicAnyWithHead(42, "x", 1, false) == 45)
}

#test
{
    Swag.require(variadicAnyS32(1_s32, 2_s32, 3_s32, 4_s32) == 10)
    Swag.require(variadicAnyF64(10.0_f64, 0.5_f64, 1.25_f64) == 11.75_f64)
    Swag.require(variadicAnyBool(false, true, true) == 2)
    Swag.require(variadicAnyRune('a', 'b', 'c') == 294)
    Swag.require(variadicAnyString("ab", "cd", "ef") == 41_u8)
    Swag.require(variadicAnyStrictFlag(cast(VariadicStrictFlagAlias, VariadicStrictFlag.B)))
    Swag.require(variadicAnyStrictF32(cast(VariadicStrictF32Alias, 1.5)))
    Swag.require(variadicAnyWideIntArray([1, 5_000_000_000]))
}
