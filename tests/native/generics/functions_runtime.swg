#global private

func constSquare!{N: s32}()->s32      => N * N
func constSum!{N: s32, M: s32}()->s32 => N + M
func constDefaults!{N: s32 = 5, M: s32 = 10}()->s32 => N + M

func fillArray!{T, N: s32}(value: T)->[N] T
{
    var result: [N] T
    for var i = 0; i < N; i += 1
    {
        result[i] = value
    }
    return result
}

func sumN!{T, N: s32}(values: [N] T)->T
{
    var total: T = 0
    for var i = 0; i < N; i += 1
    {
        total += values[i]
    }
    return total
}

func toS32!{T}(value: T)->s32         => cast(s32, value)
func castAndDouble!{T}(value: T)->s32 => toS32(value) * 2

#test
{
    Swag.require(constSquare!{4}() == 16)
    Swag.require(constSquare!{0}() == 0)
    Swag.require(constSquare!{7}() == 49)

    Swag.require(constSum!{3, 4}() == 7)
    Swag.require(constSum!{0, 0}() == 0)
    Swag.require(constSum!{100, -50}() == 50)

    Swag.require(constDefaults() == 15)
    Swag.require(constDefaults!{1}() == 11)
    Swag.require(constDefaults!{1, 2}() == 3)
}

#test
{
    let arr = fillArray!{s32, 3}(7)
    Swag.require(arr[0] == 7)
    Swag.require(arr[1] == 7)
    Swag.require(arr[2] == 7)

    let barr = fillArray!{bool, 2}(true)
    Swag.require(barr[0] == true)
    Swag.require(barr[1] == true)

    let uarr = fillArray!{u16, 4}(9_u16)
    Swag.require(uarr[0] == 9_u16)
    Swag.require(uarr[3] == 9_u16)
}

#test
{
    let a: [3] s32 = [10, 20, 30]
    Swag.require(sumN(a) == 60)

    let b: [4] f64 = [1.0, 2.0, 3.0, 4.0]
    Swag.require(sumN(b) == 10.0)

    let c: [2] u16 = [100_u16, 200]
    Swag.require(sumN(c) == 300_u16)

    let d: [3] s64 = [1_s64, 2, 3]
    Swag.require(sumN(d) == 6_s64)
}

#test
{
    Swag.require(toS32(3.7) == 3)
    Swag.require(toS32(true) == 1)
    Swag.require(castAndDouble(2.5) == 4)
    Swag.require(castAndDouble(false) == 0)
    Swag.require(castAndDouble(5) == 10)
}
