#global private

alias U32x4 = #simd [4] u32
alias U32x8 = #simd [8] u32
alias S32x4 = #simd [4] s32
alias S32x8 = #simd [8] s32

const UnsignedDivisors: [8] u32 = [1, 3, 2_147_483_649, 7, 31, 4_294_967_295, 256, 65_537]
const SignedDivisors:   [8] s32 = [-1, 3, -2_147_483_648, -7, 31, -2_147_483_647, -1, 65_537]

const UnsignedWide = cast(U32x8, UnsignedDivisors)
const UnsignedHalf = cast(U32x4, [1, 3, 2_147_483_649, 7])
const SignedWide   = cast(S32x8, SignedDivisors)
const SignedHalf   = cast(S32x4, [-1, 3, -2_147_483_648, -7])
const Uniform      = cast(S32x4, [-1, -1, -1, -1])

const FoldedUnsigned = cast(U32x8, [4_294_967_295, 7, 2_147_483_650, 6, 93, 4_294_967_294, 513, 131_075])
const FoldedSigned   = cast(S32x8, [-2_147_483_648, -7, -2_147_483_648, 15, -93, 2_147_483_647, -2_147_483_648, 131_075])

#assert(cast([8] u32, FoldedUnsigned / UnsignedWide) == [4_294_967_295, 2, 1, 0, 3, 0, 2, 2])
#assert(cast([8] u32, FoldedUnsigned % UnsignedWide) == [0, 1, 1, 6, 0, 4_294_967_294, 1, 1])
#assert(cast([8] s32, FoldedSigned / SignedWide) == [-2_147_483_648, -2, 1, -2, -3, -1, -2_147_483_648, 2])
#assert(cast([8] s32, FoldedSigned % SignedWide) == [0, -1, 0, 1, 0, 0, 0, 1])

#[Swag.NoInline]
func checkUnsigned(values: [8] u32)
{
    let input    = cast(U32x8, values)
    let small    = Swag.vecHalfLo(input)
    let smallDiv = cast([4] u32, small / UnsignedHalf)
    let smallRem = cast([4] u32, small % UnsignedHalf)
    let bigDiv   = cast([8] u32, input / UnsignedWide)
    let bigRem   = cast([8] u32, input % UnsignedWide)
    var packed   = input
    var second   = input
    packed, second /= UnsignedWide
    Swag.require(cast([8] u32, packed) == bigDiv and cast([8] u32, second) == bigDiv)
    packed         = input
    second         = input
    packed, second %= UnsignedWide
    Swag.require(cast([8] u32, packed) == bigRem and cast([8] u32, second) == bigRem)
    for index in 8
    {
        let quotient  = values[index] / UnsignedDivisors[index]
        let remainder = values[index] % UnsignedDivisors[index]
        Swag.require(bigDiv[index] == quotient and bigRem[index] == remainder)
        if index < 4
        {
            Swag.require(smallDiv[index] == quotient and smallRem[index] == remainder)
        }
    }
}

#[Swag.NoInline]
func checkSigned(values: [8] s32)
{
    let input    = cast(S32x8, values)
    let small    = Swag.vecHalfLo(input)
    let smallDiv = cast([4] s32, small / SignedHalf)
    let smallRem = cast([4] s32, small % SignedHalf)
    let uniform  = cast([4] s32, small / Uniform)
    let bigDiv   = cast([8] s32, input / SignedWide)
    let bigRem   = cast([8] s32, input % SignedWide)
    var packed   = input
    packed /= SignedWide
    Swag.require(cast([8] s32, packed) == bigDiv)
    packed = input
    packed %= SignedWide
    Swag.require(cast([8] s32, packed) == bigRem)
    for index in 8
    {
        let value     = cast(s64, values[index])
        let divisor   = cast(s64, SignedDivisors[index])
        let quotient  = value / divisor
        let expected  = quotient == 2_147_483_648 ? Swag.S32.Min : cast(s32, quotient)
        let remainder = cast(s32, value % divisor)
        Swag.require(bigDiv[index] == expected and bigRem[index] == remainder)
        if index < 4
        {
            Swag.require(smallDiv[index] == expected and smallRem[index] == remainder)
            Swag.require(uniform[index] == (value == -2_147_483_648 ? Swag.S32.Min : cast(s32, -value)))
        }
    }
}

#test
{
    for offset in 3_u32
    {
        var unsigned: [8] u32
        var signed:   [8] s32
        for index in 8
        {
            let unsignedValue = cast(u64, UnsignedDivisors[index]) + offset - 1
            let signedValue   = cast(s64, SignedDivisors[index]) + cast(s64, offset) - 1
            unsigned[index] = cast(u32, unsignedValue & 0xFFFF_FFFF)
            signed[index]   = signedValue < -2_147_483_648 ? Swag.S32.Max : cast(s32, signedValue)
        }
        checkUnsigned(unsigned)
        checkSigned(signed)
    }

    checkUnsigned([0, 1, 4_294_967_295, 2_147_483_648, 0, 4_294_967_295, 1, 65_536])
    checkSigned([-2_147_483_648, 2_147_483_647, -2_147_483_648, 0, 1, -1, -2_147_483_648, -65_538])

    var bits = 0xA6BFE452_u32
    for _ in 65_536
    {
        var unsigned: [8] u32
        var signed:   [8] s32
        for index in 8
        {
            bits            ^= bits << 13
            bits            ^= bits >> 17
            bits            ^= bits << 5
            unsigned[index] = bits
            signed[index]   = cast #bit (s32, bits)
        }
        checkUnsigned(unsigned)
        checkSigned(signed)
    }
}
