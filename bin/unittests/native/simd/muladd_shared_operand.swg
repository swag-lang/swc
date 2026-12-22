#global private

alias F32x4 = #simd [4] f32

func mulAdd(x, y, z: F32x4)->F32x4 => Swag.mulAdd(x, y, z)
func mulAdd(x, y, z: f64)->f64     => Swag.mulAdd(x, y, z)
func splat(value: f32)->F32x4      => Swag.vecSplat(value)

// One value takes every operand of a multiply-add and stays live after it.
#test
{
    let x = cast(F32x4, [1_f32, 4, 9, 16])
    let s = Swag.sqrt(x)
    Swag.require(s[0] == 1 and s[3] == 4)
    Swag.require(Swag.floor(splat(1.5_f32))[0] == 1)
    Swag.require(mulAdd(x, x, x)[1] == 20)

    let y = x * x
    Swag.require(mulAdd(y, x, x)[2] == 738)
    Swag.require(mulAdd(x, x, y)[3] == 512)
}

#test
{
    var a = 3_f64
    let b = Swag.sqrt(a * 27)
    Swag.require(mulAdd(b, b, b) == 90)
    a = b + 1
    Swag.require(mulAdd(a, b, b) == 99 and mulAdd(a, a, a) == 110)
}
