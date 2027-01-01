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

// Compare every offset in every span to the decoder palette, including
// repeated entries and distances tied between two palette indices.
#test
{
    for mode in 2
    {
        let inner = mode == 1
        var slot  = 0_u64
        for span in (inner ? 254 : 256)
        {
            var endpoints: [2] u8 = [cast(u8, span), 0]
            if inner
            {
                endpoints = [1, cast(u8, span + 1)]
            }

            let words   = TextureBlocks.alphaPalette([endpoints[0], endpoints[1], 0, 0, 0, 0, 0, 0])
            var palette: [8] u8
            for ref entry, index in palette
            {
                deref entry = cast(u8, (words >> (index * 8)) & 0xFF)
            }

            for value in 0 to span
            {
                var bestError = Swag.S32.Max
                var bestIndex = 0_u64
                for code, index in palette
                {
                    let delta = cast(s32, value) + (inner ? 1 : 0) - code
                    if delta * delta < bestError
                    {
                        bestError = delta * delta
                        bestIndex = index
                    }
                }

                let fit = inner ? TextureBlocks.bc4Fits().inner[slot] : TextureBlocks.bc4Fits().whole[slot]
                Swag.require((fit & 7) == bestIndex and (fit >> 3) == bestError)
                slot += 1
            }
        }
    }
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

// Compare packed selectors against the scalar fit table for every offset.
// Shift the endpoints off zero where possible to exercise the SIMD ranking.
#test
{
    var pixels: [16] u32
    var bytes:  [8] u8
    let fits = TextureBlocks.bc4Fits()
    for span in 1_u32 to 253
    {
        let low  = 254_u32 - span
        let row  = span * (span + 1) / 2
        for start in 0_u32 to span
        {
            var expected = 254_u64 | (cast(u64, low) << 8)
            for i in 16_u32
            {
                let offset = i == 0 ? 0_u32 : i == 1 ? span : (start + i) % (span + 1)
                pixels[i] = (low + offset) << 8
                expected |= cast(u64, fits.whole[row + offset] & 7) << (16 + 3 * i)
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
    let fits = TextureBlocks.bc4Fits()
    var pixels: [16] u32
    var bytes:  [8] u8
    for extremes in 1_u32 to 3
    {
        for span in 0_u32 to 253
        {
            let low  = 1_u32 + (253 - span) / 2
            let high = low + span
            for i in 16_u32
            {
                pixels[i] = low + (i * 73 + span) % (span + 1)
            }

            pixels[0] = low
            pixels[1] = high
            pixels[2] = extremes & 1 ? 0 : low
            pixels[3] = extremes & 2 ? 255 : high
            let first = pixels[2]
            let last  = pixels[3]
            let range = last - first
            let row   = range * (range + 1) / 2
            let inner = span * (span + 1) / 2
            var fullBits  = cast(u64, last | (first << 8))
            var innerBits = cast(u64, low | (high << 8))
            var fullError, innerError: u32
            for value, i in pixels
            {
                let a = fits.whole[row + value - first]
                let b = value == 0 ? 6_u16 : value == 255 ? 7_u16 : fits.inner[inner + value - low]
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
