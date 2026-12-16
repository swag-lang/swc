using Swag, Core

// What the Swag compiler does to floating-point expressions on this host, pinned by tests.
//
// Findings (Linux x86-64, `swc` of this repository):
//
// - Release program configuration: `a * b + c`, `c - a * b` and the two-statement form
//   `t = a * b; t + c` are contracted into one fused multiply-add instruction, so the product is
//   not rounded before the sum (the release preset enables 'math.fma'). The module cannot opt
//   out: `-bc release` re-applies the preset over a module's own build configuration.
// - Devmode program configuration: the same expressions are evaluated with two roundings.
// - `Swag.mulAdd(a, b, c)` always rounds the product first, in both configurations, even when
//   its operands are products themselves: it is the only spelling that is the same everywhere.
//   Every product that feeds a sum in SoftGpu.Det goes through it, and so must every other
//   SoftGpu layer that needs the same bits on every host.
// - Additions, subtractions and multiplications are evaluated in the written order: nothing
//   is reassociated, in either configuration.
// - The release preset also assumes that no value is NaN or infinite, so a float comparison such as
//   `x != x` may be folded away. SoftGpu.Det classifies NaN and infinity on the bit pattern only.
//
// The tests below fail if any of those statements stops being true.

#[Swag.NoInline]
func plainMulAdd32(a, b, c: f32)->f32 => a * b + c

#[Swag.NoInline]
func plainMulAdd64(a, b, c: f64)->f64 => a * b + c

#[Swag.NoInline]
func plainMulSub64(a, b, c: f64)->f64 => c - a * b

#[Swag.NoInline]
func splitMulAdd64(a, b, c: f64)->f64
{
    let product = a * b
    return product + c
}

#[Swag.NoInline]
func guardedMulAdd32(a, b, c: f32)->f32 => Swag.mulAdd(a, b, c)

#[Swag.NoInline]
func guardedMulAdd64(a, b, c: f64)->f64 => Swag.mulAdd(a, b, c)

#[Swag.NoInline]
func madFeedingProduct64(x, y, p, q: f64)->f64 => Det.mad(x, y, p * q)

#[Swag.NoInline]
func leftSum(a, b, c: f32)->f32 => a + b + c

#[Swag.NoInline]
func rightSum(a, b, c: f32)->f32 => a + (b + c)

#[Swag.NoInline]
func leftProduct(a, b, c: f32)->f32 => a * b * c

#[Swag.NoInline]
func rightProduct(a, b, c: f32)->f32 => a * (b * c)

#[Swag.NoInline]
func divideTwice(a, b, c: f32)->f32 => a / b / c

#[Swag.NoInline]
func divideByProduct(a, b, c: f32)->f32 => a / (b * c)

#[Swag.NoInline]
func literalBits(index: u32)->u64
{
    switch index
    {
    case 0:  return Det.bitsOf(0.6931471805599453_f64)
    case 1:  return Det.bitsOf(1.5707963267341256_f64)
    case 2:  return Det.bitsOf(0.6366197723675814_f64)
    case 3:  return Det.bitsOf(2.0222662487959506e-21_f64)
    case 4:  return Det.bitsOf(1.1470745597729725e-11_f64)
    default: return Det.bitsOf(0.1_f64)
    }
}

// The product of `a` with itself loses its last bit when rounded: 1 + 2^-11 + 2^-24 becomes 1 + 2^-11.
#[Swag.NoInline]
func fusionProbe32()->f32 => 1.000244140625

#[Swag.NoInline]
func fusionProbe64()->f64 => 1.0 + 1.0 / 134217728.0

// Writing the product's rounding explicitly must give 0 whatever the optimizer does.
#test
{
    let a = fusionProbe32()
    let c = -(a * a)
    Swag.require(guardedMulAdd32(a, a, -1.00048828125) == 0)
    Swag.require(c != 0)

    let a64 = fusionProbe64()
    let c64 = -(1.0 + 1.0 / 67108864.0)
    Swag.require(guardedMulAdd64(a64, a64, c64) == 0)
    Swag.require(Det.mad(a64, a64, c64) == 0)
    Swag.require(madFeedingProduct64(-1.0, -c64, a64, a64) == 0)
}

// A plain `a * b + c` may be fused or not, but it must be one of the two exact answers.
#test
{
    let a       = fusionProbe64()
    let c       = -(1.0 + 1.0 / 67108864.0)
    let unfused = 0.0
    let fused   = 1.0 / 18014398509481984.0     // 2^-54: the exact residual of a * a + c
    let plain   = plainMulAdd64(a, a, c)
    Swag.require(plain == unfused or plain == fused)
    Swag.require(splitMulAdd64(a, a, c) == plain)

    let subtracted = plainMulSub64(a, a, -c)
    Swag.require(subtracted == unfused or subtracted == -fused)

    let a32     = fusionProbe32()
    let plain32 = plainMulAdd32(a32, a32, -1.00048828125)
    Swag.require(plain32 == 0 or plain32 == 1.0 / 16777216.0)
}

// The exact fused operation is available explicitly and does not depend on the configuration.
#test
{
    let a = fusionProbe32()
    Swag.require(Det.fma(a, a, -1.00048828125) == 1.0 / 16777216.0)
}

// Operations run in the written order.
#test
{
    Swag.require(leftSum(100000000.0, -100000000.0, 1.0) == 1.0)
    Swag.require(rightSum(100000000.0, -100000000.0, 1.0) == 0.0)

    let a = Det.f32FromBits(0x3FEC0FC3)
    let b = Det.f32FromBits(0x3FB23A51)
    let c = Det.f32FromBits(0x3FBF1B61)
    Swag.require(Det.bitsOf(leftProduct(a, b, c)) == 0x40755F90)
    Swag.require(Det.bitsOf(rightProduct(a, b, c)) == 0x40755F8F)

    // A division is not turned into a multiplication by a reciprocal, nor merged with the next one.
    let x = Det.f32FromBits(0x3FEF6453)
    let y = Det.f32FromBits(0x3FA4B66D)
    let z = Det.f32FromBits(0x3FCD33F5)
    Swag.require(Det.bitsOf(divideTwice(x, y, z)) == 0x3F681603)
    Swag.require(Det.bitsOf(divideByProduct(x, y, z)) == 0x3F681604)
}

// Literals are parsed correctly rounded, so the constants of SoftGpu.Det are the same on every host.
#test
{
    Swag.require(literalBits(0) == 0x3FE62E42FEFA39EF)
    Swag.require(literalBits(1) == 0x3FF921FB54400000)
    Swag.require(literalBits(2) == 0x3FE45F306DC9C883)
    Swag.require(literalBits(3) == 0x3BA3198A2E037073)
    Swag.require(literalBits(4) == 0x3DA93974A8C07C9D)
    Swag.require(literalBits(5) == 0x3FB999999999999A)
}

// NaN and infinity are classified on the bits, whatever the optimizer assumes about comparisons.
#test
{
    Swag.require(Det.isNaN(Det.nan()))
    Swag.require(not Det.isNaN(1.0))
    Swag.require(Det.isInf(Det.inf(true)))
    Swag.require(Det.bitsOf(Det.sin(Det.nan())) == Det.NanBits)
    Swag.require(Det.bitsOf(Det.exp(Det.inf(false))) == Det.InfBits)
}
