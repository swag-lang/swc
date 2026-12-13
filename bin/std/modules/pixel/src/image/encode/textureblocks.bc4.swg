//! Format: unsigned BC4 block compression.
//! Role: Encodes one channel of one four-by-four block.

#global namespace TextureBlocks

using Core, Core.Math

// Fits the given endpoints using the same interpolation as the decoder.
private func fitBc4!{SHIFT: u32}(pixels: [16] u32, first, second: u8)->{bits: u64, error: s32}
{
    let endpoints: [2] u8 = [first, second]
    var palette:   [8] u8
    alphaPalette(ref palette, endpoints.buffer)

    var result: #returntype
    result.bits = cast(u64, first) | (cast(u64, second) << 8)
    for pixel, texel in pixels
    {
        let red       = cast(s32, (pixel >> SHIFT) & 0xFF)
        var bestError = Swag.S32.Max
        var bestIndex = 0_u64
        for value, index in palette
        {
            let delta = red - value
            let error = delta * delta
            if error < bestError
            {
                bestError = error
                bestIndex = index
            }
        }

        result.error += bestError
        result.bits  |= bestIndex << (16 + 3 * texel)
    }

    return result
}

// Writes the channel at bit offset `SHIFT` as one BC4 block, fitting an eight-value palette and, when there are extremes,
// considering the palette that reserves two entries for 0 and 255.
func encodeBc4Block!{SHIFT: u32}(pixels: [16] u32, target: [*] u8)
{
    var low       = 255_u8
    var high      = 0_u8
    var innerLow  = 255_u8
    var innerHigh = 0_u8
    for pixel in pixels
    {
        let red = cast(u8, (pixel >> SHIFT) & 0xFF)
        low  = Math.min(low, red)
        high = Math.max(high, red)
        if red != 0 and red != 255
        {
            innerLow  = Math.min(innerLow, red)
            innerHigh = Math.max(innerHigh, red)
        }
    }

    var fit = fitBc4!{SHIFT}(pixels, high, low)
    if fit.error and (low == 0 or high == 255) and innerLow <= innerHigh
    {
        let alternate = fitBc4!{SHIFT}(pixels, innerLow, innerHigh)
        if alternate.error < fit.error
        {
            fit = alternate
        }
    }

    for byte in 8
    {
        target[byte] = cast(u8, (fit.bits >> (8 * byte)) & 0xFF)
    }
}
