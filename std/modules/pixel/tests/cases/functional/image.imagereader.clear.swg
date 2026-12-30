#global #[Swag.StrictSafety]
using Swag, Core

#test
{
    const Width = 11
    var source, behind, expected: [Width] u32
    var state = 0x9DE25701_u32
    for a in 256
    {
        for x in Width
        {
            state = state * #wrap 1664525 + #wrap 1013904223
            let sourceAlpha = x == 3 ? 0_u32 : (x == 8 ? 255_u32 : cast(u32, a))
            source[x] = (sourceAlpha << 24) | ((state >> 3) & 0xFFFFFF)
            state     = state * #wrap 1664525 + #wrap 1013904223
            behind[x] = (state >> 3) & 0xFFFFFF
        }

        let input  = Slice.asBytes(source)
        let canvas = Slice.asMutableBytes(behind)
        let output = Slice.asMutableBytes(expected)
        for x in Width
        {
            let value = readPixelValue(input[x * 4 until x * 4 + 4], .RGBA8)
            let prior = readPixelValue(canvas[x * 4 until x * 4 + 4], .RGBA8)
            writePixelValue(output[x * 4 until x * 4 + 4], .RGBA8, ImageReader.blendOver(value, prior))
        }

        ImageReader.copyOverTransparentRgba8(input[0 until Width * 4], canvas[0 until Width * 4], Width)
        Swag.require(Slice.equals(output[0 until Width * 4], canvas[0 until Width * 4]))
    }
}
