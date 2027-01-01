#global #[Swag.StrictSafety]
#global internal

using Core

// Matches the benchmark's synthetic input, with top-down coordinates and optional cutout.
func syntheticBlocksImage(alpha: bool)->Image
{
    var result = Image.create(128, 128, .RGBA8)
    for y in 128_u32
    {
        for x in 128_u32
        {
            let top   = 127 - y
            let noise = ((x * 37) ^ (top * 71) ^ (x * top * 3)) & 15
            let at    = cast(u64, y * 128 + x) * 4
            result.pixels[at]     = cast(u8, (x / 8 + top / 23 + noise) & 255)
            result.pixels[at + 1] = cast(u8, (top / 7 + x / 19 + 2 * noise) & 255)
            result.pixels[at + 2] = cast(u8, ((x / 13) ^ (top / 11) ^ (noise * 3)) & 255)
            result.pixels[at + 3] = alpha and (x / 17 + top / 19) % 4 == 0 ? 0 : 255
        }
    }

    return result
}

// Two distinct gradients in each block, with optional independent subset alpha.
func partitionBlocksImage(alpha: bool)->Image
{
    var result = Image.create(8, 8, .RGBA8)
    for y in 8_s32
    {
        for x in 8_s32
        {
            let level = cast(u8, (y % 4) * 60 + 10)
            let left  = x % 4 < 2
            let at    = cast(u64, y * 8 + x) * 4
            result.pixels[at]     = left ? level : level / 2
            result.pixels[at + 1] = left ? 250 - level : level / 2
            result.pixels[at + 2] = left ? 30 : 240
            result.pixels[at + 3] = alpha ? (left ? level : 255 - level / 2) : 255
        }
    }

    return result
}

// Color and alpha run in independent directions, with different anchor orientations.
func crossedBlocksImage()->Image
{
    var result = Image.create(8, 8, .RGBA8)
    for y in 8_s32
    {
        for x in 8_s32
        {
            let across = cast(u8, (x % 4) * 70 + 20)
            let down   = cast(u8, (y % 4) * 80 + 10)
            let at     = cast(u64, y * 8 + x) * 4
            result.pixels[at]     = x < 4 ? across : 255 - across
            result.pixels[at + 1] = x < 4 ? 255 - across : across
            result.pixels[at + 2] = across / 2
            result.pixels[at + 3] = y < 4 ? down : 255 - down
        }
    }

    return result
}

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

// Non-aligned edges repeat noisy RGBA texels rather than reading another row.
func noisyAlphaEdgesImage()->Image
{
    var result = Image.create(17, 13, .RGBA8)
    var state  = 173_u32
    for index in result.pixels.count
    {
        state = (state * 251 + 13849) % 65521
        result.pixels[index] = cast(u8, state % 256)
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

// Row of blocks per span. Four texels fix the endpoints (including 0 and 255
// for green), leaving twelve positions to sweep all offsets and ties.
func channelSpanImage()->Image
{
    const Columns = (256 + 11) / 12
    var image = Image.create(Columns * 4, 256 * 4, .RGBA8)
    for span in 256
    {
        for column in Columns
        {
            for i in 16
            {
                // Five is coprime to sixteen. Scatter the four fixed texels
                // across rows and rotate them through every block position.
                let slot   = (5 * i + column) % 16
                let x      = column * 4 + slot % 4
                let y      = span * 4 + slot / 4
                let offset = (y * Columns * 4 + x) * 4
                let sample = i < 4 ? 0 : column * 12 + i - 4
                let value  = sample > span or i == 3 ? span : sample
                image.pixels[offset]     = cast(u8, value)
                image.pixels[offset + 1] = i == 0 ? 0 : i == 1 ? 255 : cast(u8, Math.min(value, 253) + 1)
                image.pixels[offset + 2] = cast(u8, 255 - value)
            }
        }
    }

    return image
}

// Mix narrow and full-range blocks within a workgroup. Exercise every
// starting value for the exact palette, its first inexact span and ties.
func channelEndpointImage()->Image
{
    var image = Image.create(256 * 4, 10 * 4, .RGBA8)
    for row in 10
    {
        for base in 256
        {
            let span = (row + base) % 10
            let low  = Math.min(base, 255 - span)
            for i in 16
            {
                let x = base * 4 + i % 4
                let y = row * 4 + i / 4
                let pos = (y * 256 * 4 + x) * 4
                let value = low + (i + base) % (span + 1)
                image.pixels[pos]     = cast(u8, value)
                image.pixels[pos + 1] = cast(u8, 255 - value)
                image.pixels[pos + 2] = cast(u8, (i * 17 + base) & 255)
            }
        }
    }

    return image
}

func requireChannelBlocks(encoder: *GpuTextureEncoder, image: Image)
    where waits
{
    let red    = expect encoder.encodeBc4(image)
    let rg     = expect encoder.encodeBc5(image)
    let rgb    = expect encoder.encodeNormalPlanes(image)
    let cpuRed = expect CompressedTextureSource.encode(image, .BC4)
    let cpuRg  = expect CompressedTextureSource.encode(image, .BC5)
    let cpuRgb = expect CompressedTextureSource.encodeNormalPlanes(image)
    Swag.require(red.isTopDown() and rg.isTopDown() and not red.hasAlpha and not rg.hasAlpha)
    Swag.require(red.format == .BC4 and rg.format == .BC5)
    Swag.require(Slice.equals(red.data(), cpuRed.data()))
    Swag.require(Slice.equals(rg.data(), cpuRg.data()))
    Swag.require(Slice.equals(rgb.toSlice(), cpuRgb.toSlice()))
}
