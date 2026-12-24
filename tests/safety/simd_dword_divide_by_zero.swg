#global private

alias U32x4 = #simd [4] u32
alias S32x8 = #simd [8] s32

#[Swag.NoInline]
func zeroUnsigned()->u32 => 0

#[Swag.NoInline]
func zeroSigned()->s32 => 0

#[Swag.Safety(.Math, true)]
func divideUnsigned(value: U32x4, divisor: u32)->U32x4
{
    return value / divisor     // swc-expected-error {{safety_err_runtime}}
}

#[Swag.Safety(.Math, true)]
func compoundSigned(value: S32x8, divisor: s32)->S32x8
{
    var result = value
    result %= divisor     // swc-expected-error {{safety_err_runtime}}
    return result
}

#test
{
    #run divideUnsigned(Swag.vecSplat(27_u32), zeroUnsigned())
}

#test
{
    #run compoundSigned(Swag.vecSplatWide(-27_s32), zeroSigned())
}
