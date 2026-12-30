#global #[Swag.StrictSafety]

#global private

using Core, Core.Math

// The expected sums come from the reference decoder of the format, run on the same draws.

func checkTransforms!{T}(probe: *Av1Probe, depth: u32)
{
    const Expected: [3, 20] u32 = [
        [0xFEB0F677, 0x277CC012, 0xF231BFDF, 0xD5BAF696, 0x35FBA668, 0x03143A25, 0x0B531D93, 0x3D5BD97C,
         0x0B7023A4, 0xE54C191B, 0x6CBCF4BA, 0x7330A142, 0x0FEBDFF6, 0x4D1C11F1, 0xD1730836, 0x4FE5DE4F,
         0x2081C225, 0x69417E8B, 0xB8669AE4, 0x4E5C17E4],
        [0x5E2ACD7E, 0x258B9780, 0x277E31E8, 0x5D07CFA8, 0x66D4183C, 0x52446388, 0x82D5663F, 0xE61C7F67,
         0xF9D2184C, 0xC0847534, 0x4F08AA83, 0x3FD93068, 0xBAEA6061, 0x4DEE7219, 0x83533365, 0xE81A60A5,
         0x7FDE907D, 0x8E27E0AD, 0x2EF66598, 0xF3326797],
        [0x06E4612A, 0x3C5712EB, 0xE0668005, 0x668D1CCF, 0xA0869073, 0x224BD374, 0xBC6E68E9, 0xA5CCBACA,
         0xF54C1B9E, 0x80F69394, 0x1713A54E, 0x6B59EFD4, 0x24100ACA, 0x175B8B50, 0xFE2108EF, 0xE57A0319,
         0xDC4E5D75, 0x818384F2, 0xB51B8C4D, 0xC29F882B]]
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

            for turn in 10_u32
            {
                let picture = samples.toSlice()[until Stride * height]
                probe.fill!{T}(picture.buffer, Stride * height, depth)
                var columns = cast(u32, probe.between(1, cast(s32, codedWidth)))
                var rows    = cast(u32, probe.between(1, cast(s32, codedHeight)))

                // Larger dense blocks exceed the range the format allows between steps, where
                // decoders may differ.
                let bits    = cast(u32, probe.between(2, depth == 12 ? 16_s32 : 11_s32))
                let density = cast(u32, probe.between(1, 8))
                if turn % 5 == 4
                {
                    columns = 1
                    rows    = 1
                }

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

                Av1.addInverseTransform!{T}(picture.buffer, Stride, coefficients.buffer, transform, av1Case!{Av1.TransformType}((kind)), lossless, columns, rows, depth)
                probe.addSamples!{T}(picture.buffer, Stride, Stride, height)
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
