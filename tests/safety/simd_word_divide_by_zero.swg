#global private

alias UnsignedWords = #simd [8] u16
alias SignedWords   = #simd [16] s16

#[Swag.NoInline]
func zeroUnsigned()->u16 => 0

#[Swag.NoInline]
func zeroSigned()->s16 => 0

#[Swag.Safety(.Math, true)]
func divideUnsigned(value: UnsignedWords, divisor: u16)->UnsignedWords
{
    return value / divisor     // swc-expected-error {{safety_err_runtime}}
}

#[Swag.Safety(.Math, true)]
func compoundSigned(value: SignedWords, divisor: s16)->SignedWords
{
    var result = value
    result %= divisor     // swc-expected-error {{safety_err_runtime}}
    return result
}

#test
{
    #run divideUnsigned(Swag.vecSplat(27_u16), zeroUnsigned())
}

#test
{
    #run compoundSigned(Swag.vecSplatWide(-27_s16), zeroSigned())
}
