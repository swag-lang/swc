using Core

func syntheticChromaDds(lumaFirst: bool)->[128 + 9 * 28] u8
{
    var result: #returntype
    Slice.storeAt(result, 0, 0x2053_4444_u32)     // DDS magic.
    Slice.storeAt(result, 4, 124_u32)            // Header size.
    Slice.storeAt(result, 8, 0x100F_u32)         // Caps, width, height, pitch and format.
    Slice.storeAt(result, 12, 9_u32)
    Slice.storeAt(result, 16, 13_u32)
    Slice.storeAt(result, 20, 28_u32)
    Slice.storeAt(result, 76, 32_u32)            // Pixel format record size.
    Slice.storeAt(result, 80, 4_u32)             // FourCC.
    Slice.storeAt(result, 84, lumaFirst ? 0x3259_5559_u32 : 0x5956_5955_u32)
    Slice.storeAt(result, 108, 0x1000_u32)        // Texture.
    for i in 9 * 7
    {
        let at = 128 + i * 4
        let y0 = cast #wrap(u8, 37 + i * 19)
        let y1 = cast #wrap(u8, 119 + i * 71)
        let cb = cast #wrap(u8, 173 + i * 113)
        let cr = cast #wrap(u8, 29 + i * 127)
        result[at]     = lumaFirst ? y0 : cb
        result[at + 1] = lumaFirst ? cb : y0
        result[at + 2] = lumaFirst ? y1 : cr
        result[at + 3] = lumaFirst ? cr : y1
    }
    return result
}
