#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Math

func logarithmToHalf(value: u32)->u32
{
    let mantissa = value & 0x7FF
    let linear   = mantissa < 512 ? 3 * mantissa : mantissa < 1536 ? 4 * mantissa - 512 : 5 * mantissa - 2048
    return Math.min(((value >> 11) << 10) | (linear >> 3), 0x7BFF_u32)
}

func normalizedToHalf(value: u32)->u32
{
    if value == 0xFFFF
    {
        return 0x3C00
    }

    if value < 4
    {
        return value << 8
    }

    let zeros    = Math.leadingZeros(value) - 16
    let mantissa = ((value << (zeros + 1)) & 0xFFFF) >> 6
    return ((14 - zeros) << 10) | mantissa
}

// The vectors convert each of the 65536 samples as the scalar definitions of the ASTC specification do.
#test
{
    for group in 16384_u32
    {
        let first              = group * 4
        let values: Simd.U32x4 = [first, first + 1, first + 2, first + 3]
        let logarithms         = TextureBlocks.astcLogarithmsToHalves(values)
        let normalized         = TextureBlocks.astcNormalizedToHalves(values)
        for lane in 4_u32
        {
            Swag.require(logarithms[lane] == logarithmToHalf(first + lane))
            Swag.require(normalized[lane] == normalizedToHalf(first + lane))
        }
    }
}
