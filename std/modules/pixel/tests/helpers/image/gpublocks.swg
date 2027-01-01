#global #[Swag.StrictSafety]
#global internal

using Core

// A fixed multicolored image with opaque texels, without repeated blocks.
func noisyBlocksImage()->Image
{
    var result = Image.create(16, 16, .RGBA8)
    var state  = 1_u32
    for pixel in 256
    {
        for channel in 3
        {
            state = (state * 251 + 13849) % 65521
            result.pixels[pixel * 4 + channel] = cast(u8, state % 256)
        }

        result.pixels[pixel * 4 + 3] = 255
    }

    return result
}

// Returns blocks that lie on one line of colors each, with an alpha that is full, null or neither by columns of blocks,
// and texels to repeat at the edges.
func lineBlocksImage(width, height: s32)->Image
{
    var result = Image.create(width, height, .RGBA8)
    let texels = result.pixels.toSlice()
    for y in height
    {
        for x in width
        {
            let at    = cast(u64, y * width + x) * 4
            let top   = height - 1 - y     // The blocks start at the top.
            let step  = x % 4 + top % 4
            let level = cast(u8, 20 + (x / 4 * 13 + top / 4 * 7) % 150 + step * 9)
            texels[at]     = level
            texels[at + 1] = level / 2
            texels[at + 2] = 255 - level
            switch x / 4 % 3
            {
            case 0:  texels[at + 3] = 255
            case 1:  texels[at + 3] = 0
            default: texels[at + 3] = level
            }
        }
    }

    return result
}

// Checks that every decoded sample is close to its source, and exact where a block is opaque or clear.
func requireLineBlocks(source: *const Image, blocks: *const CompressedTextureSource)
{
    Swag.require(blocks.format == .BC7 and blocks.isTopDown())
    let decoded = expect blocks.decode()
    Swag.require(decoded.width == source.width and decoded.height == source.height)
    for sample, index in source.pixels
    {
        let error = Math.abs(cast(s32, sample) - cast(s32, decoded.pixels[index]))
        let exact = index % 4 == 3 and (sample == 0 or sample == 255)
        Swag.require(error <= (exact ? 0 : 6), Format.toString("sample % is off by %", index, error))
    }
}
