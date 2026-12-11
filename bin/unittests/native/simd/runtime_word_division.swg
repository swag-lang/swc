#global private

alias U16x16 = #simd [16] u16

#[Swag.NoInline]
func checkUnsigned(divisor: u16)
{
    for block in 4096
    {
        var values: [16] u16
        for index in 16
        {
            values[index] = cast(u16, block * 16 + index)
        }

        let input    = cast(U16x16, values)
        let small    = Swag.vecHalfLo(input)
        let smallDiv = cast([8] u16, small / divisor)
        let smallRem = cast([8] u16, small % divisor)
        let bigDiv   = cast([16] u16, input / divisor)
        let bigRem   = cast([16] u16, input % divisor)
        var packed   = input
        var scalar   = values[15]
        packed, scalar /= divisor
        Swag.require(cast([16] u16, packed) == bigDiv and scalar == bigDiv[15])
        packed         = input
        scalar         = values[15]
        packed, scalar %= divisor
        Swag.require(cast([16] u16, packed) == bigRem and scalar == bigRem[15])
        for index in 16
        {
            let quotient  = values[index] / divisor
            let remainder = values[index] % divisor
            Swag.require(bigDiv[index] == quotient and bigRem[index] == remainder)
            if index < 8
            {
                Swag.require(smallDiv[index] == quotient and smallRem[index] == remainder)
            }
        }
    }
}

#test
{
    for divisor in [1_u16, 2, 3, 7, 14, 255, 257, 32768, 32769, 65535]
    {
        checkUnsigned(divisor)
    }
}

alias S16x16 = #simd [16] s16

#[Swag.NoInline]
func checkSigned(divisor: s16)
{
    for block in 4096
    {
        var values: [16] s16
        for index in 16
        {
            values[index] = cast(s16, cast(s32, block * 16 + index) - 32_768)
        }

        let input    = cast(S16x16, values)
        let small    = Swag.vecHalfLo(input)
        let smallDiv = cast([8] s16, small / divisor)
        let smallRem = cast([8] s16, small % divisor)
        let bigDiv   = cast([16] s16, input / divisor)
        let bigRem   = cast([16] s16, input % divisor)
        var packed   = input
        var scalar   = values[15]
        packed, scalar /= divisor
        Swag.require(cast([16] s16, packed) == bigDiv and scalar == bigDiv[15])
        packed         = input
        scalar         = values[15]
        packed, scalar %= divisor
        Swag.require(cast([16] s16, packed) == bigRem and scalar == bigRem[15])
        for index in 16
        {
            let value     = cast(s32, values[index])
            let actual    = value / cast(s32, divisor)
            let quotient  = actual == 32_768 ? Swag.S16.Min : cast(s16, actual)
            let remainder = cast(s16, value % cast(s32, divisor))
            Swag.require(bigDiv[index] == quotient and bigRem[index] == remainder)
            if index < 8
            {
                Swag.require(smallDiv[index] == quotient and smallRem[index] == remainder)
            }
        }
    }
}

#test
{
    for divisor in [1_s16, -1, 2, -2, 3, -7, 14, -255, 257, 16384, -32767, -32768]
    {
        checkSigned(divisor)
    }
}
