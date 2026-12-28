#global private

alias U64x2 = #simd [2] u64
alias U64x4 = #simd [4] u64
alias S64x2 = #simd [2] s64
alias S64x4 = #simd [4] s64

const Unsigned = cast(U64x4, [0, 0x7FFF_FFFF_FFFF_FFFF, 0x8000_0000_0000_0000, Swag.U64.Max])
const Signed   = cast(S64x4, [Swag.S64.Min, -7, -1, Swag.S64.Max])
const WideBit  = 0x8000_0000_0000_0000_u64

#assert(cast([4] u64, Unsigned / WideBit) == [0, 0, 1, 1])
#assert(cast([4] u64, Unsigned % WideBit) == [0, 0x7FFF_FFFF_FFFF_FFFF, 0, 0x7FFF_FFFF_FFFF_FFFF])
#assert(cast([4] s64, Signed / -1) == [Swag.S64.Min, 7, 1, -Swag.S64.Max])
#assert(cast([4] s64, Signed % -1) == [0, 0, 0, 0])
#assert(cast([4] s64, Signed / Swag.S64.Min) == [1, 0, 0, 0])
#assert(cast([4] s64, Signed % Swag.S64.Min) == [0, -7, -1, Swag.S64.Max])
#assert(cast([4] s64, Signed / 8) == [-0x1000_0000_0000_0000, 0, 0, 0x0FFF_FFFF_FFFF_FFFF])
#assert(cast([4] s64, Signed % -8) == [0, -7, -1, 7])

#[Swag.NoInline]
func scalarUnsigned(dividend, divisor: u64)->struct {quotient: u64, remainder: u64}
{
    return {quotient: dividend / divisor, remainder: dividend % divisor}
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
func checkUnsigned!{Divisor: u64}(values: [4] u64)
{
    let wide         = cast(U64x4, values)
    let half         = Swag.vecHalfLo(wide)
    let wideQuot     = cast([4] u64, wide / Divisor)
    let wideRem      = cast([4] u64, wide % Divisor)
    let halfQuot     = cast([2] u64, half / Divisor)
    let halfRem      = cast([2] u64, half % Divisor)
    var assignedWide = wide
    var secondWide   = wide
    assignedWide, secondWide /= Divisor
    Swag.require(cast([4] u64, assignedWide) == wideQuot and cast([4] u64, secondWide) == wideQuot)
    assignedWide = wide
    secondWide   = wide
    assignedWide, secondWide %= Divisor
    Swag.require(cast([4] u64, assignedWide) == wideRem and cast([4] u64, secondWide) == wideRem)

    for index in 4
    {
        let expected = scalarUnsigned(values[index], Divisor)
        Swag.require(wideQuot[index] == expected.quotient and wideRem[index] == expected.remainder)
        if index < 2
        {
            Swag.require(halfQuot[index] == expected.quotient and halfRem[index] == expected.remainder)
        }
    }
}

#[Swag.NoInline]
func checkSigned!{Divisor: s64}(values: [4] s64)
{
    let wide         = cast(S64x4, values)
    let half         = Swag.vecHalfLo(wide)
    let wideQuot     = cast([4] s64, wide / Divisor)
    let wideRem      = cast([4] s64, wide % Divisor)
    let halfQuot     = cast([2] s64, half / Divisor)
    let halfRem      = cast([2] s64, half % Divisor)
    var assignedHalf = half
    assignedHalf /= Divisor
    Swag.require(cast([2] s64, assignedHalf) == halfQuot)
    assignedHalf = half
    assignedHalf %= Divisor
    Swag.require(cast([2] s64, assignedHalf) == halfRem)

    for index in 4
    {
        let expected = scalarSigned(values[index], Divisor)
        Swag.require(wideQuot[index] == expected.quotient and wideRem[index] == expected.remainder)
        if index < 2
        {
            Swag.require(halfQuot[index] == expected.quotient and halfRem[index] == expected.remainder)
        }
    }
}

#[Swag.NoInline]
func checkSignedNarrowDivisor(values: [4] s64)
{
    let input = cast(S64x4, values)
    var wide  = input
    var half  = Swag.vecHalfLo(input)
    wide, half /= -8_s8
    Swag.require(cast([4] s64, wide) == cast([4] s64, input / -8_s64))
    Swag.require(cast([2] s64, half) == cast([2] s64, Swag.vecHalfLo(input) / -8_s64))
    wide       = input
    half       = Swag.vecHalfLo(input)
    wide, half %= -8_s8
    Swag.require(cast([4] s64, wide) == cast([4] s64, input % -8_s64))
    Swag.require(cast([2] s64, half) == cast([2] s64, Swag.vecHalfLo(input) % -8_s64))
}

func unsignedDivisors(values: [4] u64)
{
    checkUnsigned!{1}(values)
    checkUnsigned!{2}(values)
    checkUnsigned!{8}(values)
    checkUnsigned!{1_u64 << 31}(values)
    checkUnsigned!{1_u64 << 32}(values)
    checkUnsigned!{WideBit}(values)
}

func signedDivisors(values: [4] s64)
{
    checkSigned!{1}(values)
    checkSigned!{-1}(values)
    checkSigned!{2}(values)
    checkSigned!{-2}(values)
    checkSigned!{8}(values)
    checkSigned!{-8}(values)
    checkSigned!{1_s64 << 31}(values)
    checkSigned!{-(1_s64 << 32)}(values)
    checkSigned!{1_s64 << 62}(values)
    checkSigned!{Swag.S64.Min}(values)
}

#test
{
    unsignedDivisors([0, 1, WideBit, Swag.U64.Max])
    unsignedDivisors([7, 8, 9, WideBit - 1])
    signedDivisors([Swag.S64.Min, -1, 0, Swag.S64.Max])
    signedDivisors([-9, -8, -7, 7])
    signedDivisors([8, 9, Swag.S64.Min + 1, -(1_s64 << 62)])
    checkSignedNarrowDivisor([-9, -7, Swag.S64.Min, Swag.S64.Max])

    var bits = 0xA6BF_E452_9584_7356_u64
    for _ in 1024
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
        unsignedDivisors(unsigned)
        signedDivisors(signed)
    }
}
