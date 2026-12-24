// Zeros, infinities, NaN and the ends of the ranges: what the C standard asks of these functions. The arguments
// depend on a variable, so the calls run instead of being folded.
#global private
#global #[Swag.Safety(.Math, false), Swag.StrictFloat]

const Inf64 = 0x7FF0_0000_0000_0000_u64
const Neg64 = 0x8000_0000_0000_0000_u64

var noBits = 0_u64

func make(bits: u64)->f64 => cast #bit (f64, bits | noBits)

func inf()->f64  => make(Inf64)
func nan()->f64  => make(0x7FF8_0000_0000_0000)
func zero()->f64 => make(0)

func same(a, b: f64)->bool => cast #bit (u64, a) == cast #bit (u64, b)
func same(a, b: f32)->bool => cast #bit (u32, a) == cast #bit (u32, b)
func isNan(a: f64)->bool   => (cast #bit (u64, a) & ~Neg64) > Inf64
func isNan(a: f32)->bool   => (cast #bit (u32, a) & 0x7FFF_FFFF) > 0x7F80_0000

// Every odd function returns its zero and its smallest arguments unchanged, and its NaN.
#test
{
    let magnitudes: [5] u64 = [0, 1, 0x000F_FFFF_FFFF_FFFF, 0x0010_0000_0000_0000, 0x3E30_0000_0000_0000]
    for bits in magnitudes
    {
        let signs: [2] u64 = [0, Neg64]
        for sign in signs
        {
            let x = make(bits | sign)
            Swag.require(same(Swag.sin(x), x))
            Swag.require(same(Swag.tan(x), x))
            Swag.require(same(Swag.asin(x), x))
            Swag.require(same(Swag.atan(x), x))
            Swag.require(same(Swag.sinh(x), x))
            Swag.require(same(Swag.tanh(x), x))
            Swag.require(same(Swag.asinh(x), x))
            Swag.require(bits > 2 or same(Swag.expm1(x), x) and same(Swag.log1p(x), x))
            Swag.require(same(Swag.atanh(x), x))
            Swag.require(Swag.cos(x) == 1 and Swag.cosh(x) == 1 and Swag.exp(x) == 1 + x)

            let y = cast(f32, x)
            Swag.require(same(Swag.sin(y), y))
            Swag.require(same(Swag.tan(y), y))
            Swag.require(same(Swag.asin(y), y))
            Swag.require(same(Swag.atan(y), y))
            Swag.require(same(Swag.sinh(y), y))
            Swag.require(same(Swag.tanh(y), y))
            Swag.require(same(Swag.asinh(y), y))
            Swag.require(same(Swag.expm1(y), y))
            Swag.require(same(Swag.log1p(y), y))
            Swag.require(same(Swag.atanh(y), y))
        }
    }

    let n = nan()
    Swag.require(isNan(Swag.sin(n)) and isNan(Swag.cos(n)) and isNan(Swag.tan(n)))
    Swag.require(isNan(Swag.asin(n)) and isNan(Swag.acos(n)) and isNan(Swag.atan(n)))
    Swag.require(isNan(Swag.sinh(n)) and isNan(Swag.cosh(n)) and isNan(Swag.tanh(n)))
    Swag.require(isNan(Swag.asinh(n)) and isNan(Swag.acosh(n)) and isNan(Swag.atanh(n)))
    Swag.require(isNan(Swag.log(n)) and isNan(Swag.log2(n)) and isNan(Swag.log10(n)))
    Swag.require(isNan(Swag.exp(n)) and isNan(Swag.exp2(n)))
    Swag.require(isNan(Swag.atan2(n, 1)) and isNan(Swag.atan2(1, n)))
    Swag.require(isNan(Swag.pow(n, 1)) and isNan(Swag.pow(2, n)))

    let m = cast(f32, n)
    Swag.require(isNan(Swag.sin(m)) and isNan(Swag.cos(m)) and isNan(Swag.tan(m)))
    Swag.require(isNan(Swag.asin(m)) and isNan(Swag.acos(m)) and isNan(Swag.atan(m)))
    Swag.require(isNan(Swag.sinh(m)) and isNan(Swag.cosh(m)) and isNan(Swag.tanh(m)))
    Swag.require(isNan(Swag.asinh(m)) and isNan(Swag.acosh(m)) and isNan(Swag.atanh(m)))
    Swag.require(isNan(Swag.log(m)) and isNan(Swag.log2(m)) and isNan(Swag.log10(m)))
    Swag.require(isNan(Swag.exp(m)) and isNan(Swag.exp2(m)))
    Swag.require(isNan(Swag.atan2(m, 1)) and isNan(Swag.atan2(1, m)))
    Swag.require(isNan(Swag.pow(m, 1)) and isNan(Swag.pow(2, m)))
}

// Infinite arguments, and results outside the domain or the range.
#test
{
    let i = inf()
    let z = zero()
    let numbers: [2] f64 = [i, -i]
    for x in numbers
    {
        Swag.require(isNan(Swag.sin(x)) and isNan(Swag.cos(x)) and isNan(Swag.tan(x)))
        Swag.require(isNan(Swag.asin(x)) and isNan(Swag.acos(x)) and Swag.cosh(x) == i)
        Swag.require(Swag.sinh(x) == x and Swag.tanh(x) == (x > 0 ? 1.0 : -1.0))
        Swag.require(isNan(Swag.sin(cast(f32, x))) and
                     isNan(Swag.cos(cast(f32, x))) and
                     isNan(Swag.tan(cast(f32, x))))
        Swag.require(isNan(Swag.asin(cast(f32, x))) and
                     isNan(Swag.acos(cast(f32, x))) and
                     Swag.cosh(cast(f32, x)) == cast(f32, i))
        Swag.require(Swag.sinh(cast(f32, x)) == cast(f32, x) and Swag.tanh(cast(f32, x)) == (x > 0 ? 1.0 : -1.0))
    }

    for x in numbers
    {
        Swag.require(Swag.asinh(x) == x and isNan(Swag.atanh(x)))
        Swag.require(Swag.asinh(cast(f32, x)) == cast(f32, x) and isNan(Swag.atanh(cast(f32, x))))
        Swag.require(Swag.atanh(x > 0 ? 1_f64 : -1_f64) == x and Swag.atanh(x > 0 ? 1_f32 : -1_f32) == cast(f32, x))
    }

    Swag.require(Swag.acosh(i) == i and
                 same(Swag.acosh(1.0 + z), z) and
                 isNan(Swag.acosh(0.5 + z)) and
                 isNan(Swag.acosh(-i)))
    Swag.require(Swag.acosh(cast(f32, i)) == cast(f32, i) and same(Swag.acosh(1.0 + cast(f32, z)), cast(f32, z)))
    Swag.require(isNan(Swag.acosh(0.5 + cast(f32, z))) and
                 isNan(Swag.atanh(1.5 + z)) and
                 isNan(Swag.atanh(-1.5 + cast(f32, z))))

    Swag.require(isNan(Swag.asin(1.5 + z)) and isNan(Swag.acos(-1.5 + z)))
    Swag.require(same(Swag.acos(1.0 + z), z) and Swag.acos(-1.0 + z) == 2 * Swag.asin(1.0 + z))

    Swag.require(Swag.log(i) == i and Swag.log2(i) == i and Swag.log10(i) == i)
    Swag.require(Swag.log(z) == -i and Swag.log2(-z) == -i and Swag.log10(z) == -i)
    Swag.require(isNan(Swag.log(-1.0 + z)) and isNan(Swag.log2(-i)) and isNan(Swag.log10(make(1 | Neg64))))
    Swag.require(same(Swag.log(1.0 + z), z) and same(Swag.log2(1.0 + z), z) and same(Swag.log10(1.0 + z), z))

    Swag.require(Swag.exp(i) == i and same(Swag.exp(-i), z) and Swag.exp2(i) == i and same(Swag.exp2(-i), z))
    Swag.require(Swag.exp(710.0 + z) == i and
                 Swag.exp(-746.0 + z) == 0 and
                 Swag.exp2(1024.0 + z) == i and
                 Swag.exp2(-1075.0 + z) == 0)
    Swag.require(Swag.exp2(z) == 1 and Swag.exp(1.0e300 + z) == i and Swag.exp2(-1.0e300 + z) == 0)
    Swag.require(Swag.sinh(711.0 + z) == i and Swag.sinh(-711.0 + z) == -i and Swag.cosh(-1.0e300 + z) == i)

    let j = cast(f32, i)
    let o = cast(f32, z)
    Swag.require(Swag.log(j) == j and Swag.log2(o) == -j and isNan(Swag.log10(-1.0 + o)))
    Swag.require(Swag.exp(j) == j and same(Swag.exp(-j), o) and Swag.exp2(j) == j and same(Swag.exp2(-j), o))
    Swag.require(Swag.exp(89.0 + o) == j and
                 Swag.exp(-104.0 + o) == 0 and
                 Swag.exp2(128.0 + o) == j and
                 Swag.exp2(-150.0 + o) == 0)
}

// The small results, the roots and the hypotenuse.
#test
{
    let i = inf()
    let z = zero()
    let n = nan()
    Swag.require(isNan(Swag.expm1(n)) and isNan(Swag.log1p(n)) and isNan(Swag.cbrt(n)))
    Swag.require(isNan(Swag.hypot(n, 1.0)) and isNan(Swag.hypot(1.0, n)) and isNan(Swag.hypot(n, n)))
    Swag.require(Swag.expm1(i) == i and
                 Swag.expm1(-i) == -1 and
                 Swag.expm1(710.0 + z) == i and
                 Swag.expm1(-50.0 + z) == -1)
    Swag.require(Swag.log1p(i) == i and
                 Swag.log1p(-1.0 + z) == -i and
                 isNan(Swag.log1p(-1.5 + z)) and
                 isNan(Swag.log1p(-i)))
    Swag.require(Swag.cbrt(i) == i and Swag.cbrt(-i) == -i and same(Swag.cbrt(-z), -z) and same(Swag.cbrt(z), z))
    Swag.require(Swag.hypot(-i, n) == i and
                 Swag.hypot(n, i) == i and
                 Swag.hypot(i, -i) == i and
                 same(Swag.hypot(-z, -z), z))
    Swag.require(Swag.hypot(-3.0, z) == 3 and
                 Swag.hypot(1.0e308 + z, 1.7e308) == i and
                 Swag.hypot(make(3), make(4)) == make(5))

    let j = cast(f32, i)
    let o = cast(f32, z)
    let m = cast(f32, n)
    Swag.require(isNan(Swag.expm1(m)) and
                 isNan(Swag.log1p(m)) and
                 isNan(Swag.cbrt(m)) and
                 isNan(Swag.hypot(m, 1 + o)))
    Swag.require(Swag.expm1(j) == j and
                 Swag.expm1(-j) == -1 and
                 Swag.log1p(j) == j and
                 Swag.log1p(-1 + o) == -j and
                 isNan(Swag.log1p(-j)))
    Swag.require(Swag.cbrt(-j) == -j and
                 same(Swag.cbrt(-o), -o) and
                 Swag.hypot(-j, m) == j and
                 Swag.hypot(m, j) == j)
    Swag.require(same(Swag.hypot(-o, -o), o) and Swag.hypot(3.0e38 + o, 3.0e38) == j)

    // The cube of a small integer is exact, so its root is too.
    for k in 1 to 2000
    {
        let root = cast(f64, k)
        Swag.require(Swag.cbrt(root * root * root) == root)
        Swag.require(Swag.hypot(3 * root, 4 * root) == 5 * root)
    }
}

// Every integer power of two is exact, in both directions.
#test
{
    for i in -1074 to 1023
    {
        let bits = i < -1022 ? 1_u64 << cast(u32, i + 1074) : cast(u64, i + 1023) << 52
        Swag.require(same(Swag.exp2(cast(f64, i)), make(bits)))
        Swag.require(Swag.log2(make(bits)) == cast(f64, i))
        Swag.require(same(Swag.pow(2.0 + zero(), cast(f64, i)), make(bits)))
    }

    for i in -149 to 127
    {
        let value = cast(f32, Swag.exp2(cast(f64, i)))
        Swag.require(same(Swag.exp2(cast(f32, i)), value))
        Swag.require(Swag.log2(value) == cast(f32, i))
        Swag.require(same(Swag.pow(cast(f32, 2 + zero()), cast(f32, i)), value))
    }
}

func checkPow(x, y, expected: f64)
{
    Swag.require(isNan(expected) ? isNan(Swag.pow(x, y)) : same(Swag.pow(x, y), expected))
    let got = Swag.pow(cast(f32, x), cast(f32, y))
    Swag.require(isNan(expected) ? isNan(got) : same(got, cast(f32, expected)))
}

// The table of pow in the C standard.
#test
{
    let i = inf()
    let n = nan()
    let z = zero()
    let exponents: [9] f64 = [z, -z, 1, -1, 0.5, 3, i, -i, n]
    for y in exponents { checkPow(1.0 + z, y, 1) }
    let numbers: [9] f64 = [z, -z, 1, -1, 0.5, -3, i, -i, n]
    for x in numbers
    {
        checkPow(x, z, 1)
        checkPow(x, -z, 1)
    }

    checkPow(-1, i, 1)
    checkPow(-1, -i, 1)
    checkPow(0.5, i, 0)
    checkPow(0.5, -i, i)
    checkPow(-2, i, i)
    checkPow(-2, -i, 0)
    checkPow(z, i, 0)
    checkPow(z, -i, i)

    // An odd integer keeps the sign of the number.
    checkPow(-z, 3, -z)
    checkPow(-z, 2, z)
    checkPow(-z, 0.5, z)
    checkPow(-z, -3, -i)
    checkPow(-z, -2, i)
    checkPow(-z, -0.5, i)
    checkPow(-i, 3, -i)
    checkPow(-i, 2, i)
    checkPow(-i, 0.5, i)
    checkPow(-i, -3, -z)
    checkPow(-i, -2, z)
    checkPow(i, -0.5, z)
    checkPow(-2, 3, -8)
    checkPow(-2, 2, 4)
    checkPow(-2, -1, -0.5)

    checkPow(-2, 0.5, n)
    checkPow(-0.5, 1.5, n)
    checkPow(n, 1, n)
    checkPow(2, n, n)

    Swag.require(Swag.pow(2 + z, 1024) == i and Swag.pow(-2 + z, 1025) == -i and same(Swag.pow(-2 + z, -1075), -z))
    Swag.require(Swag.pow(1.5 + z, 1.0e300) == i and
                 Swag.pow(0.5 + z, 1.0e300) == 0 and
                 Swag.pow(1.5 + z, 1.0e-300) == 1)
    Swag.require(Swag.pow(-1 + z, 9007199254740991) == -1 and Swag.pow(-1 + z, 9007199254740992) == 1)
}

func checkAngle(y, x, expected: f64)
{
    Swag.require(same(Swag.atan2(y, x), expected))
    Swag.require(same(Swag.atan2(cast(f32, y), cast(f32, x)), cast(f32, expected)))
}

// The axes, the diagonals and the infinities of atan2.
#test
{
    const Pi = 3.141592653589793_f64
    let i = inf()
    let z = zero()
    checkAngle(z, z, z)
    checkAngle(-z, z, -z)
    checkAngle(z, -z, Pi)
    checkAngle(-z, -z, -Pi)
    let signs: [2] f64 = [1, -1]
    for sign in signs
    {
        checkAngle(sign * z, 2, sign * z)
        checkAngle(sign * z, -2, sign * Pi)
        checkAngle(sign * 2, z, sign * Pi / 2)
        checkAngle(sign * 2, -z, sign * Pi / 2)
        checkAngle(sign * 2, 2, sign * Pi / 4)
        checkAngle(sign * 2, -2, sign * 3 * Pi / 4)
        checkAngle(sign * i, 2, sign * Pi / 2)
        checkAngle(sign * i, i, sign * Pi / 4)
        checkAngle(sign * i, -i, sign * 3 * Pi / 4)
        checkAngle(sign * 2, i, sign * z)
        checkAngle(sign * 2, -i, sign * Pi)
    }

    // Quotients that overflow, underflow or are subnormal.
    let tiny = make(1)
    let huge = make(0x7FEF_FFFF_FFFF_FFFF)
    Swag.require(Swag.atan2(huge, tiny) == Pi / 2 and
                 same(Swag.atan2(tiny, huge), z) and
                 Swag.atan2(tiny, -huge) == Pi)
    Swag.require(Swag.atan2(huge, huge) == Pi / 4 and
                 Swag.atan2(tiny, tiny) == Pi / 4 and
                 Swag.atan2(tiny, -tiny) == 3 * Pi / 4)
}
