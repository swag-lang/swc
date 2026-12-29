#global private

alias U64x2 = #simd [2] u64
alias U64x4 = #simd [4] u64
alias S64x2 = #simd [2] s64
alias S64x4 = #simd [4] s64

const WideBit                   = 0x8000_0000_0000_0000_u64
const SignedPower               = 0x4000_0000_0000_0000_s64
const UnsignedDivisors: [4] u64 = [1, 8, WideBit, 0x1_0000_0000]
const SignedDivisors:   [4] s64 = [-1, 8, Swag.S64.Min, -SignedPower]

const UnsignedHalf = cast(U64x2, [1, 8])
const UnsignedWide = cast(U64x4, UnsignedDivisors)
const SignedHalf   = cast(S64x2, [-1, 8])
const SignedWide   = cast(S64x4, SignedDivisors)
const Positive     = cast(S64x2, [2, SignedPower])
const Uniform      = cast(S64x2, [-1, -1])

const FoldedUnsigned = cast(U64x4, [Swag.U64.Max, 7, WideBit, Swag.U64.Max])
const FoldedSigned   = cast(S64x4, [Swag.S64.Min, -7, Swag.S64.Min, Swag.S64.Max])

#assert(cast([4] u64, FoldedUnsigned / UnsignedWide) == [Swag.U64.Max, 0, 1, 0xFFFF_FFFF])
#assert(cast([4] u64, FoldedUnsigned % UnsignedWide) == [0, 7, 0, 0xFFFF_FFFF])
#assert(cast([4] s64, FoldedSigned / SignedWide) == [Swag.S64.Min, 0, 1, -1])
#assert(cast([4] s64, FoldedSigned % SignedWide) == [0, -7, 0, SignedPower - 1])
#assert(cast([2] s64, cast(S64x2, [Swag.S64.Min, -9]) / SignedHalf) == [Swag.S64.Min, -1])
#assert(cast([2] s64, cast(S64x2, [Swag.S64.Min, -9]) % SignedHalf) == [0, -1])

#[Swag.NoInline]
func checkUnsigned(values: [4] u64)
{
    let input    = cast(U64x4, values)
    let small    = Swag.vecHalfLo(input)
    let smallDiv = cast([2] u64, small / UnsignedHalf)
    let smallRem = cast([2] u64, small % UnsignedHalf)
    let bigDiv   = cast([4] u64, input / UnsignedWide)
    let bigRem   = cast([4] u64, input % UnsignedWide)
    var packed   = input
    var second   = input
    packed, second /= UnsignedWide
    Swag.require(cast([4] u64, packed) == bigDiv and cast([4] u64, second) == bigDiv)
    packed         = input
    second         = input
    packed, second %= UnsignedWide
    Swag.require(cast([4] u64, packed) == bigRem and cast([4] u64, second) == bigRem)

    for index in 4
    {
        let quotient  = values[index] / UnsignedDivisors[index]
        let remainder = values[index] % UnsignedDivisors[index]
        Swag.require(bigDiv[index] == quotient and bigRem[index] == remainder)
        if index < 2
        {
            Swag.require(smallDiv[index] == quotient and smallRem[index] == remainder)
        }
    }
}

#[Swag.NoInline]
func scalarSigned(dividend, divisor: s64)->struct {quotient: s64, remainder: s64}
{
    if dividend == Swag.S64.Min and divisor == -1
    {
        return {quotient: dividend, remainder: 0}
    }

    return {quotient: dividend / divisor, remainder: dividend % divisor}
}

#[Swag.NoInline]
func checkSigned(values: [4] s64)
{
    let input    = cast(S64x4, values)
    let small    = Swag.vecHalfLo(input)
    let smallDiv = cast([2] s64, small / SignedHalf)
    let smallRem = cast([2] s64, small % SignedHalf)
    let bigDiv   = cast([4] s64, input / SignedWide)
    let bigRem   = cast([4] s64, input % SignedWide)
    let positive = cast([2] s64, small / Positive)
    let uniform  = cast([2] s64, small / Uniform)
    var packed   = small
    packed /= SignedHalf
    Swag.require(cast([2] s64, packed) == smallDiv)
    packed = small
    packed %= SignedHalf
    Swag.require(cast([2] s64, packed) == smallRem)
    Swag.require(positive == [values[0] / 2, values[1] / SignedPower])

    for index in 4
    {
        let expected = scalarSigned(values[index], SignedDivisors[index])
        Swag.require(bigDiv[index] == expected.quotient and bigRem[index] == expected.remainder)
        if index < 2
        {
            Swag.require(smallDiv[index] == expected.quotient and smallRem[index] == expected.remainder)
            Swag.require(uniform[index] == scalarSigned(values[index], -1).quotient)
        }
    }
}

#test
{
    checkUnsigned([0, 7, WideBit - 1, 0xFFFF_FFFF])
    checkUnsigned([1, 8, WideBit, 0x1_0000_0000])
    checkUnsigned([Swag.U64.Max, 9, WideBit + 1, 0x1_0000_0001])
    checkUnsigned([Swag.U64.Max, Swag.U64.Max, Swag.U64.Max, Swag.U64.Max])
    checkSigned([Swag.S64.Min, -9, Swag.S64.Min, -SignedPower - 1])
    checkSigned([Swag.S64.Min + 1, -8, Swag.S64.Min + 1, -SignedPower])
    checkSigned([Swag.S64.Max, -7, Swag.S64.Max, -SignedPower + 1])
    checkSigned([0, 8, -1, Swag.S64.Max])

    var bits = 0xA6BF_E452_9584_7356_u64
    for _ in 16_384
    {
        var unsigned: [4] u64
        var signed:   [4] s64
        for index in 4
        {
            bits            ^= bits << 13
            bits            ^= bits >> 7
            bits            ^= bits << 17
            unsigned[index] = bits
            signed[index]   = cast #bit (s64, bits)
        }

        checkUnsigned(unsigned)
        checkSigned(signed)
    }
}
