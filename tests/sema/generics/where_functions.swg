#global private

var runtimeFlag: bool
alias Real32 = f32

struct Pair!{A, B}
{
    first:  A
    second: B
}

func kind!{T}(value: T)->u8
    when T == f32 or T == f64
{
    return 1
}

func kind!{T}(value: T)->u8
    when T == s32 or T == s64
{
    return 2
}

func onlyFloat!{T}(value: T)->T
    when T == f32 or T == f64
{
    return value
}

func onlyIntegersBlock!{T}(value: T)->T
    when
    {
        if T == s32 or T == s64
        {
            return true
        }
        return false
    }
{
    return value
}

func head!{T, N: s32}(values: [N] T)->T
    when N > 0
    when T == s32 or T == s64
{
    return values[0]
}

func mustBePositive!{N: s32}()->s32
    when N > 0
{
    return N
}

func defaultFloatValue!{T = Real32}()->T
    when T == f32 or T == f64
{
    return cast(T, 2)
}

func sameTypePair!{T, U = T}(left: T, right: U)->U
    when T == U
{
    return right
}

func sameTypeBlock!{T, U = T}(left: T, right: U)->bool
    when
    {
        if T == U
        {
            return true
        }
        return false
    }
{
    return true
}

func interpolateWithWhere!{T, U = T}(left: T, right: U, ratio: T)->T
    when T == U
    when T == f32 or T == f64
{
    return left + (right - left) * ratio
}

func secondIfLeftIsSigned!{T, U}(pair: Pair!{T, U})->U
    when T == s32 or T == s64
{
    return pair.second
}

func fixedTail!{T, N: s32 = 4}(values: [N] T)->T
    when N >= 2
{
    return values[N - 1]
}

func badTypeExpr!{T}(value: T)->T
    when 1
{
    return value
}

func badTypeBlock!{T}(value: T)->T
    when
    {
        return 1
    }
{
    return value
}

func badConstExpr!{T}(value: T)->T
    when runtimeFlag
{
    return value
}

struct Wrapper!{T}
{
    value: T
}

impl Wrapper
{
    mtd const pairValue!{U}(other: U)->U
        when T == f32 and U == s32
    {
        return other
    }

    mtd const repeatValue!{U, Count: s32}(other: U)->U
        when
        {
            if T == f32 and U == s32 and Count > 0
            {
                return true
            }
            return false
        }
    {
        return other
    }

    mtd const mirrorType!{U = T}(other: U)->U
        when T == U
    {
        return other
    }

    mtd const copyIfFloat()->T
        when T == f32 or T == f64
    {
        return me.value
    }
}

struct Window!{T, Count: s32}
{
    values: [Count] T
}

struct InterpolationWindow!{T, Count: s32}
    when Count >= 3
    when T == f32 or T == f64
{
    values: [Count] T
}

impl Window
{
    mtd const at!{Index: s32}()->T
        when Index >= 0
        when Index < Count
    {
        return me.values[Index]
    }

    mtd const sameSample!{U = T}(other: U)->U
        when Count > 0
        when T == U
    {
        return other
    }

    mtd const firstIfFloat()->T
        when Count >= 2
        when T == f32 or T == f64
    {
        return me.values[0]
    }
}

impl InterpolationWindow
{
    mtd const midpoint()->T
        when Count >= 3
    {
        return interpolateWithWhere!{T}(me.values[0], me.values[Count - 1], cast(T, 0.5))
    }
}

func semaTest001()
{
    Swag.assert(kind(1.0_f32) == 1)
    Swag.assert(kind(1_s64) == 2)
    Swag.assert(onlyFloat(1.0_f64) == 1.0_f64)
    Swag.assert(onlyIntegersBlock(12_s32) == 12)

    let values: [3] s32 = [5, 6, 7]
    let fixed:  [4] u8  = [1_u8, 2, 3, 4]
    Swag.assert(head(values) == 5)
    Swag.assert(mustBePositive!{3}() == 3)
    Swag.assert(defaultFloatValue() == 2.0_f32)
    Swag.assert(defaultFloatValue!{f64}() == 2.0_f64)
    Swag.assert(fixedTail(fixed) == 4_u8)

    Swag.assert(sameTypePair(1_s32, 2_s32) == 2)
    Swag.assert(sameTypePair!{f64}(1.0_f64, 2.0_f64) == 2.0_f64)
    Swag.assert(sameTypeBlock(1.5_f32, 2.5_f32))

    let signedPair: Pair!{s32, string} = {first: 7, second: "ok"}
    Swag.assert(secondIfLeftIsSigned(signedPair) == "ok")

    let floatBox: Wrapper!{f32} = {value: 1.5}
    Swag.assert(floatBox.pairValue!{s32}(99) == 99)
    Swag.assert(floatBox.repeatValue!{s32, 2}(123) == 123)
    Swag.assert(floatBox.mirrorType(2.5_f32) == 2.5_f32)
    Swag.assert(floatBox.copyIfFloat() == 1.5_f32)

    let floatWindow:  Window!{f32, 3} = {values: [10.0_f32, 20.0, 30.0]}
    let intWindow:    Window!{s32, 3} = {values: [1, 2, 3]}
    let interpolated: InterpolationWindow!{f64, 3} = {values: [10.0_f64, 20.0, 30.0]}
    Swag.assert(floatWindow.at!{1}() == 20.0_f32)
    Swag.assert(intWindow.at!{2}() == 3)
    Swag.assert(floatWindow.sameSample(77.0_f32) == 77.0_f32)
    Swag.assert(intWindow.sameSample(9_s32) == 9)
    Swag.assert(floatWindow.firstIfFloat() == 10.0_f32)
    Swag.assert(interpolated.midpoint() == 20.0_f64)
}
