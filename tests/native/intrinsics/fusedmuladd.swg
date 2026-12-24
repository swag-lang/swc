// The product is exact and the sum rounds once, folded, called, and in every lane of a vector.
#global private

#[Swag.NoInline]
func fused64(a, b, c: f64)->f64 => Swag.fusedMulAdd(a, b, c)

#[Swag.NoInline]
func fused32(a, b, c: f32)->f32 => Swag.fusedMulAdd(a, b, c)

#test
{
    // (1 + 2^-27) * (1 - 2^-27) is 1 - 2^-54, which rounds to 1.
    const A      = 1.000000007450580596923828125_f64
    const B      = 0.999999992549419403076171875_f64
    const Folded = Swag.fusedMulAdd(A, B, -1.0_f64)
    #assert(Folded == -5.551115123125783e-17)

    var a = A
    Swag.require(fused64(a, B, -1.0) == Folded)
    Swag.require(Swag.mulAdd(a, B, -1.0) == 0)
}

#test
{
    // The same with 2^-13 and 'f32'.
    const A      = 1.0001220703125_f32
    const B      = 0.9998779296875_f32
    const Folded = Swag.fusedMulAdd(A, B, -1.0_f32)
    #assert(Folded == -1.490116119384765625e-8)

    var a = A
    Swag.require(fused32(a, B, -1.0) == Folded)
    Swag.require(Swag.mulAdd(a, B, -1.0) == 0)
}

#test
{
    let a4 = cast(#simd [4] f32, Swag.vecSplat(1.0001220703125_f32))
    let b4 = cast(#simd [4] f32, Swag.vecSplat(0.9998779296875_f32))
    let c4 = cast(#simd [4] f32, Swag.vecSplat(-1.0_f32))
    let r4 = Swag.fusedMulAdd(a4, b4, c4)
    for i in 4
    {
        Swag.require(r4[i] == -1.490116119384765625e-8)
    }

    let a2 = cast(#simd [4] f64, Swag.vecSplatWide(1.000000007450580596923828125_f64))
    let b2 = cast(#simd [4] f64, Swag.vecSplatWide(0.999999992549419403076171875_f64))
    let c2 = cast(#simd [4] f64, Swag.vecSplatWide(-1.0_f64))
    let r2 = Swag.fusedMulAdd(a2, b2, c2)
    for i in 4
    {
        Swag.require(r2[i] == -5.551115123125783e-17)
    }
}
