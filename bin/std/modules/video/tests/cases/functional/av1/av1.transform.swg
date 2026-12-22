#global private

using Core, Core.Math

// The expected sums come from the reference decoder of the format, run on the same draws.

func checkTransforms!{T}(probe: *Av1Probe, depth: u32)
{
    const Expected: [3, 20] u32 = [
        [0x486223E5, 0x27EFA8C1, 0x8183C2CF, 0x951D51B9, 0xD76556FF, 0x3895A2C2, 0x03FAF26A, 0x6DB6E244,
         0xD8214DD0, 0x08C3935D, 0xB095F758, 0x3E5F6B64, 0x57D0E071, 0x44757449, 0xF2AF5939, 0xF5F61642,
         0x7B335F5A, 0x379C94A0, 0xEEE0A362, 0xC40A9D22],
        [0xB87FBD87, 0x80D9A7BA, 0x8AEA2918, 0x3098ED30, 0x07D8CB9B, 0xD0F662C7, 0xBD0CB0B1, 0x098B5F84,
         0x298E7CF4, 0x941BC915, 0x5BA3AAD0, 0xF938AF16, 0x0370D59C, 0x32233D3C, 0x4A3E1269, 0x78E9DBDC,
         0xFFDA7020, 0xC9707DDD, 0x6F98AF68, 0xF9A2C36D],
        [0x43E1D668, 0x24B79159, 0xB0A50C72, 0x4962FCD7, 0x9E43198F, 0x17F61B67, 0x38D8300D, 0x0C110349,
         0xCAAF787C, 0x06E4C6E7, 0xD4039460, 0x0D9D3147, 0xA914B537, 0x0D2DDBDC, 0x96B702D4, 0x27B1E9F5,
         0x2A549C92, 0xC2F25ACF, 0x58048DE3, 0x93FB8A81]]
    const Stride = 64_u32
    var samples:      Array!{T}
    var coefficients: [1024] s32
    samples.resize(Stride * 64)
    for size in 20_u32
    {
        // The last one is the lossless transform.
        probe.begin("transform", depth, size, 100 + size)
        let lossless    = size == 19
        let transform   = av1Case!{Av1.TransformSize}((lossless ? 0_u32 : size))
        let width       = 1_u32 << Av1.TransformWidthLog2[cast(u32, transform)]
        let height      = 1_u32 << Av1.TransformHeightLog2[cast(u32, transform)]
        let codedWidth  = min(width, 32_u32)
        let codedHeight = min(height, 32_u32)
        let largest     = max(width, height)
        for kind in 16_u32
        {
            if kind and (lossless or largest == 64 or largest == 32 and kind != 9)
            {
                continue
            }

            for 10
            {
                probe.fill!{T}(samples.storage(), Stride * height, depth)
                let columns = cast(u32, probe.between(1, cast(s32, codedWidth)))
                let rows    = cast(u32, probe.between(1, cast(s32, codedHeight)))

                // Larger dense blocks of 12 bits exceed the range the format allows between steps.
                let bits    = cast(u32, probe.between(2, depth == 12 ? 16_s32 : cast(s32, depth) + 7))
                let density = cast(u32, probe.between(1, 8))
                for row in rows
                {
                    for column in columns
                    {
                        let drawn = probe.next()
                        var value = 0_s32
                        if (drawn >> 3) % 8 < density
                        {
                            value = cast(s32, (drawn >> 8) & ((1_u32 << bits) - 1))
                        }

                        coefficients[row * codedWidth + column] = drawn & 1 ? -value : value
                    }
                }

                Av1.addInverseTransform!{T}(samples.storage(), Stride, coefficients.buffer, transform, av1Case!{Av1.TransformType}((kind)), lossless, columns, rows, depth)
                probe.addSamples!{T}(samples.storage(), Stride, Stride, height)
                for value in coefficients
                {
                    Swag.require(value == 0)
                }
            }
        }

        probe.end(Expected[(depth - 8) / 2, size])
    }
}

#test
{
    var probe: Av1Probe
    checkTransforms!{u8}(ref probe, 8)
    checkTransforms!{u16}(ref probe, 10)
    checkTransforms!{u16}(ref probe, 12)
    Swag.require(probe.failed == 0)
}
