#global private

// An inlined predicate negated by `not` reaches its branch as a setcc, a test
// of that byte against zero and a second setcc of the test: the branch and
// the second setcc read the predicate's own compare instead. Both arms of the
// short-circuit `or` must still answer as the unoptimized code does.

#[Swag.Inline]
func isFiniteBits(value: f32)->bool
{
    let bits = cast #bit (u32, value)
    return (bits & 0x7F800000_u32) != 0x7F800000_u32
}

#[Swag.Inline]
func guardedProduct(x, y: f32)->f32
{
    if x != x or y != y
    {
        return 9
    }
    if not isFiniteBits(x) or not isFiniteBits(y)
    {
        return 5
    }
    return x * y
}

#[Swag.NoInline]
func shiftedProduct(x, y: f32)->f32 => guardedProduct(x - y, y + x)

#[Swag.NoInline, Swag.Optimize(false)]
func referenceShiftedProduct(x, y: f32)->f32 => guardedProduct(x - y, y + x)

#test
{
    let nan     = cast #bit (f32, 0x7FC00000_u32)
    let inf     = cast #bit (f32, 0x7F800000_u32)
    let negInf  = cast #bit (f32, 0xFF800000_u32)
    let values: [7] f32 = [0.0, 1.0, -2.5, 3.0e38, inf, negInf, nan]
    for a in values
    {
        for b in values
        {
            let got      = shiftedProduct(a, b)
            let expected = referenceShiftedProduct(a, b)
            Swag.require(got == expected or (got != got and expected != expected))
        }
    }
    Swag.require(shiftedProduct(3.0, 1.0) == 8)
    Swag.require(shiftedProduct(inf, 1.0) == 5)
    Swag.require(shiftedProduct(inf, inf) == 9)
    Swag.require(shiftedProduct(3.0e38, -3.0e38) == 5)
    Swag.require(shiftedProduct(nan, 0.0) == 9)
}
