#global public
#global namespace Det
#global #[Swag.Safety(.All, false)]

// Returns `a * b + c` with a single rounding.
//
// The result is the correctly rounded value of the exact real number, for every finite input
// including denormals, with the IEEE 754 rules for signed zeros, overflow, infinities and NaN.
// It does not depend on whether the build contracts floating-point expressions: the product
// is formed exactly in binary64, the sum is split into a rounded value and its exact error,
// and the value is rounded to odd before the final conversion so that the two roundings cannot
// disagree.
func fma(a, b, c: f32)->f32
{
    // A binary32 product has at most 48 significant bits, so it is exact in binary64 and cannot
    // overflow it: only an infinite or NaN operand makes `p` or `q` non-finite.
    let p = cast(f64, a) * cast(f64, b)
    let q = cast(f64, c)
    if (bitsOf(p) & F64InfBits) == F64InfBits or (bitsOf(q) & F64InfBits) == F64InfBits
    {
        return cast(f32, p + q)
    }

    // TwoSum: `s + err` equals `p + q` exactly.
    let s       = p + q
    let v       = s - p
    let err     = (p - (s - v)) + (q - v)
    var oddBits = bitsOf(s)
    if err != 0
    {
        // Round to odd: when the sum is inexact and its last bit is even, step toward the error.
        if (oddBits & 1) == 0
        {
            let sameSign = (err > 0) == (s > 0)
            oddBits = sameSign ? oddBits + 1 : oddBits - 1
        }
    }

    return cast(f32, f64FromBits(oddBits))
}
