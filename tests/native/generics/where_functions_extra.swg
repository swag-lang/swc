#global private

alias Real32 = f32

struct Pair!{A, B}
{
    first:  A
    second: B
}

func kind!{T}(value: T)->u8
    where T == f32 or T == f64
{
    return 1
}

func kind!{T}(value: T)->u8
    where T == s32 or T == s64
{
    return 2
}

func onlyFloat!{T}(value: T)->T
    where T == f32 or T == f64
{
    return value
}

func onlyIntegersBlock!{T}(value: T)->T
    where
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
    where N > 0
    where T == s32 or T == s64
{
    return values[0]
}

func mustBePositive!{N: s32}()->s32
    where N > 0
{
    return N
}

func defaultFloatValue!{T = Real32}()->T
    where T == f32 or T == f64
{
    return cast(T, 2)
}

func sameTypePair!{T, U = T}(left: T, right: U)->U
    where T == U
{
    return right
}

func sameTypeBlock!{T, U = T}(left: T, right: U)->bool
    where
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
    where T == U
    where T == f32 or T == f64
{
    return left + (right - left) * ratio
}

func secondIfLeftIsSigned!{T, U}(pair: Pair!{T, U})->U
    where T == s32 or T == s64
{
    return pair.second
}

func fixedTail!{T, N: s32 = 4}(values: [N] T)->T
    where N >= 2
{
    return values[N - 1]
}

struct Wrapper!{T}
{
    value: T
}

impl Wrapper
{
    func pairValue!{U}(const me, other: U)->U
        where T == f32 and U == s32
    {
        return other
    }

    func mirrorType!{U = T}(const me, other: U)->U
        where T == U
    {
        return other
    }

    func copyIfFloat(const me)->T
        where T == f32 or T == f64
    {
        return me.value
    }
}

struct Window!{T, Count: s32}
{
    values: [Count] T
}

struct InterpolationWindow!{T, Count: s32}
    where Count >= 3
    where T == f32 or T == f64
{
    values: [Count] T
}

impl Window
{
    func at!{Index: s32}(const me)->T
        where Index >= 0
        where Index < Count
    {
        return me.values[Index]
    }

    func sameSample!{U = T}(const me, other: U)->U
        where Count > 0
        where T == U
    {
        return other
    }

    func firstIfFloat(const me)->T
        where Count >= 2
        where T == f32 or T == f64
    {
        return me.values[0]
    }
}

impl InterpolationWindow
{
    func midpoint(const me)->T
        where Count >= 3
    {
        return interpolateWithWhere!{T}(me.values[0], me.values[Count - 1], cast(T, 0.5))
    }
}

#test
{
    let values: [3] s32 = [5, 6, 7]
    let fixed:  [4] u8  = [1_u8, 2, 3, 4]

    Swag.require(kind(1.0_f32) == 1)
    Swag.require(kind(1_s64) == 2)
    Swag.require(onlyFloat(1.0_f64) == 1.0_f64)
    Swag.require(onlyIntegersBlock(12_s32) == 12)
    Swag.require(head(values) == 5)
    Swag.require(mustBePositive!{3}() == 3)
    Swag.require(defaultFloatValue() == 2.0_f32)
    Swag.require(defaultFloatValue!{f64}() == 2.0_f64)
    Swag.require(fixedTail(fixed) == 4_u8)
}

#test
{
    let signedPair: Pair!{s32, string} = {first: 7, second: "ok"}
    let floatBox:   Wrapper!{f32}      = {value: 1.5}

    Swag.require(sameTypePair(1_s32, 2_s32) == 2)
    Swag.require(sameTypePair!{f64}(1.0_f64, 2.0_f64) == 2.0_f64)
    Swag.require(sameTypeBlock(1.5_f32, 2.5_f32))
    Swag.require(interpolateWithWhere(10.0_f32, 20.0_f32, 0.25_f32) == 12.5_f32)
    Swag.require(secondIfLeftIsSigned(signedPair) == "ok")
    Swag.require(floatBox.pairValue!{s32}(99) == 99)
    Swag.require(floatBox.mirrorType(2.5_f32) == 2.5_f32)
    Swag.require(floatBox.copyIfFloat() == 1.5_f32)
}

#test
{
    let floatWindow:  Window!{f32, 3} = {values: [10.0_f32, 20.0, 30.0]}
    let intWindow:    Window!{s32, 3} = {values: [1, 2, 3]}
    let interpolated: InterpolationWindow!{f64, 3} = {values: [10.0_f64, 20.0, 30.0]}

    Swag.require(floatWindow.at!{1}() == 20.0_f32)
    Swag.require(intWindow.at!{2}() == 3)
    Swag.require(floatWindow.sameSample(77.0_f32) == 77.0_f32)
    Swag.require(intWindow.sameSample(9_s32) == 9)
    Swag.require(floatWindow.firstIfFloat() == 10.0_f32)
    Swag.require(interpolated.midpoint() == 20.0_f64)
}
