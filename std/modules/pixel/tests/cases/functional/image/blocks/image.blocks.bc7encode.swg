#global #[Swag.StrictSafety]
#global private

using Swag, Core

// Returns an RGBA8 image of smooth color and alpha gradients with a few hard edges, `width` by
// `height`, whose texel at row `y` of the buffer (bottom first) depends on its position.
func gradientImage(width, height: s32)->Image
{
    var result = Image.create(width, height, .RGBA8)
    let texels = result.pixels.toSlice()
    for y in height
    {
        for x in width
        {
            let index = cast(u64, y * width + x) * 4
            texels[index]     = cast(u8, (x * 255) / Math.max(width - 1, 1))
            texels[index + 1] = cast(u8, (y * 255) / Math.max(height - 1, 1))
            texels[index + 2] = (x / 9 + y / 7) % 2 ? 200 : 40
            texels[index + 3] = cast(u8, 255 - (x + y) * 2 % 256)
        }
    }

    return result
}

// Returns the peak signal-to-noise ratio of `decoded` against `source`, over every channel.
func psnr(source, decoded: Image)->f64
{
    Swag.require(source.width == decoded.width and source.height == decoded.height)
    var squared = 0_f64
    let count   = source.pixels.count
    for index in count
    {
        let delta = cast(f64, source.pixels[index]) - cast(f64, decoded.pixels[index])
        squared += delta * delta
    }

    if squared == 0
    {
        return 99
    }

    return 10 * Math.log10(255 * 255 / (squared / cast(f64, count)))
}

// Returns the BC7 mode of the block at `block` of `blocks`: the number of zero bits before the
// first set one.
func blockMode(blocks: [..] const u8, block: u64)->u32
{
    let first = blocks[block * 16]
    Swag.require(first != 0, "no block uses the reserved mode")
    return Math.trailingZeros(cast(u32, first))
}

// Returns an RGBA8 image of `width` by `height` filled by `texel(x, y, rgba)`, with `y` counted
// from the top.
func makeImage(width, height: s32, texel: func(s32, s32, *[4] u8))->Image
{
    var result = Image.create(width, height, .RGBA8)
    let texels = result.pixels.toSlice()
    for y in height
    {
        for x in width
        {
            var rgba: [4] u8
            texel(x, y, ref rgba)
            Slice.copy(texels[cast(u64, (height - 1 - y) * width + x) * 4 until cast(u64, (height - 1 - y) * width + x) * 4 + 4], rgba[0 until 4])
        }
    }

    return result
}

// An RGBA image whose sides are not multiples of four encodes to BC7 blocks, top row of blocks
// first, in the modes the encoder writes, that decode back close to the source in the same
// orientation.
#test
{
    let image   = gradientImage(67, 33)
    let encoded = expect CompressedTextureSource.encode(image, .BC7)
    Swag.require(encoded.format == .BC7 and encoded.width == 67 and encoded.height == 33 and encoded.hasAlpha)
    Swag.require(encoded.isTopDown() and encoded.data().count == 17 * 9 * 16)
    for block in 17 * 9
    {
        let mode = blockMode(encoded.data(), block)
        Swag.require(mode == 1 or mode == 3 or mode == 5 or mode == 6 or mode == 7)
    }

    let decoded = expect encoded.decode()
    Swag.require(decoded.pixelFormat == .RGBA8)
    Swag.require(psnr(image, decoded) > 40)
}

// Opaque blocks made of two gradients that no single line of colors holds, one in each subset of
// a partition, encode in a two-subset mode close to the source, and stay opaque.
#test
{
    func twoGradients(x, y: s32, rgba: *[4] u8)
    {
        // The left half of each block runs red to green, the right half blue to white.
        let step = cast(u8, (y % 4) * 60 + 10)
        if x % 4 < 2
        {
            deref rgba = [step, 250 - step, 30, 255]
        }
        else
        {
            deref rgba = [step / 2, step / 2, 240, 255]
        }
    }

    let image   = makeImage(260, 8, ref twoGradients)
    let encoded = expect CompressedTextureSource.encode(image, .BC7)
    Swag.require(encoded.data().count == 130 * 16)
    for block in 130
    {
        let start = block * 16
        Swag.require(Hash.xxHash64(encoded.data()[start until start + 16]) == 15579781326189887197_u64)
        let mode = blockMode(encoded.data(), block)
        Swag.require(mode == 1 or mode == 3, "a two-subset opaque mode")
    }

    let decoded = expect encoded.decode()
    Swag.require(psnr(image, decoded) > 40)
    for index in 260 * 8
    {
        Swag.require(decoded.pixels[index * 4 + 3] == 255)
    }
}

// A difference in the last byte alone must invalidate the preceding block.
#test
{
    var image = Image.create(8, 4, .RGBA8)
    Slice.fill(image.pixels.toSlice(), 255)
    image.pixels[7 * 4 + 3] = 0
    let encoded = expect CompressedTextureSource.encode(image, .BC7)
    let decoded = expect encoded.decode()
    Swag.require(decoded.pixels[3 * 4 + 3] == 255 and decoded.pixels[7 * 4 + 3] <= 1)
}

// Blocks whose alpha varies apart from their colors encode with a separate line of alpha or two
// lines of RGBA colors, close to the source.
#test
{
    func crossedRamps(x, y: s32, rgba: *[4] u8)
    {
        // Color runs along the rows of a block, alpha down its columns.
        let across = cast(u8, (x % 4) * 70 + 20)
        let down   = cast(u8, (y % 4) * 80 + 10)
        deref rgba = [across, 255 - across, across / 2, down]
    }

    let image   = makeImage(8, 8, ref crossedRamps)
    let encoded = expect CompressedTextureSource.encode(image, .BC7)
    Swag.require(Hash.xxHash64(encoded.data()[0 until 16]) == 7750436750708246703_u64)
    for block in 4
    {
        let mode = blockMode(encoded.data(), block)
        Swag.require(mode == 5 or mode == 7, "a mode for alpha apart from color")
    }

    let decoded = expect encoded.decode()
    Swag.require(psnr(image, decoded) > 40)
}

// A block of one color decodes within one code of it, and RGB images encode as opaque blocks.
#test
{
    var image  = Image.create(8, 4, .RGB8)
    let texels = image.pixels.toSlice()
    for index in 32
    {
        texels[index * 3]     = 13
        texels[index * 3 + 1] = 128
        texels[index * 3 + 2] = 250
    }

    let encoded = expect CompressedTextureSource.encode(image, .BC7)
    let decoded = expect encoded.decode()
    for index in 32
    {
        let pixel = decoded.pixels.toSlice()[index * 4 until index * 4 + 4]
        Swag.require(Math.abs(cast(s32, pixel[0]) - 13) <= 1 and Math.abs(cast(s32, pixel[1]) - 128) <= 1)
        Swag.require(Math.abs(cast(s32, pixel[2]) - 250) <= 1 and pixel[3] == 255)
    }
}

// An unsupported output format fails before encoding.
#test
{
    requireError(try CompressedTextureSource.encode(gradientImage(4, 4), .BC3), Errors.UnsupportedFormatError)
}

// Compare every possible cluster split against a full sort by distance then partition.
// This includes equal distances at the shortlist boundary and complementary splits.
#test
{
    for split in 65536
    {
        var ranked: [64] u32
        for partition in 64
        {
            let differ = Math.countOnes(cast(u16, split) ^ TextureBlocks.Bc7PartitionMasks[partition])
            let misses = Math.min(differ, 16 - differ)
            ranked[partition] = cast(u32, misses * 64 + partition)
        }

        Slice.sort(ranked[0 to])
        let actual = TextureBlocks.closestPartitions(cast(u16, split))
        for partition, index in actual
        {
            Swag.require(partition == cast(s32, ranked[index] % 64))
        }
    }
}

// Quarter steps sample every endpoint decision boundary and the intervals
// on either side. Exhaustive search keeps the first code on an exact tie.
#test
{
    for bits in 5_s32 to 8
    {
        for bit in -1_s32 to 1
        {
            if bits == 8 and bit >= 0
            {
                continue
            }

            for step in 0 to 1020
            {
                let value = cast(f32, step) / 4
                var best  = Swag.F32.Max
                var code  = 0
                for candidate in 0_s32 until (1 << bits)
                {
                    let decoded = TextureBlocks.expandBc7Code(candidate, bits, bit)
                    let delta   = cast(f32, decoded) - value
                    if delta * delta < best
                    {
                        code = candidate
                        best = delta * delta
                    }
                }

                var codes: [4] s32
                let error = TextureBlocks.quantizeBc7Channels!{0, 1}([value, 0, 0, 0], bits, bit, ref codes)
                Swag.require(codes[0] == code and error == best)
            }
        }
    }
}

// The two parities of the high endpoint of this block are a near tie, which one rounding decides.
// The same bytes come out of every build configuration.
#test
{
    func ramp(x, y: s32, rgba: *[4] u8)
    {
        discard x
        let row = cast(u8, y)
        deref rgba = [3 - row, 252 + row, cast(u8, 14 - y * 4), cast(u8, 41 - y * 12)]
    }

    let image   = makeImage(4, 4, ref ramp)
    let encoded = expect CompressedTextureSource.encode(image, .BC7)
    let expected: [16] u8 = [0xC0, 0x00, 0xC0, 0xFF, 0x3F, 0x04, 0x28, 0x03, 0x00, 0x00, 0x55, 0x55, 0xAA, 0xAA, 0xFF, 0xFF]
    Swag.require(encoded.data() == expected)
}

// The second square rounds before addition. Fusing it with the addition
// changes the low bit of the endpoint error in Release builds.
#test
{
    var codes:  [4] s32
    let values: [4] f32 = [199.281494140625, 101.11, 0, 0]
    let error = TextureBlocks.quantizeBc7Channels!{0, 2}(values, 7, 1, ref codes)
    Swag.require(codes[0] == 99 and codes[1] == 50)
    Swag.require(cast #bit (u32, error) == 1035669500)
}

// Compare four-way palette selection with scalar interpolation and a strict
// first-minimum search, including inactive channels and equal endpoints.
func checkShortPalette!{FIRST: s32, COUNT: s32, BITS: s32}()
{
    var block: TextureBlocks.Bc7Block
    for ref channel, index in block.texels
    {
        deref channel = cast(s32, (index * 197 + 29) % 256)
    }

    const Mask = 0xD6B5_u16
    let weights = TextureBlocks.bc7EncodeWeights(BITS)
    for trial in 0_s32 until 33
    {
        var endpoints: TextureBlocks.Bc7Endpoints
        endpoints.lowBit  = -1
        endpoints.highBit = -1
        for channel in 0_s32 until 4
        {
            endpoints.low[channel]  = (trial * 13 + channel * 73) % 256
            endpoints.high[channel] = trial == 0 ? endpoints.low[channel] : 255 - endpoints.low[channel]
        }

        var indices: [16] s32
        let actual = block.index!{FIRST, COUNT, BITS}(Mask, endpoints, 8, ref indices)
        var total  = 0
        for texel in 0_s32 until 16 where Mask & (1_u16 << texel)
        {
            var best     = Swag.S32.Max
            var selected = 0
            for index in 0_s32 until (1 << BITS)
            {
                var error = 0
                for channel in FIRST until FIRST + COUNT
                {
                    let weight = weights[index]
                    let value  = (endpoints.low[channel] * (64 - weight) + endpoints.high[channel] * weight + 32) >> 6
                    let delta  = value - block.texels[texel * 4 + channel]
                    error += delta * delta
                }

                if error < best
                {
                    best     = error
                    selected = index
                }
            }

            Swag.require(indices[texel] == selected)
            total += best
        }

        Swag.require(actual == total)
    }
}

#test
{
    checkShortPalette!{0, 3, 2}()
    checkShortPalette!{0, 3, 3}()
    checkShortPalette!{0, 4, 2}()
    checkShortPalette!{3, 1, 2}()
}

// The parity bits lie on opposite sides of the 64-bit boundary. The first
// index has only three bits, then each index occupies one complete nibble.
#test
{
    var block: TextureBlocks.Bc7Candidate
    block.mode            = 6
    block.subsets[0].low  = [127, 1, 69, 85]
    block.subsets[0].high = [4, 64, 16, 115]
    block.indices         = [7, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
    for parity in 0_s32 until 2
    {
        block.subsets[0].lowBit  = parity
        block.subsets[0].highBit = 1 - parity
        var actual: [16] u8
        TextureBlocks.writeBc7Block(block, actual)
        var expected: [16] u8 = [0xC0, 0x3F, 0x21, 0, 0x2C, 0x42, 0xAA, 0x73,
                                 0x1F, 0x32, 0x54, 0x76, 0x98, 0xBA, 0xDC, 0xFE]
        if parity
        {
            expected[7] = 0xF3
            expected[8] = 0x1E
        }

        Swag.require(actual == expected)
    }
}
