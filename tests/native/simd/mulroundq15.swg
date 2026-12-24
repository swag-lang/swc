#global private
using Swag

#[Swag.NoInline]
func roundEight(x, y: #simd [8] s16)->#simd [8] s16 => Swag.vecMulRoundQ15(x, y)

#[Swag.NoInline]
func roundSixteen(x, y: #simd [16] s16)->#simd [16] s16 => Swag.vecMulRoundQ15(x, y)

#test
{
    let samples = cast(#simd [8] s16, [-32768, 32767, -24, -8, 8, 24, 0, 9])
    let scale   = cast(#simd [8] s16, [-32768, 8192, 2048, 2048, 2048, 2048, -32768, 2048])
    let rounded = cast([8] s16, roundEight(samples, scale))
    Swag.require(rounded == [-32768, 8192, -1, 0, 1, 2, 0, 1])
}

#test
{
    var samples: [16] s16
    var factors: [16] s16
    for lane in 16
    {
        samples[lane] = cast(s16, 4095 * cast(s32, lane) - 32001)
        factors[lane] = cast(s16, 32001 - 4095 * cast(s32, lane))
    }

    samples[13] = -32768
    factors[13] = -32768
    let rounded = cast([16] s16, roundSixteen(cast(#simd [16] s16, samples), cast(#simd [16] s16, factors)))
    for lane in 16
    {
        let product  = cast(s32, samples[lane]) * cast(s32, factors[lane])
        let expected = cast #wrap(s16, (product + 16384) >> 15)
        Swag.require(rounded[lane] == expected)
    }
}

#test
{
    const Scale: #simd [8] s16 = [23170, 23170, 23170, 23170, 23170, 23170, 23170, 23170]
    for block in 8192_u32
    {
        var samples: [8] s16
        for lane in 8_u32
        {
            samples[lane] = cast(s16, cast(s32, block * 8 + lane) - 32768)
        }
        let rounded = cast([8] s16, roundEight(cast(#simd [8] s16, samples), Scale))
        for lane in 8_u32
        {
            let expected = (cast(s32, samples[lane]) * 11585 + 8192) >> 14
            Swag.require(rounded[lane] == cast(s16, expected))
        }
    }
}
