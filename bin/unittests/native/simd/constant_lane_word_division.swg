#global private

alias U16x8  = #simd [8] u16
alias U16x16 = #simd [16] u16
alias S16x8  = #simd [8] s16
alias S16x16 = #simd [16] s16

const UnsignedDivisors: [16] u16 = [1, 2, 3, 7, 14, 255, 257, 65_535, 4, 1_024, 32_767, 32_768, 32_769, 31, 6, 65_534]
const SignedDivisors:   [16] s16 = [-1, 2, -3, 7, -14, 255, -257, -32_768, 4, -1_024, 32_767, -1, 16_385, -31, 6, 2]

const UnsignedWide = cast(U16x16, UnsignedDivisors)
const UnsignedHalf = cast(U16x8, [1, 2, 3, 7, 14, 255, 257, 65_535])
const SignedWide   = cast(S16x16, SignedDivisors)
const SignedHalf   = cast(S16x8, [-1, 2, -3, 7, -14, 255, -257, -32_768])
const Uniform      = cast(S16x8, [-1, -1, -1, -1, -1, -1, -1, -1])

const FoldedUnsigned = cast(U16x8, [65_535, 65_535, 65_534, 15, 27, 256, 256, 65_535])
const FoldedSigned   = cast(S16x8, [-32_768, -5, -7, 14, 25, -256, 257, -32_768])

#assert(cast([8] u16, FoldedUnsigned / UnsignedHalf) == [65_535, 32_767, 21_844, 2, 1, 1, 0, 1])
#assert(cast([8] u16, FoldedUnsigned % UnsignedHalf) == [0, 1, 2, 1, 13, 1, 256, 0])
#assert(cast([8] s16, FoldedSigned / SignedHalf) == [-32_768, -2, 2, 2, -1, -1, -1, 1])
#assert(cast([8] s16, FoldedSigned % SignedHalf) == [0, -1, -1, 0, 11, -1, 0, 0])

#[Swag.NoInline]
func checkUnsigned(block: u32)
{
    var values: [16] u16
    for index in 16
    {
        values[index] = cast(u16, (block + index) & 65_535)
    }

    let input    = cast(U16x16, values)
    let small    = Swag.vecHalfLo(input)
    let smallDiv = cast([8] u16, small / UnsignedHalf)
    let smallRem = cast([8] u16, small % UnsignedHalf)
    let bigDiv   = cast([16] u16, input / UnsignedWide)
    let bigRem   = cast([16] u16, input % UnsignedWide)
    var packed   = input
    var second   = input
    packed, second /= UnsignedWide
    Swag.require(cast([16] u16, packed) == bigDiv and cast([16] u16, second) == bigDiv)
    packed         = input
    second         = input
    packed, second %= UnsignedWide
    Swag.require(cast([16] u16, packed) == bigRem and cast([16] u16, second) == bigRem)
    for index in 16
    {
        let quotient  = values[index] / UnsignedDivisors[index]
        let remainder = values[index] % UnsignedDivisors[index]
        Swag.require(bigDiv[index] == quotient and bigRem[index] == remainder)
        if index < 8
        {
            Swag.require(smallDiv[index] == quotient and smallRem[index] == remainder)
        }
    }
}

#[Swag.NoInline]
func checkSigned(block: u32)
{
    var values: [16] s16
    for index in 16
    {
        values[index] = cast(s16, cast(s32, (block + index) & 65_535) - 32_768)
    }

    let input    = cast(S16x16, values)
    let small    = Swag.vecHalfLo(input)
    let smallDiv = cast([8] s16, small / SignedHalf)
    let smallRem = cast([8] s16, small % SignedHalf)
    let uniform  = cast([8] s16, small / Uniform)
    let bigDiv   = cast([16] s16, input / SignedWide)
    let bigRem   = cast([16] s16, input % SignedWide)
    var packed   = input
    packed /= SignedWide
    Swag.require(cast([16] s16, packed) == bigDiv)
    packed = input
    packed %= SignedWide
    Swag.require(cast([16] s16, packed) == bigRem)
    for index in 16
    {
        let value     = cast(s32, values[index])
        let divisor   = cast(s32, SignedDivisors[index])
        let quotient  = value / divisor
        let expected  = quotient == 32_768 ? Swag.S16.Min : cast(s16, quotient)
        let remainder = cast(s16, value % divisor)
        Swag.require(bigDiv[index] == expected and bigRem[index] == remainder)
        if index < 8
        {
            Swag.require(smallDiv[index] == expected and smallRem[index] == remainder)
            Swag.require(uniform[index] == (value == -32_768 ? Swag.S16.Min : cast(s16, -value)))
        }
    }
}

#test
{
    for block in 65_536_u32
    {
        checkUnsigned(block)
        checkSigned(block)
    }
}
