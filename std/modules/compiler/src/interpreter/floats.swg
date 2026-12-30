#global #[Swag.StrictSafety, Swag.NeverLocks]
#global internal
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]

// The operations on floats whose result can be one of two NaN.
//
// The processor returns its first operand that is a NaN, and nothing states which operand of a sum or of a
// product the code of this compiler puts first: that would change with the way the compiler was built. What
// is evaluated here returns the first NaN in the order of the sources, always.

// Returns the result of an operation that gave the NaN `result`.
// One that stops comes back as one that does not, which adding it to itself does. An operation can also make
// a NaN from numbers, as the difference of two infinities.
#[Swag.NoInline]
private func firstNaN!{T}(result, a, b, c: T)->T
{
    return a != a ? a + a : b != b ? b + b : c != c ? c + c : result
}

#[Swag.Inline]
{
    func addFloats!{T}(a, b: T)->T
    {
        let result = a + b
        if result != result
        {
            return firstNaN(result, a, b, 0)
        }

        return result
    }

    func multiplyFloats!{T}(a, b: T)->T
    {
        let result = a * b
        if result != result
        {
            return firstNaN(result, a, b, 0)
        }

        return result
    }

    // Returns `a * b + c`, rounded once.
    func fuseFloats!{T}(a, b, c: T)->T
    {
        let result = Swag.fusedMulAdd(a, b, c)
        if result != result
        {
            return firstNaN(result, a, b, c)
        }

        return result
    }
}
