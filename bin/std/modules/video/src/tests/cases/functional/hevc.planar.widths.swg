#global private

using Core, Video

func planarSample(column, row: s32, maximum: u32)->u16
{
    if column % 11 == 0
    {
        return cast(u16, maximum)
    }

    return cast(u16, cast(u32, column * 73 + row * 293) & maximum)
}

#test
{
    const Widths: [12] s32 = [15, 16, 17, 31, 32, 33, 47, 48, 49, 63, 64, 65]
    const Depths: [3] u32  = [8, 10, 12]
    for depth in Depths
    {
        var source: Hevc.Frame
        var sequence = Hevc.Sps{width: 80, height: 6, subWidthC: 1, subHeightC: 1, cropLeft: 1, cropTop: 1, bitDepthLuma: depth}
        source.prepare(ref sequence, monochrome: true)
        let maximum  = (1_u32 << depth) - 1
        let shift    = depth - 8
        let rounding = shift ? 1_u32 << (shift - 1) : 0_u32
        for row in 6
        {
            let line = source.lumaAtMutable(0, cast(s32, row))
            for column in 80
            {
                line[column] = planarSample(cast(s32, column), cast(s32, row), maximum)
            }
        }

        for width in Widths
        {
            var target: PlanarFrame
            target.resize(width + 5, 4, chromaShift: 0)
            Memory.set(target.luma.storage(), 0xA7, target.luma.count)
            source.writePlanarRegion(ref target, 3, 1, 2, 1, width, 2)
            for row in target.height
            {
                for column in target.width
                {
                    var expected = 0xA7_u8
                    if row >= 1 and row < 3 and column >= 3 and column < width + 3
                    {
                        let sample = cast(u32, planarSample(column, row + 1, maximum))
                        expected = cast(u8, Math.min(sample + rounding, maximum) >> shift)
                    }

                    Swag.require(target.luma[cast(u64, row * target.width + column)] == expected)
                }
            }
        }
    }
}
