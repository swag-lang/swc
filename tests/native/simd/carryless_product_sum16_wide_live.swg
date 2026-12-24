#global private

alias Wide    = #simd [4] u64
alias Mask    = #simd [16] u8
alias Input   = [256] u8
alias Factors = [32] u64
alias Product = [4] u64

#[Swag.CallingConvention(.C), Swag.NoInline]
func foldWithWideValue(left, right: *const Wide, result: *Product, input: *const Input, factors: *const Factors, output: *Wide)
{
    // left may alias result, so the full-width value precedes the modification.
    let before   = deref left + deref right
    let identity = cast(Mask, [0_u8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
    Swag.vecCarrylessProductSum16(result, input, factors, identity)
    deref output = before ^ deref cast(*const Wide, result)
}

#test
{
    if not Swag.hasCpuFeature(.CarrylessMultiply512)
    {
        return
    }

    var result:  Product = [5, 7, 11, 13]
    var input:   Input
    var factors: Factors
    var bias = cast(Wide, [1_u64, 2, 3, 4])
    input[0]   = 2
    factors[0] = 4

    var mixed: Wide
    foldWithWideValue(cast(*const Wide, ref result), ref bias, ref result, ref input, ref factors, ref mixed)
    Swag.require(mixed[0] == 26 and mixed[1] == 21 and mixed[2] == 14 and mixed[3] == 17)
    Swag.require(result[0] == 28 and result[1] == 28 and result[2] == 0 and result[3] == 0)
}
