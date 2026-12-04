#global if #command == Swag.CompilerCommand.Test
#global private

using Core

#test
{
    const Orientations: [4] Jp2Tier1.Orientation = [.LL, .HL, .LH, .HH]
    var values: [4096] s32
    var result: [4096] s32
    for width in [1_u32, 3, 7, 17, 64]
    {
        let height = width == 64 ? 64_u32 : 9_u32
        let area   = width * height
        for index in area
        {
            let magnitude = cast(s32, (index * 341 + (index ^ (index >> 3)) * 29) & 0x7FF)
            values[index] = index % 17 ? (index & 1 ? magnitude : -magnitude) : 0
        }

        for orientation in Orientations
        {
            let encoded  = Jp2Tier1.encodeBlock(values[until area], width, height, orientation)
            let segment  = Jp2Tier1.Segment{encoded.bytes.toSlice(), encoded.passes}
            let segments = [segment]
            expect Jp2Tier1.decodeBlock(result[until area], width, height, orientation, encoded.planes, 0, segments[until 1])
            for index in area
            {
                Swag.require(result[index] / 2 == values[index])
            }
        }
    }
}
