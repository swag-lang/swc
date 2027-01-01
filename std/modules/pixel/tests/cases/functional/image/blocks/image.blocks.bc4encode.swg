#global #[Swag.StrictSafety]
#global private

using Core

// BC4 preserves scalar coverage and row order on partial blocks. Other channels are discarded.
#test
{
    var image       = Image.create(5, 7, .RGBA8)
    let red: [7] u8 = [0, 0, 85, 85, 170, 170, 255]
    for y in 7
    {
        for x in 5
        {
            let index = (y * 5 + x) * 4
            image.pixels[index]     = red[y]
            image.pixels[index + 1] = 255
            image.pixels[index + 2] = 40
            image.pixels[index + 3] = 80
        }
    }

    let encoded = expect CompressedTextureSource.encode(image, .BC4)
    Swag.require(encoded.format == .BC4 and encoded.isTopDown() and not encoded.hasAlpha)
    Swag.require(encoded.width == 5 and encoded.height == 7 and encoded.data().count == 32)
    let decoded = expect encoded.decode()
    for y in 7
    {
        for x in 5
        {
            let index = (y * 5 + x) * 4
            let value = decoded.pixels[index]
            Swag.require(Math.abs(cast(s32, value) - red[y]) <= 17)
            Swag.require(decoded.pixels[index + 1] == value and decoded.pixels[index + 2] == value)
            Swag.require(decoded.pixels[index + 3] == 255)
        }
    }
}

// Reference search over the decoder's palette. The low three bits
// break ties in favor of the earliest entry.
func scalarFit(palette: u64, value: u32)->u32
{
    var best = Swag.U32.Max
    for code in 8_u32
    {
        let delta = cast(s32, value) - cast(s32, (palette >> (code * 8)) & 255)
        best = Math.min(best, (cast(u32, delta * delta) << 3) | code)
    }

    return best
}

// A constant channel selects index zero even if other channels vary.
// The next block needs both reserved extremes and all six inner codes.
#test
{
    const Values: [8] u8 = [0, 55, 65, 75, 85, 95, 105, 255]
    var pixels: [16] u32
    var bytes:  [8] u8
    for sample in 256
    {
        for index in 16
        {
            pixels[index] = cast(u32, (sample << 16) | index)
        }

        TextureBlocks.encodeBc4Block!{16}(pixels, bytes)
        Swag.require(bytes[0] == sample and bytes[1] == sample)
        for index in 2 until 8
        {
            Swag.require(bytes[index] == 0)
        }
    }

    for index in 16
    {
        pixels[index] = cast(u32, Values[index % 8]) << 8
    }

    TextureBlocks.encodeBc4Block!{8}(pixels, bytes)
    Swag.require(bytes[0] == 55 and bytes[1] == 105)
    let bits = TextureBlocks.loadAlphaBits(bytes) >> 16
    const Codes: [8] u64 = [6, 0, 2, 3, 4, 5, 1, 7]
    for index in 16
    {
        Swag.require(((bits >> (index * 3)) & 7) == Codes[index % 8])
    }
}

// A mixed binary mask has no interior endpoints. The full palette fits
// exactly, with selector zero for 255 and selector one for zero.
#test
{
    var pixels: [16] u32
    var bytes:  [8] u8
    for mask in 1_u32 until 65535
    {
        var expected = 255_u64
        for i in 16_u32
        {
            let code = (mask >> i) & 1
            pixels[i] = code == 0 ? 255 : 0
            expected |= cast(u64, code) << (16 + 3 * i)
        }

        TextureBlocks.encodeBc4Block!{0}(pixels, bytes)
        Swag.require(TextureBlocks.loadAlphaBits(bytes) == expected)
    }
}

// Compare packed selectors against the decoded palette for every offset.
// Shift the endpoints off zero where possible to exercise the SIMD ranking.
#test
{
    var pixels: [16] u32
    var bytes:  [8] u8
    for span in 1_u32 to 253
    {
        let low  = 254_u32 - span
        let palette = TextureBlocks.alphaPalette([254_u8, cast(u8, low), 0, 0, 0, 0, 0, 0])
        for start in 0_u32 to span
        {
            var expected = 254_u64 | (cast(u64, low) << 8)
            for i in 16_u32
            {
                let offset = i == 0 ? 0_u32 : i == 1 ? span : (start + i) % (span + 1)
                pixels[i] = (low + offset) << 8
                expected |= cast(u64, scalarFit(palette, low + offset) & 7) << (16 + 3 * i)
            }

            TextureBlocks.encodeBc4Block!{8}(pixels, bytes)
            Swag.require(TextureBlocks.loadAlphaBits(bytes) == expected)
        }
    }
}

// Exercise the vector loads and every partial column without reading into
// the next row. Gray samples expand to the same value in red and green.
#test
{
    for format in [PixelFormat.Gray8, PixelFormat.RGB8]
    {
        for width in 1_s32 to 33
        {
            var image = Image.create(width, 7, format)
            for ref byte, i in image.pixels
            {
                deref byte = cast(u8, (i * 73 + i / 11) & 255)
            }

            let rgba = image.convertedSamplesTo(.RGBA8)
            for codec in [CompressedTextureFormat.BC4, CompressedTextureFormat.BC5]
            {
                let direct = expect CompressedTextureSource.encode(image, codec)
                let expanded = expect CompressedTextureSource.encode(rgba, codec)
                Swag.require(Slice.equals(direct.data(), expanded.data()))
            }
        }
    }
}

// Compare both palettes when one or both extremes are present. Compute
// endpoints independently of the SIMD masks and keep the first fit on ties.
#test
{
    var pixels: [16] u32
    var bytes:  [8] u8
    for extremes in 1_u32 to 3
    {
        for span in 0_u32 to 253
        {
            let low  = 1_u32 + (253 - span) / 2
            let high = low + span
            for start in 0_u32 to span
            {
                for i in 16_u32
                {
                    pixels[i] = low + (start + i) % (span + 1)
                }

                pixels[0] = low
                pixels[1] = high
                pixels[2] = extremes & 1 ? 0 : low
                pixels[3] = extremes & 2 ? 255 : high
                let first = pixels[2]
                let last  = pixels[3]
                let full  = TextureBlocks.alphaPalette([cast(u8, last), cast(u8, first), 0, 0, 0, 0, 0, 0])
                let inner = TextureBlocks.alphaPalette([cast(u8, low), cast(u8, high), 0, 0, 0, 0, 0, 0])
                var fullBits  = cast(u64, last | (first << 8))
                var innerBits = cast(u64, low | (high << 8))
                var fullError, innerError: u32
                for value, i in pixels
                {
                    let a = scalarFit(full, value)
                    let b = scalarFit(inner, value)
                    fullError  += a >> 3
                    innerError += b >> 3
                    fullBits   |= cast(u64, a & 7) << (16 + 3 * i)
                    innerBits  |= cast(u64, b & 7) << (16 + 3 * i)
                }

                TextureBlocks.encodeBc4Block!{0}(pixels, bytes)
                Swag.require(TextureBlocks.loadAlphaBits(bytes) == (innerError < fullError ? innerBits : fullBits))
            }
        }
    }
}

// Compare complete RGBA runs and runs crossing a row or a partial block
// against the RGB loader. The separate blue plane must follow the same order.
#test
{
    for width in [4, 252, 255, 256, 257, 260, 511, 512]
    {
        var image = Image.create(width, 13, .RGBA8)
        var blue  = Image.create(width, 13, .Gray8)
        for ref value, i in blue.pixels
        {
            deref value = cast(u8, (i * 43 + i / 13) & 255)
            image.pixels[i * 4]     = cast(u8, (i * 7 + i / 17) & 255)
            image.pixels[i * 4 + 1] = cast(u8, (i * 23 + i / 19) & 255)
            image.pixels[i * 4 + 2] = deref value
            image.pixels[i * 4 + 3] = 255
        }

        let rgb = image.convertedSamplesTo(.RGB8)
        let red = expect CompressedTextureSource.encode(image, .BC4)
        let rg  = expect CompressedTextureSource.encode(image, .BC5)
        let planes = expect CompressedTextureSource.encodeNormalPlanes(image)
        let expectedRed  = expect CompressedTextureSource.encode(rgb, .BC4)
        let expectedPair = expect CompressedTextureSource.encode(rgb, .BC5)
        let expectedBlue = expect CompressedTextureSource.encode(blue, .BC4)
        Swag.require(Slice.equals(red.data(), expectedRed.data()))
        Swag.require(Slice.equals(rg.data(), expectedPair.data()))
        Swag.require(Slice.equals(planes.toSlice()[until rg.data().count], expectedPair.data()))
        Swag.require(Slice.equals(planes.toSlice()[rg.data().count to], expectedBlue.data()))
    }
}
