#global private

// Real-life example: a generic complex number with overloaded unary and binary operators.

struct Complex!{T}
{
    re: T
    im: T
}

impl Complex
{
    // Unary +  : identity
    // Unary -  : negate both parts
    func opUnary!{op: Swag.Operator}(const me)->Complex!{T}
        where op == .Pos or op == .Neg
    {
        #static switch op
        {
        case .Pos:
            return {re: +me.re, im: +me.im}

        case .Neg:
            return {re: -me.re, im: -me.im}

        }
    }

    // Binary complex op complex
    //   (a+bi) + (c+di) = (a+c) + (b+d)i
    //   (a+bi) - (c+di) = (a-c) + (b-d)i
    //   (a+bi) * (c+di) = (ac-bd) + (ad+bc)i
    func opBinary!{op: Swag.Operator}(const me, other: Complex!{T})->Complex!{T}
        where op == .Add or op == .Sub or op == .Mul
    {
        #static switch op
        {
        case .Add:
            return {re: me.re + other.re, im: me.im + other.im}

        case .Sub:
            return {re: me.re - other.re, im: me.im - other.im}

        case .Mul:
            return {re: me.re * other.re - me.im * other.im,
                    im: me.re * other.im + me.im * other.re}

        }
    }

    // Binary complex op scalar  (scalar treated as real-only)
    //   (a+bi) + s = (a+s) + bi
    //   (a+bi) - s = (a-s) + bi
    //   (a+bi) * s = (a*s) + (b*s)i
    func opBinary!{op: Swag.Operator}(const me, scalar: T)->Complex!{T}
        where op == .Add or op == .Sub or op == .Mul
    {
        #static switch op
        {
        case .Add:
            return {re: me.re + scalar, im: me.im}

        case .Sub:
            return {re: me.re - scalar, im: me.im}

        case .Mul:
            return {re: me.re * scalar, im: me.im * scalar}

        }
    }

    // Conjugate: (a+bi) -> (a-bi)
    func conjugate(const me)->Complex!{T}
    {
        return {re: me.re, im: -me.im}
    }

    // Squared magnitude: a*a + b*b
    func normSq(const me)->T
    {
        return me.re * me.re + me.im * me.im
    }
}

// ---------------------------------------------------------------------------
// Unary operator tests
// ---------------------------------------------------------------------------

// Test: unary + preserves both parts
#test
{
    var z: Complex!{s32} = {re: 3, im: -4}
    let pos = +z

    #assert(#typeof(pos) == Complex!{s32})
    Swag.require(pos.re == 3)
    Swag.require(pos.im == -4)
}

// Test: unary - negates both parts
#test
{
    var z: Complex!{s32} = {re: 5, im: -7}
    let neg = -z

    Swag.require(neg.re == -5)
    Swag.require(neg.im == 7)
}

// Test: double negation is identity
#test
{
    var z: Complex!{s64} = {re: 42, im: -99}
    let dn = -(-z)

    Swag.require(dn.re == 42)
    Swag.require(dn.im == -99)
}

// Test: negation of zero
#test
{
    var z: Complex!{s32} = {re: 0, im: 0}
    let neg = -z

    Swag.require(neg.re == 0)
    Swag.require(neg.im == 0)
}

// ---------------------------------------------------------------------------
// Binary complex + complex tests
// ---------------------------------------------------------------------------

// Test: addition
#test
{
    var a: Complex!{s32} = {re: 1, im: 2}
    var b: Complex!{s32} = {re: 3, im: 4}
    let sum = a + b

    #assert(#typeof(sum) == Complex!{s32})
    Swag.require(sum.re == 4)
    Swag.require(sum.im == 6)
}

// Test: subtraction
#test
{
    var a: Complex!{s32} = {re: 10, im: 20}
    var b: Complex!{s32} = {re: 3, im: 25}
    let diff = a - b

    Swag.require(diff.re == 7)
    Swag.require(diff.im == -5)
}

// Test: multiplication  (1+2i)*(3+4i) = (3-8)+(4+6)i = -5+10i
#test
{
    var a: Complex!{s32} = {re: 1, im: 2}
    var b: Complex!{s32} = {re: 3, im: 4}
    let prod = a * b

    Swag.require(prod.re == -5)
    Swag.require(prod.im == 10)
}

// Test: multiplication by conjugate yields real (normSq)
//   (3+4i)*(3-4i) = 9+16 = 25, im=0
#test
{
    var z: Complex!{s32} = {re: 3, im: 4}
    let conj = z.conjugate()
    let prod = z * conj

    Swag.require(prod.re == 25)
    Swag.require(prod.im == 0)
}

// Test: multiplication by (0+1i) rotates 90 degrees
//   (a+bi)*(0+1i) = -b + ai
#test
{
    var z:      Complex!{s32} = {re: 5, im: 3}
    var i_unit: Complex!{s32} = {re: 0, im: 1}
    let rot = z * i_unit

    Swag.require(rot.re == -3)
    Swag.require(rot.im == 5)
}

// ---------------------------------------------------------------------------
// Binary complex + scalar tests
// ---------------------------------------------------------------------------

// Test: add scalar shifts real part only
#test
{
    var z: Complex!{s32} = {re: 2, im: 7}
    let result = z + 10_s32

    Swag.require(result.re == 12)
    Swag.require(result.im == 7)
}

// Test: subtract scalar
#test
{
    var z: Complex!{s32} = {re: 5, im: 3}
    let result = z - 8_s32

    Swag.require(result.re == -3)
    Swag.require(result.im == 3)
}

// Test: multiply by scalar scales both parts
#test
{
    var z: Complex!{s32} = {re: 2, im: -3}
    let result = z * 4_s32

    Swag.require(result.re == 8)
    Swag.require(result.im == -12)
}

// Test: multiply by zero scalar
#test
{
    var z: Complex!{s32} = {re: 99, im: -42}
    let result = z * 0_s32

    Swag.require(result.re == 0)
    Swag.require(result.im == 0)
}

// ---------------------------------------------------------------------------
// Chaining and combined operations
// ---------------------------------------------------------------------------

// Test: chaining additions
#test
{
    var a: Complex!{s32} = {re: 1, im: 1}
    var b: Complex!{s32} = {re: 2, im: 2}
    var c: Complex!{s32} = {re: 3, im: 3}
    let result = a + b + c

    Swag.require(result.re == 6)
    Swag.require(result.im == 6)
}

// Test: add then negate
#test
{
    var a: Complex!{s32} = {re: 10, im: 20}
    var b: Complex!{s32} = {re: 5, im: 5}
    let result = -(a + b)

    Swag.require(result.re == -15)
    Swag.require(result.im == -25)
}

// Test: z + (-z) == 0
#test
{
    var z: Complex!{s64} = {re: 123, im: -456}
    let result = z + (-z)

    Swag.require(result.re == 0)
    Swag.require(result.im == 0)
}

// Test: scale then subtract
#test
{
    var a: Complex!{s32} = {re: 6, im: 9}
    var b: Complex!{s32} = {re: 2, im: 3}
    let result = a - b * 2_s32

    Swag.require(result.re == 2)
    Swag.require(result.im == 3)
}

// ---------------------------------------------------------------------------
// Helpers: conjugate and normSq
// ---------------------------------------------------------------------------

// Test: conjugate flips sign of imaginary part
#test
{
    var z: Complex!{s32} = {re: 3, im: 4}
    let conj = z.conjugate()

    Swag.require(conj.re == 3)
    Swag.require(conj.im == -4)
}

// Test: conjugate of pure real is itself
#test
{
    var z: Complex!{s32} = {re: 7, im: 0}
    let conj = z.conjugate()

    Swag.require(conj.re == 7)
    Swag.require(conj.im == 0)
}

// Test: double conjugate is identity
#test
{
    var z: Complex!{s32} = {re: -2, im: 5}
    let cc = z.conjugate().conjugate()

    Swag.require(cc.re == -2)
    Swag.require(cc.im == 5)
}

// Test: normSq of 3+4i == 25
#test
{
    var z: Complex!{s32} = {re: 3, im: 4}
    let n = z.normSq()

    Swag.require(n == 25)
}

// Test: normSq of pure imaginary
#test
{
    var z: Complex!{s32} = {re: 0, im: 6}
    let n = z.normSq()

    Swag.require(n == 36)
}

// Test: normSq of zero
#test
{
    var z: Complex!{s32} = {re: 0, im: 0}
    let n = z.normSq()

    Swag.require(n == 0)
}

// ---------------------------------------------------------------------------
// Multiple type instantiations
// ---------------------------------------------------------------------------

// Test: Complex with s64
#test
{
    var a: Complex!{s64} = {re: 100000, im: -200000}
    var b: Complex!{s64} = {re: 300000, im: 400000}
    let sum = a + b

    #assert(#typeof(sum) == Complex!{s64})
    Swag.require(sum.re == 400000)
    Swag.require(sum.im == 200000)
}

// Test: Complex with s16
#test
{
    var a: Complex!{s16} = {re: 10, im: 20}
    var b: Complex!{s16} = {re: 5, im: -10}
    let prod = a * b

    // (10+20i)*(5-10i) = (50+200)+(−100+100)i = 250+0i
    #assert(#typeof(prod) == Complex!{s16})
    Swag.require(prod.re == 250)
    Swag.require(prod.im == 0)
}

// Test: Complex!{s64} multiplication associativity spot check
//   a*(b*c) vs (a*b)*c
#test
{
    var a: Complex!{s64} = {re: 1, im: 2}
    var b: Complex!{s64} = {re: 3, im: -1}
    var c: Complex!{s64} = {re: 0, im: 4}

    let lhs = a * (b * c)
    let rhs = (a * b) * c

    Swag.require(lhs.re == rhs.re)
    Swag.require(lhs.im == rhs.im)
}
