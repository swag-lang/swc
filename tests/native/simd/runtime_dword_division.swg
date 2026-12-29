#global private

alias U32x8 = #simd [8] u32
alias S32x8 = #simd [8] s32

#[Swag.NoInline]
func checkUnsigned(values: [8] u32, divisor: u32)
{
    let wide      = cast(U32x8, values)
    let narrow    = Swag.vecHalfLo(wide)
    let wideDiv   = cast([8] u32, wide / divisor)
    let wideRem   = cast([8] u32, wide % divisor)
    let narrowDiv = cast([4] u32, narrow / divisor)
    let narrowRem = cast([4] u32, narrow % divisor)

    var packed = wide
    var scalar = values[7]
    packed, scalar /= divisor
    Swag.require(cast([8] u32, packed) == wideDiv and scalar == wideDiv[7])
    packed         = wide
    scalar         = values[7]
    packed, scalar %= divisor
    Swag.require(cast([8] u32, packed) == wideRem and scalar == wideRem[7])

    for index in 8
    {
        let quotient  = values[index] / divisor
        let remainder = values[index] % divisor
        Swag.require(wideDiv[index] == quotient and wideRem[index] == remainder)
        if index < 4
        {
            Swag.require(narrowDiv[index] == quotient and narrowRem[index] == remainder)
        }
    }
}

#[Swag.NoInline]
func checkSigned(values: [8] s32, divisor: s32)
{
    let wide    = cast(S32x8, values)
    let wideDiv = cast([8] s32, wide / divisor)
    let wideRem = cast([8] s32, wide % divisor)

    var narrow = Swag.vecHalfLo(wide)
    narrow /= divisor
    let narrowDiv = cast([4] s32, narrow)
    narrow = Swag.vecHalfLo(wide)
    narrow %= divisor
    let narrowRem = cast([4] s32, narrow)

    for index in 8
    {
        let dividend  = cast(s64, values[index])
        let actual    = dividend / cast(s64, divisor)
        let quotient  = actual == 2_147_483_648 ? Swag.S32.Min : cast(s32, actual)
        let remainder = cast(s32, dividend % cast(s64, divisor))
        Swag.require(wideDiv[index] == quotient and wideRem[index] == remainder)
        if index < 4
        {
            Swag.require(narrowDiv[index] == quotient and narrowRem[index] == remainder)
        }
    }
}

#test
{
    for divisor in [1_u32, 2, 3, 7, 65535, 65536, 65537, 0x7FFFFFFF, 0x80000000, 0x80000001, Swag.U32.Max]
    {
        let multiple = (Swag.U32.Max / divisor) * divisor
        checkUnsigned([0_u32, 1, divisor, divisor - 1, multiple - 1, multiple, 0x80000000, Swag.U32.Max], divisor)
    }
}

#test
{
    for divisor in [1_s32, -1, 2, -2, 7, -7, 65537, -65537, Swag.S32.Min, Swag.S32.Max]
    {
        checkSigned([Swag.S32.Min, -1, 0, 1, divisor, -65538, 65538, Swag.S32.Max], divisor)
    }
}

func nextBits(state: *u32)->u32
{
    var bits = deref state
    bits        ^= bits << 13
    bits        ^= bits >> 17
    bits        ^= bits << 5
    deref state = bits
    return bits
}

#test
{
    var state = 0x48C1DD13_u32
    for _ in 4096
    {
        var values: [8] u32
        for index in 8
        {
            values[index] = nextBits(ref state)
        }

        let divisor = nextBits(ref state) | 1
        checkUnsigned(values, divisor)
        checkSigned(cast #bit ([8] s32, cast(U32x8, values)), cast #bit (s32, divisor))
    }
}
