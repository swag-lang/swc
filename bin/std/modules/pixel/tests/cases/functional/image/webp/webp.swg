using Swag, Core

// Short opaque literals use the packed prefix table and longer ones retain both tree codes.
#test
{
    const Lengths: [10] u32 = [1, 2, 3, 4, 5, 6, 7, 8, 9, 9]
    var group: Webp.LosslessHuffmanGroup
    expect group.trees[Webp.LOSSLESS_HUFF_RED].build(Lengths)
    expect group.trees[Webp.LOSSLESS_HUFF_BLUE].build(Lengths)
    expect group.trees[Webp.LOSSLESS_HUFF_ALPHA].buildSimple(1, [255_u32, 0], 256)
    group.buildLiteralTable()
    Swag.require(group.literalTable.count == 256 and group.literalTable[255] == 0)

    for red in Lengths.count
    {
        for blue in Lengths.count
        {
            var writer: Webp.EncodeBitWriter
            let redBits  = Lengths[red]
            let blueBits = Lengths[blue]
            writer.writeHuffman((1_u32 << redBits) - 2 + cast(u32, red == 9), redBits)
            writer.writeHuffman((1_u32 << blueBits) - 2 + cast(u32, blue == 9), blueBits)
            writer.writeBits(19, 5)
            writer.finish()

            let data   = cast([*] const u8, writer.bytes.storage())
            var reader = Webp.LosslessBitReader{ptr: data, last: data + writer.bytes.count}
            reader.refill()
            let decoded = expect group.readLiteral(ref reader, 23)
            let color   = 0xFF001700_u32 | cast(u32, red) | (cast(u32, blue) << 16)
            Swag.require(decoded == color)
            let suffix = expect reader.read(5)
            Swag.require(suffix == 19)
        }
    }
}

// VP8L predictor tiles retain channel wrapping, edge handling and all predictor modes.
#test
{
    const Expected: [14] u64 = [
        0xFAE4AEBE82478458, 0x71D49ACE9BEF4DB4, 0x31594F33F04179F1, 0xF069DD1AC7A05EE4,
        0x01A164CB662FD039, 0x9795408988CC2BF4, 0xFBA9719A69AC2A4A, 0x212E3A152D9C65CC,
        0xC70E1B5E90C87493, 0xBC015A3733E8BCF3, 0x76D6355E2A138697, 0x7E360AD48D2D91F4,
        0x8594343A78099043, 0x2BD81272494568BB]
    for mode in Expected.count
    {
        var transform = Webp.LosslessTransform{oldWidth: 9, bits: 3}
        transform.pixels.resize(16)
        for tile in 4
        {
            transform.pixels[tile * 4 + 1] = cast(u8, ((mode + tile) % Expected.count))
        }

        var pixels: Array!{u8}
        pixels.resize(324)
        for i in pixels.count
        {
            pixels[i] = cast(u8, ((i * 29 + (i / 4) * 17 + i / 2) % 256))
        }

        Webp.losslessInversePredictor(ref transform, ref pixels, 9)
        Swag.require(Hash.Crc64.compute(pixels.toSlice()) == Expected[mode])
    }
}

// VP8L matches can repeat an overlapping source before reaching the end of the run.
#test
{
    const Guard = 0xAF265B3D_u32
    var pixels: [80] u32
    for distance in [1_u64, 2, 3, 5, 13]
    {
        for length in [1_u64, 7, 8, 9, 11, 16, 31, 60]
        {
            for i in distance
            {
                pixels[i] = (cast(u32, i) + 1) * 0x01030609_u32
            }

            pixels[distance + length] = Guard
            Webp.losslessCopyRun(ref pixels[distance], distance, length)
            for i in length
            {
                Swag.require(pixels[distance + i] == pixels[i % distance])
            }

            Swag.require(pixels[distance + length] == Guard)
        }
    }
}

// VP8L reads arbitrary field widths across the wide-refill boundary and the final byte.
#test
{
    const Data   = [0x6B_u8, 0x20, 0x9D, 0xF4, 0x12, 0x34, 0xC7, 0x80, 0x45, 0xBA, 0x0D, 0xE5, 0x60, 0x9F, 0xE0, 0x73]
    const Counts = [3_u32, 11, 32, 14, 32, 26, 10]
    const Fields = [3_u32, 0x40D, 0xD04BD274, 0x31C, 0x50DBA458, 0x209F60E, 0x1CF]
    let data   = cast([*] const u8, ref Data[0])
    var reader = Webp.LosslessBitReader{ptr: data, last: data + Data.count}
    for i in Counts.count
    {
        let value = expect reader.read(Counts[i])
        Swag.require(value == Fields[i])
    }

    var error: Swag.Error
    discard catch reader.read(1) into error
    Swag.require(error.value() != null)
}

// Wide refills preserve the arithmetic state and stop at every partition boundary.
#test
{
    const Data          = [0x73_u8, 0xE1, 0x0F, 0x29, 0x94, 0x55, 0x20, 0xDB, 0x42, 0x61, 0xD7, 0x13, 0x06, 0xFE, 0x67, 0xCA]
    const Probabilities = [0_u8, 255, 157, 128, 2, 46, 250, 112, 76]
    const Checkpoints   = [{bytes: 0_u32, bits: 0, code: 0_u64},
                           {bytes: 1_u32, bits: 4, code: 0x9_u64},
                           {bytes: 7_u32, bits: 94, code: 0x6E33129CDC6F551B_u64},
                           {bytes: 8_u32, bits: 111, code: 0x2539B8DEAA37B8C4_u64},
                           {bytes: 9_u32, bits: 118, code: 0x9CDC6F551BDC6236_u64},
                           {bytes: 14_u32, bits: 193, code: 0x6EF73389C6AF71BB_u64},
                           {bytes: 15_u32, bits: 213, code: 0x389C6AF71BBDCEE2_u64},
                           {bytes: 16_u32, bits: 217, code: 0x89C6AF71BBDCEE26_u64}]
    for checkpoint in Checkpoints
    {
        var partition: Webp.Vp8Partition
        partition.init(ref Data[0], checkpoint.bytes)
        var bits: s32
        var code: u64
        for i in 256
        {
            let bit = partition.readBit(Probabilities[i % Probabilities.count])
            if partition.unexpectedEnd
            {
                break
            }

            code = (code << 1) | cast(u64, bit)
            bits += 1
        }

        Swag.require(partition.unexpectedEnd)
        Swag.require(bits == checkpoint.bits)
        Swag.require(code == checkpoint.code)
    }
}

// Canonical byte literals must work for every bit alignment and leave the following field unread.
#test
{
    func check!{CHANNELS: u32}(source: [*] const u8, shift, color: u32)
    {
        const Count = 23_u32
        const Guard = 0xE2A76D61_u32
        var actual: [Count + 2] u32
        actual[0]         = Guard
        actual[Count + 1] = Guard

        var reader    = Webp.LosslessBitReader{ptr: source, last: source + 112}
        var reference = reader
        discard expect reader.read(shift)
        discard expect reference.read(shift)
        let decoded = Webp.losslessDecodeByteLiterals!{CHANNELS}(ref reader, ref actual[1], Count, color)
        Swag.require(decoded)

        for i in Count
        {
            let code = expect reference.read(8 * CHANNELS)
            var rgba = color | (cast(u32, Webp.losslessReverseByte(cast(u8, (code & 0xFF)))) << 8)
            #static if CHANNELS >= 3
            {
                rgba |= Webp.losslessReverseByte(cast(u8, ((code >> 8) & 0xFF)))
                rgba |= cast(u32, Webp.losslessReverseByte(cast(u8, ((code >> 16) & 0xFF)))) << 16
            }

            #static if CHANNELS == 4
            {
                rgba |= cast(u32, Webp.losslessReverseByte(cast(u8, (code >> 24)))) << 24
            }

            Swag.require(actual[i + 1] == rgba)
        }

        Swag.require(actual[0] == Guard and actual[Count + 1] == Guard)
        let suffix         = expect reader.read(13)
        let expectedSuffix = expect reference.read(13)
        Swag.require(suffix == expectedSuffix)

        var short = Webp.LosslessBitReader{ptr: source, last: source + Count * CHANNELS - 1}
        discard expect short.read(shift)
        let saved  = short
        let danger = Webp.losslessDecodeByteLiterals!{CHANNELS}(ref short, ref actual[1], Count, color)
        Swag.require(not danger)
        Swag.require(short.ptr == saved.ptr and short.nBits == saved.nBits and short.bits == saved.bits)
    }

    var source: [112] u8
    for i in source.count
    {
        source[i] = cast(u8, ((i * 173 + 19) & 0xFF))
    }

    for shift in 8_u32
    {
        check!{1}(ref source[0], shift, 0xA042000F)
        check!{3}(ref source[0], shift, 0xA0000000)
        check!{4}(ref source[0], shift, 0)
    }
}

// The coefficient sign path matches the probability-half reader across refill and EOF boundaries.
#test
{
    const Data  = [0xE2_u8, 0x17, 0x98, 0x63, 0xCA, 0x01, 0x54, 0x7F, 0x61, 0xB3, 0x92, 0xFE, 0x88, 0x47, 0x13, 0xB2]
    const Value = 73

    for size in [1_u32, 7, 8, 9, 15, 16]
    {
        var reference, faster: Webp.Vp8Partition
        reference.init(ref Data[0], size)
        faster.init(ref Data[0], size)
        for index in 256
        {
            let magnitudeProbability = cast(u8, ((index * 29) & 0xFF))
            let referenceMagnitude   = reference.readBit(magnitudeProbability)
            let fasterMagnitude      = faster.readBit(magnitudeProbability)
            Swag.require(referenceMagnitude == fasterMagnitude)

            let negative    = reference.readBit(Webp.VP8_UNIFORM_PROB)
            let signedValue = faster.readCoefficientSign(Value)
            Swag.require(signedValue == (negative ? -Value : Value))
            Swag.require(reference.rangeM1 == faster.rangeM1)
            Swag.require(reference.bits == faster.bits and reference.bitCount == faster.bitCount)
            Swag.require(reference.offset == faster.offset and reference.unexpectedEnd == faster.unexpectedEnd)
            if reference.unexpectedEnd
            {
                break
            }
        }

        Swag.require(reference.unexpectedEnd)
    }
}

// The DC-only inverse transform clips each block pixel without touching its neighbours.
#test
{
    var input   = [0_u8]
    var decoder = Webp.Vp8Decoder{source: ref input[0]}
    for coefficient in [-32768_s32, -2048, -1025, -9, -4, 0, 3, 4, 9, 1024, 2048, 32767]
    {
        decoder.coeff[0] = cast(s16, coefficient)
        let dc = (coefficient + 4) >> 3
        for x in 29_s32
        {
            for row in 4_s32
            {
                for column in 32_s32
                {
                    decoder.ybr[22 + row][column] = cast(u8, ((row * 61 + column * 37 + x * 11) & 255))
                }
            }

            Webp.vp8InverseDct4Dc(ref decoder, 22, x, 0)
            for row in 4_s32
            {
                for column in 32_s32
                {
                    let original = (row * 61 + column * 37 + x * 11) & 255
                    let expected = column >= x and column < x + 4 ? Math.clamp(original + dc, 0, 255) : original
                    Swag.require(decoder.ybr[22 + row][column] == expected)
                }
            }
        }
    }
}

func webpExpectedChannel(value: s32)->u8 => cast(u8, Math.clamp(value, 0, 255))

func webpMultiplyHigh(value, coefficient: s32)->s32 => (value * coefficient) >> 8

// Restore raw alpha with each predictor across short rows, vectors, and odd tails.
#test
{
    const Height = 3
    for width in [1, 15, 17, 33]
    {
        let pixels = width * Height
        var expected: [33 * Height] u8
        for i in pixels
        {
            expected[i] = cast #wrap(u8, (i * 57 + (i / width) * 92))
        }

        for filter in 4
        {
            var payload: [1 + 33 * Height] u8
            payload[0] = cast(u8, filter * 4)
            for i in pixels
            {
                var prediction: s32
                if filter and i
                {
                    if i < width or (filter == 1 and i % width)
                    {
                        prediction = expected[i - 1]
                    }
                    else if filter == 2 or i % width == 0
                    {
                        prediction = expected[i - width]
                    }
                    else
                    {
                        prediction = Math.clamp(cast(s32, expected[i - 1]) + expected[i - width] - expected[i - width - 1], 0, 255)
                    }
                }

                payload[i + 1] = cast #wrap(u8, (cast(s32, expected[i]) - prediction))
            }

            let container = Webp.Container{alpha: {data: ref payload[0], size: cast(u32, pixels + 1)}}
            var storage: Array!{u8}
            let decoded   = unwrap (expect Webp.vp8DecodeAlpha(container, width, Height, ref storage))
            for i in pixels
            {
                Swag.require(decoded[i] == expected[i])
            }
        }
    }
}

// The odd-sized VP8 image crosses two reconstruction window shifts and a partial final row.
#test
{
    let image = expect Image.load(getTestFixturePath("vp8-row-window.webp"))
    Swag.require(image.width == 37 and image.height == 257 and image.pixelFormat == .RGBA8)
    Swag.require(Hash.Crc64.compute(image.pixels.toSlice()) == 12124014753732212138_u64)
}

// Two damaged bytes dequantize a coefficient past 16 bits, which the format does not forbid.
#test
{
    var bytes = expect File.readAllBytes(getTestFixturePath("vp8-row-window.webp"))
    bytes[115]  = 10
    bytes[1116] = 28
    let image = expect Image.decode("damaged.webp", bytes.toSlice())
    Swag.require(image.width == 37 and image.height == 257 and image.pixelFormat == .RGBA8)
}

// The transform of the DC coefficients accepts every stored value and wraps its results.
#test
{
    var input   = [0_u8]
    var decoder = Webp.Vp8Decoder{source: ref input[0], header: {width: 16, height: 16}, mbWidth: 1, mbHeight: 1}
    for i in 16
    {
        decoder.coeff[Webp.VP8_WHT_COEFF_BASE + i] = Swag.S16.Max
    }

    // (16 * 32767 + 3) >> 3 is 65534.
    Webp.vp8InverseWht(ref decoder)
    Swag.require(decoder.coeff[0] == -2)
    for i in 1 until 16
    {
        Swag.require(decoder.coeff[i * 16] == 0)
    }
}

// Packed conversion and its odd tail keep scalar rounding, clipping, and alpha.
#test
{
    const Width  = 33_s32
    const Height = 3_s32
    var input   = [0_u8]
    var decoder = Webp.Vp8Decoder{source: ref input[0], header: {width: Width, height: Height}, mbWidth: 3, mbHeight: 1}
    Webp.vp8AllocatePlanes(ref decoder, 1)

    var alpha: Array!{u8}
    alpha.resize(Width * Height)
    for row in Height
    {
        for x in Width
        {
            decoder.y[row * decoder.yStride + x] = x % 3 == 0 ? 255 : cast(u8, ((row * 23 + x * 17) % 256))
            alpha[row * Width + x] = cast(u8, ((row * 13 + x * 7) % 256))
        }

        for x in (Width + 1) / 2
        {
            decoder.cb[(row / 2) * decoder.cStride + x] = x % 3 == 0 ? 255 : cast(u8, ((x * 19) % 256))
            decoder.cr[(row / 2) * decoder.cStride + x] = cast(u8, ((x * 29) % 256))
        }
    }

    var opaque: Image
    opaque.init(Width, Height, .RGBA8)
    var rgba: Image
    rgba.init(Width, Height, .RGBA8)
    opaque.allocPixels()
    Webp.vp8WriteRgbaRow(ref decoder, null, ref opaque, 0, 0)
    rgba.allocPixels()
    Webp.vp8WriteRgbaRow(ref decoder, alpha.buffer, ref rgba, 0, 0)
    for row in Height
    {
        for x in Width
        {
            let yValue  = cast(s32, decoder.y[row * decoder.yStride + x])
            let cbValue = cast(s32, decoder.cb[(row / 2) * decoder.cStride + x / 2])
            let crValue = cast(s32, decoder.cr[(row / 2) * decoder.cStride + x / 2])
            let pixel   = rgba.pixelColor(x, row)
            let filled  = opaque.pixelColor(x, row)
            Swag.require(pixel.r == Webp.vp8YuvToR(yValue, crValue))
            Swag.require(pixel.g == Webp.vp8YuvToG(yValue, cbValue, crValue))
            Swag.require(pixel.b == Webp.vp8YuvToB(yValue, cbValue))
            Swag.require(pixel.a == alpha[row * Width + x])
            Swag.require(filled.r == pixel.r and filled.g == pixel.g and filled.b == pixel.b)
            Swag.require(filled.a == 255)
        }
    }
}

func assertWebpPixelFromTop(image: Image, x, y, r, g, b, a: u8)
{
    let color = image.pixelColor(x, y)
    Swag.require(color.r == r)
    Swag.require(color.g == g)
    Swag.require(color.b == b)
    Swag.require(color.a == a)
}

func checkWebpAgainstPng(fileName, goldenName: string, width, height: s32)
{
    let decoded = expect Image.load(getTestFixturePath(fileName))
    Swag.require(decoded.isValid())
    Swag.require(decoded.width == width)
    Swag.require(decoded.height == height)
    Swag.require(decoded.pixelFormat == .RGBA8)

    let golden = expect Image.load(getTestFixturePath(goldenName))
    Swag.require(golden.width == width)
    Swag.require(golden.height == height)
    for y in height
    {
        for x in width
        {
            let got  = decoded.pixelColor(x, y)
            let want = golden.pixelColor(x, y)
            Swag.require(got.r == want.r)
            Swag.require(got.g == want.g)
            Swag.require(got.b == want.b)
            Swag.require(got.a == want.a)
        }
    }
}

func checkLossyWebp(fileName, goldenName: string, width, height: s32, withAlpha: bool)
{
    let decoded = expect Image.load(getTestFixturePath(fileName))
    Swag.require(decoded.isValid())
    Swag.require(decoded.width == width)
    Swag.require(decoded.height == height)
    Swag.require(decoded.pixelFormat == .RGBA8)

    let golden     = expect Image.load(getTestFixturePath(goldenName))
    let halfWidth  = (width + 1) / 2
    let halfHeight = (height + 1) / 2
    Swag.require(golden.width == 2 * halfWidth)
    Swag.require(golden.height == height + halfHeight + (withAlpha ? height : 0))

    for y in height
    {
        for x in width
        {
            // Both decoded images use the module's bottom-up row convention, so the reference
            // planes are read at the same internal row as the result.
            let sourceY   = y
            let luma      = cast(s32, golden.pixelColor(x, sourceY).r)
            let cb        = cast(s32, golden.pixelColor(x / 2, height + sourceY / 2).r)
            let cr        = cast(s32, golden.pixelColor(halfWidth + x / 2, height + sourceY / 2).r)
            let expectedR = webpExpectedChannel((webpMultiplyHigh(luma, 19077) + webpMultiplyHigh(cr, 26149) - 14234) >> 6)
            let expectedG = webpExpectedChannel((webpMultiplyHigh(luma, 19077) - webpMultiplyHigh(cb, 6419) - webpMultiplyHigh(cr, 13320) + 8708) >> 6)
            let expectedB = webpExpectedChannel((webpMultiplyHigh(luma, 19077) + webpMultiplyHigh(cb, 33050) - 17685) >> 6)
            let expectedA = withAlpha ? golden.pixelColor(x, height + halfHeight + sourceY).r : 0xFF
            let got       = decoded.pixelColor(x, y)
            Swag.require(got.r == expectedR)
            Swag.require(got.g == expectedG)
            Swag.require(got.b == expectedB)
            Swag.require(got.a == expectedA)
        }
    }
}

func assertEncodedWebpRoundtrip(source: Image)
{
    let buffer = expect source.encode("memory.webp")
    let bytes  = nnBytes(buffer.toSlice())
    Swag.require(bytes.count >= 21)
    Swag.require(bytes[0] == 'R' and bytes[1] == 'I' and bytes[2] == 'F' and bytes[3] == 'F')
    Swag.require(bytes[8] == 'W' and bytes[9] == 'E' and bytes[10] == 'B' and bytes[11] == 'P')
    Swag.require(bytes[12] == 'V' and bytes[13] == 'P' and bytes[14] == '8' and bytes[15] == 'L')
    let riffSize = cast(u32, bytes[4]) | (cast(u32, bytes[5]) << 8) |
                   (cast(u32, bytes[6]) << 16) | (cast(u32, bytes[7]) << 24)
    Swag.require(cast(u64, riffSize) + 8 == bytes.count)

    let decoded = expect Image.decode("encoded.webp", bytes, {})
    Swag.require(decoded.width == source.width)
    Swag.require(decoded.height == source.height)
    Swag.require(decoded.pixelFormat == .RGBA8)
    for y in source.height
    {
        for x in source.width
        {
            let got  = decoded.pixelColor(x, y)
            let want = source.pixelColor(x, y)
            Swag.require(got.r == want.r)
            Swag.require(got.g == want.g)
            Swag.require(got.b == want.b)
            Swag.require(got.a == want.a)
        }
    }
}

// The decoder and encoder registries recognise WebP files.
#test
{
    Swag.require(Image.canLoad("image.webp"))
    Swag.require(not Image.canLoad("image.webm"))
    Swag.require(Image.canSave("image.webp"))
}

// WebP preserves ICC profiles in VP8L and VP8 containers with and without alpha.
#test
{
    let profile = expect File.readAllBytes(getTestFixturePath("libjxl-rgb8-icc.icc"))
    for withAlpha in [false, true]
    {
        var image = Image.create(13, 9, withAlpha ? .RGBA8 : .RGB8)
        for y in image.height
        {
            for x in image.width
            {
                let offset = cast(u64, (y * image.width + x) * image.bytesPerPixel)
                image.pixels[offset]     = cast(u8, (x * 19 + y * 7) & 255)
                image.pixels[offset + 1] = cast(u8, (x * 3 + y * 23) & 255)
                image.pixels[offset + 2] = cast(u8, (x * 31 + y * 11) & 255)
                if withAlpha
                {
                    image.pixels[offset + 3] = cast(u8, (x * 13 + y * 17) & 255)
                }
            }
        }

        var metadata = ImageMetadata{signature: 0}
        metadata.tag.add('I')
        metadata.tag.add('C')
        metadata.tag.add('C')
        metadata.value.add(profile.toSlice())
        image.metadata.add(#move metadata)

        var exif = ImageMetadata{signature: 1}
        exif.tag.add('E')
        exif.tag.add('x')
        exif.tag.add('i')
        exif.tag.add('f')
        exif.value.add("Exif bytes")
        image.metadata.add(#move exif)

        var xmp = ImageMetadata{signature: 0}
        xmp.tag.add('X')
        xmp.tag.add('M')
        xmp.tag.add('P')
        xmp.value.add("xmp")
        image.metadata.add(#move xmp)

        for lossy in [false, true]
        {
            var settings: Webp.EncodeOptions
            if lossy
            {
                settings.compression  = .Lossy
                settings.quality      = 80
                settings.compactLossy = withAlpha
                settings.adaptiveLossyPrediction = withAlpha
            }

            let encoded = expect image.encodeToBytes("profile.webp", settings)
            Swag.require(encoded.count > 38 and
                         encoded[12] == 'V' and
                         encoded[13] == 'P' and
                         encoded[14] == '8' and
                         encoded[15] == 'X' and
                         encoded[30] == 'I' and
                         encoded[31] == 'C' and
                         encoded[32] == 'C' and
                         encoded[33] == 'P')
            Swag.require(encoded[21] == 0 and encoded[22] == 0 and encoded[23] == 0)
            Swag.require((encoded[20] & 0x20) != 0 and ((encoded[20] & 0x10) != 0) == withAlpha)
            Swag.require((encoded[20] & 0x0C) == 0x0C)
            let decoded = expect Image.decode("profile.webp", encoded.toSlice())
            Swag.require(decoded.width == image.width and
                         decoded.height == image.height and
                         decoded.metadata.count == 3 and
                         decoded.metadata[0].isTag("ICC") and
                         Slice.equals(decoded.metadata[0].value.toSlice(), profile.toSlice()) and
                         decoded.metadata[1].isTag("Exif") and
                         decoded.metadata[1].signature == 1 and
                         Slice.equals(decoded.metadata[1].value.toSlice(), "Exif bytes") and
                         decoded.metadata[2].isTag("XMP") and
                         Slice.equals(decoded.metadata[2].value.toSlice(), "xmp"))
            if not lossy
            {
                for y in image.height
                {
                    for x in image.width
                    {
                        Swag.require(decoded.pixelColor(x, y) == image.pixelColor(x, y))
                    }
                }
            }
        }
    }

    var oddProfile: ConcatBuffer
    oddProfile.addBytes(profile.toSlice())
    let oddByte = oddProfile.reserveInPlace(1)
    oddByte[0] = 0
    var oddImage    = Image.create(2, 2, .RGB8)
    var oddMetadata = ImageMetadata{signature: 0}
    oddMetadata.tag.add('I')
    oddMetadata.tag.add('C')
    oddMetadata.tag.add('C')
    oddMetadata.value.add(oddProfile.toSlice())
    oddImage.metadata.add(#move oddMetadata)
    let oddEncoded = expect oddImage.encodeToBytes("odd-profile.webp")
    Swag.require((oddEncoded[34] & 1) != 0)
    let oddDecoded = expect Image.decode("odd-profile.webp", oddEncoded.toSlice())
    Swag.require(oddDecoded.metadata.count == 1 and
                 Slice.equals(oddDecoded.metadata[0].value.toSlice(), oddProfile.toSlice()))

    var metadataOnlyImage = Image.create(2, 2, .RGB8)
    var exifOnly = ImageMetadata{signature: 1}
    exifOnly.tag.add('E')
    exifOnly.tag.add('x')
    exifOnly.tag.add('i')
    exifOnly.tag.add('f')
    exifOnly.value.add("Exif")
    metadataOnlyImage.metadata.add(#move exifOnly)
    var xmpOnly = ImageMetadata{signature: 0}
    xmpOnly.tag.add('X')
    xmpOnly.tag.add('M')
    xmpOnly.tag.add('P')
    xmpOnly.value.add("odd")
    metadataOnlyImage.metadata.add(#move xmpOnly)
    let metadataOnlyEncoded = expect metadataOnlyImage.encodeToBytes("metadata-only.webp")
    Swag.require((metadataOnlyEncoded[20] & 0x2C) == 0x0C)
    let metadataOnlyDecoded = expect Image.decode("metadata-only.webp", metadataOnlyEncoded.toSlice())
    Swag.require(metadataOnlyDecoded.metadata.count == 2 and
                 metadataOnlyDecoded.metadata[0].isTag("Exif") and
                 metadataOnlyDecoded.metadata[1].isTag("XMP") and
                 Slice.equals(metadataOnlyDecoded.metadata[1].value.toSlice(), "odd"))
}

// The encoder rejects source samples wider than eight bits.
#test
{
    var image = Image.create(1, 1, .Gray16)
    cast([*] u16, image.pixels.storage())[0] = 0x1234
    var errorOutcome: Swag.Error
    catch { discard try image.encodeToBytes("unsupported.webp") } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// Lossless encoding preserves every channel and the image row orientation.
#test
{
    const pixels = [
        11_u8, 22_u8, 33_u8, 44_u8, 55_u8, 66_u8, 77_u8, 88_u8,
        91_u8, 102_u8, 113_u8, 124_u8, 135_u8, 146_u8, 157_u8, 168_u8,
        179_u8, 190_u8, 201_u8, 212_u8, 223_u8, 234_u8, 245_u8, 17_u8]
    let rgba = makeImage(3, 2, .RGBA8, pixels)
    assertEncodedWebpRoundtrip(rgba)
    assertEncodedWebpRoundtrip(rgba.convertedTo(.BGRA8))
    assertEncodedWebpRoundtrip(rgba.convertedTo(.RGB8))
    assertEncodedWebpRoundtrip(rgba.convertedTo(.BGR8))
}

// Backward-distance runs can span the VP8L maximum length and start a new run.
#test
{
    var source = Image.create(5257, 1, .RGBA8)
    source.fill(Color.fromArgb(37_u8, 19_u8, 73_u8, 211_u8))
    let pixels = cast([*] u32, source.pixels.storage())

    // The distinct prefix exercises the direct-color run encoder.
    for i in 257
    {
        let color = cast(u32, i)
        pixels[i] = 0x25D34900_u32 + ((color >> 8) << 8) + (color & 0xFF)
    }

    let buffer = expect source.encode("memory.webp")
    Swag.require(buffer.count() < 1024)
    assertEncodedWebpRoundtrip(source)
}

// Odd rows exercise padding in each packed palette layout, including transparent colors.
#test
{
    const Width  = 193
    const Height = 57
    for colors in [2_u32, 4, 16]
    {
        var image  = Image.create(Width, Height, .RGBA8)
        let pixels = cast([*] u32, image.pixels.storage())
        for y in Height
        {
            for x in Width
            {
                let color = cast(u32, (y * 3 / 7 + x * 5 / 9)) % colors
                let red   = 11 + color * 13
                let green = 23 + color * 11
                let blue  = 31 + color * 7
                let alpha = color * 17
                pixels[y * Width + x] = red | (green << 8) | (blue << 16) | (alpha << 24)
            }
        }

        let encoded = expect image.encodeToBytes("palette.webp")
        Swag.require(encoded.count < 2048)
        let decoded = expect Image.decode("palette.webp", encoded.toSlice())
        Swag.require(decoded.width == Width and decoded.height == Height)
        Swag.require(decoded.pixelFormat == .RGBA8)
        Swag.require(decoded.pixels.count == image.pixels.count)
        for i in image.pixels.count
        {
            Swag.require(decoded.pixels[i] == image.pixels[i])
        }
    }
}

// At the VP8L palette limit, the 256th color is a literal index; a further color uses direct RGB.
#test
{
    const Width  = 257
    const Height = 7
    for colorCount in [256_u32, 257]
    {
        var image  = Image.create(Width, Height, .RGBA8)
        let pixels = cast([*] u32, image.pixels.storage())
        for i in Width * Height
        {
            let color = cast(u32, i) % colorCount
            let red   = color & 0xFF
            let green = color >> 8
            let blue  = (color * 17) & 0xFF
            pixels[i] = 0xFF000000_u32 | red | (green << 8) | (blue << 16)
        }

        let encoded = expect image.encodeToBytes("full-palette.webp")

        // The transform flag follows the signature and four-byte VP8L image header.
        Swag.require(((encoded[25] & 1) != 0) == (colorCount == 256))
        let decoded = expect Image.decode("full-palette.webp", encoded.toSlice())
        Swag.require(decoded.width == Width and decoded.height == Height)
        Swag.require(decoded.pixels.count == image.pixels.count)
        for i in image.pixels.count
        {
            Swag.require(decoded.pixels[i] == image.pixels[i])
        }
    }
}

// Prediction preserves wrapped channel differences, transparency and odd tile tails.
// Copy runs in a two-group indexed VP8L image cross into a group with a different green tree.
#test
{
    const Fixture: [86] u8 = [
        0x52, 0x49, 0x46, 0x46, 0x4E, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50, 0x56, 0x50,
        0x38, 0x4C, 0x42, 0x00, 0x00, 0x00, 0x2F, 0x06, 0x80, 0x00, 0x10, 0x87, 0x90, 0x99,
        0x11, 0x84, 0x09, 0x88, 0x88, 0x50, 0x02, 0x00, 0x00, 0x00, 0x48, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFC, 0xFF,
        0xFF, 0xFF, 0xFF, 0xFF, 0x47, 0x44, 0x66, 0x44, 0x04, 0xC0, 0x1B, 0x40, 0x6F, 0x80,
        0xBC, 0x01]
    let image = expect Image.decode("grouped-palette.webp", Fixture)
    Swag.require(image.width == 7 and image.height == 3 and image.pixelFormat == .RGBA8)
    let pixels = cast([*] const u32, image.pixels.storage())
    for y in 3
    {
        let color = cast(u32, (5 - 2 * y)) * 0x010101
        for x in 6
        {
            Swag.require(pixels[y * 7 + x] == color)
        }

        Swag.require(pixels[y * 7 + 6] == 0x020202)
    }
}

#test
{
    const Width  = 517
    const Height = 129
    var image  = Image.create(Width, Height, .RGBA8)
    let pixels = cast([*] u32, image.pixels.storage())
    for y in Height
    {
        for x in Width
        {
            let red   = cast(u32, ((x + y) & 255))
            let green = cast(u32, ((3 * x + 2 * y) & 255))
            let blue  = cast(u32, (((x >> 2) + 5 * y) & 255))
            let alpha = cast(u32, ((x + 3 * y) & 255))
            pixels[y * Width + x] = red | (green << 8) | (blue << 16) | (alpha << 24)
        }
    }

    for layout in [PixelFormat.RGB8, PixelFormat.BGRA8]
    {
        let source  = image.convertedTo(layout)
        let encoded = expect source.encodeToBytes("predicted.webp")
        Swag.require(encoded.count >= 26 and encoded.count < Width * Height / 8)
        Swag.require((encoded[25] & 7) == 1)

        let decoded  = expect Image.decode("predicted.webp", encoded.toSlice())
        let expected = source.convertedTo(.RGBA8)
        Swag.require(decoded.width == Width and decoded.height == Height)
        Swag.require(decoded.pixelFormat == .RGBA8)
        Swag.require(Hash.Crc64.compute(decoded.pixels.toSlice()) == Hash.Crc64.compute(expected.pixels.toSlice()))
    }
}

// The zero-biased alpha tree still carries rare opacity changes and wrapped residuals.
#test
{
    const Width  = 521
    const Height = 131
    var image  = Image.create(Width, Height, .RGBA8)
    let pixels = cast([*] u32, image.pixels.storage())
    for y in Height
    {
        for x in Width
        {
            let red   = cast(u32, ((x + y) & 255))
            let green = cast(u32, ((3 * x + 2 * y + (x % 5) * (y % 3)) & 255))
            let blue  = cast(u32, (((x >> 2) + 5 * y + ((x ^ y) & 3)) & 255))
            let alpha = cast(u32, ((37 * x + 23) & 255))
            pixels[y * Width + x] = red | (green << 8) | (blue << 16) | (alpha << 24)
        }
    }

    pixels[(Height - 2) * Width + Width - 3] ^= 0x94000000
    pixels[2 * Width + 17] ^= 0x31000000

    let encoded = expect image.encodeToBytes("predicted-alpha.webp")
    Swag.require(encoded.count >= 26 and encoded.count < Width * Height * 2)
    Swag.require((encoded[25] & 7) == 1)
    let decoded = expect Image.decode("predicted-alpha.webp", encoded.toSlice())
    Swag.require(decoded.width == Width and decoded.height == Height)
    Swag.require(decoded.pixelFormat == .RGBA8)
    Swag.require(Hash.Crc64.compute(decoded.pixels.toSlice()) == Hash.Crc64.compute(image.pixels.toSlice()))
}

// Repeated odd-width rows use the preceding row as an overlapping copy source.
#test
{
    const Width  = 517
    const Height = 129
    var image  = Image.create(Width, Height, .RGBA8)
    let pixels = cast([*] u32, image.pixels.storage())
    for y in Height
    {
        for x in Width
        {
            let color = cast(u32, (y / 9 * 67 + x / 8))
            let red   = color & 255
            let green = color >> 8
            let blue  = (color * 17) & 255
            pixels[y * Width + x] = 0xFF000000_u32 | red | (green << 8) | (blue << 16)
        }
    }

    let encoded = expect image.encodeToBytes("repeated-rows.webp")
    Swag.require(encoded.count >= 26 and encoded.count < Width * Height / 8)
    Swag.require((encoded[25] & 1) == 0)
    let decoded = expect Image.decode("repeated-rows.webp", encoded.toSlice())
    Swag.require(decoded.width == Width and decoded.height == Height)
    Swag.require(decoded.pixelFormat == .RGBA8)
    Swag.require(Hash.Crc64.compute(decoded.pixels.toSlice()) == Hash.Crc64.compute(image.pixels.toSlice()))
}

// Preserve a new alpha value that appears after a long span of known values.
#test
{
    const Width  = 257
    const Height = 29
    for alphaCount in [1, 2, 3]
    {
        var image = Image.create(Width, Height, .RGBA8)
        let data  = cast([*] u32, image.pixels.storage())
        for y in Height
        {
            for x in Width
            {
                let i     = cast(u32, y * Width + x)
                let alpha = alphaCount >= 2 and y <= 2 ? 137_u32 : 255_u32
                let last  = alphaCount == 3 and y == 0 and x == Width - 1
                let red   = i & 0xFF
                let green = (i >> 8) & 0xFF
                let blue  = (i * 17) & 0xFF
                data[i] = red | (green << 8) | (blue << 16) | ((last ? 0 : alpha) << 24)
            }
        }

        assertEncodedWebpRoundtrip(image)
    }
}

// A uniform image uses four single-symbol trees, including for fully transparent RGB.
#test
{
    var image = Image.create(127, 95, .RGBA8)
    image.fill(Color.fromArgb(0_u8, 21_u8, 39_u8, 67_u8))
    let encoded = expect image.encodeToBytes("solid.webp")
    Swag.require(encoded.count <= 40)
    assertEncodedWebpRoundtrip(image)
}

// Empty images are rejected before a VP8L payload is created.
#test
{
    var source: Image
    var encodeErrorOutcome: Swag.Error
    discard catch source.encode("memory.webp") into encodeErrorOutcome
    let encodeError = encodeErrorOutcome.value()
    Swag.require(encodeError != null)
}

// Decode an official VP8L fixture and compare every pixel with its PNG golden image.
#test
{
    checkWebpAgainstPng("gopher-doc.lossless.webp", "gopher-doc.lossless.png", 75, 100)
    checkWebpAgainstPng("gopher-doc.with-alpha.lossless.webp", "gopher-doc.with-alpha.png", 75, 100)
}

// The VP8L color-cache hash wraps its multiplication to 32 bits.
#test
{
    let decoded = expect Image.load(getTestFixturePath("color-cache.lossless.webp"))
    Swag.require(decoded.isValid())
    Swag.require(decoded.width == 32)
    Swag.require(decoded.height == 32)
    Swag.require(decoded.pixelFormat == .RGBA8)
    assertWebpPixelFromTop(decoded, 0, 0, 165, 0, 67, 255)
    assertWebpPixelFromTop(decoded, 16, 16, 173, 0, 123, 255)
}

// The VP8L predictor reconstructs each channel with modulo-256 addition.
#test
{
    let decoded = expect Image.load(getTestFixturePath("transforms.lossless.webp"))
    Swag.require(decoded.isValid())
    Swag.require(decoded.width == 32)
    Swag.require(decoded.height == 32)
    Swag.require(decoded.pixelFormat == .RGBA8)
    assertWebpPixelFromTop(decoded, 31, 0, 217, 155, 147, 77)
    assertWebpPixelFromTop(decoded, 0, 31, 93, 85, 15, 201)
}

// VP8L stores signed cross-color coefficients in their raw eight-bit representation.
#test
{
    let decoded = expect Image.load(getTestFixturePath("cross-color.lossless.webp"))
    Swag.require(decoded.isValid())
    Swag.require(decoded.width == 32)
    Swag.require(decoded.height == 32)
    Swag.require(decoded.pixelFormat == .RGBA8)
    assertWebpPixelFromTop(decoded, 0, 0, 255, 0, 255, 255)
    assertWebpPixelFromTop(decoded, 16, 16, 31, 224, 79, 255)
}

// Metadata-only decoding reads dimensions without allocating the pixel buffer.
#test
{
    let bytes = expect File.readAllBytes(getTestFixturePath("gopher-doc.lossless.webp"))
    var options: DecodeOptions
    options.decodePixels = false
    let decoded = expect Image.decode("metadata.webp", bytes.toSlice(), options)
    Swag.require(decoded.width == 75)
    Swag.require(decoded.height == 100)
    Swag.require(decoded.pixelFormat == .RGBA8)
    Swag.require(not decoded.isValid())
}

// Invalid and truncated RIFF data fails before allocating an image.
#test
{
    let bad: [12] u8 = [
        'R', 'I', 'F', 'F', 4, 0, 0, 0, 'N', 'O', 'P', 'E']
    var decoded:     Image
    var err5Outcome: Swag.Error
    catch { decoded = try Image.decode("bad.webp", Swag.makeSlice(ref bad[0], bad.count), {}) } into err5Outcome
    let err5 = err5Outcome.value()
    Swag.require(err5 != null)

    let bytes = expect File.readAllBytes(getTestFixturePath("gopher-doc.lossless.webp"))
    var err7Outcome: Swag.Error
    catch { decoded = try Image.decode("truncated.webp", Swag.makeSlice(bytes.buffer, 32), {}) } into err7Outcome
    let err7 = err7Outcome.value()
    Swag.require(err7 != null)
}

#test
{
    var bytes = expect File.readAllBytes(getTestFixturePath("blue-purple-pink.lossy.webp"))
    var cursor:      u64 = 12
    var frameOffset: u64
    while cursor + 8 <= bytes.count
    {
        if bytes[cursor + 0] == 'V' and
           bytes[cursor + 1] == 'P' and
           bytes[cursor + 2] == '8' and
           bytes[cursor + 3] == ' '
        {
            frameOffset = cursor + 8
            break
        }

        let size = cast(u64, bytes[cursor + 4]) |
                   (cast(u64, bytes[cursor + 5]) << 8) |
                   (cast(u64, bytes[cursor + 6]) << 16) |
                   (cast(u64, bytes[cursor + 7]) << 24)
        cursor += 8 + size + (size & 1)
    }

    Swag.require(frameOffset > 0)
    let frameTag = bytes[frameOffset]
    bytes[frameOffset] = (frameTag & 0xF1) | 0x08

    var image: Image
    var versionErrorOutcome: Swag.Error
    catch { image = try Image.decode("reserved-version.webp", bytes.toSlice()) } into versionErrorOutcome
    Swag.require(versionErrorOutcome.value() != null)

    bytes[frameOffset] = frameTag & 0xEF
    var showFrameErrorOutcome: Swag.Error
    catch { image = try Image.decode("hidden-frame.webp", bytes.toSlice()) } into showFrameErrorOutcome
    Swag.require(showFrameErrorOutcome.value() != null)
}

// Error: ANMF flags may only set disposal and blend bits.
#test
{
    var bytes = expect File.readAllBytes(getTestFixturePath("imageset-animation.webp"))
    bytes[67] |= 4     // First ANMF frame flags: only bits 0 and 1 are defined.
    var reader:       ImageReader
    var errorOutcome: Swag.Error
    catch { reader = try ImageReader.decode("reserved-frame-flags.webp", bytes.toSlice()) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// Decode a VP8 fixture and compare it with the official split-plane YCbCr golden image.
#test
{
    checkLossyWebp("blue-purple-pink.lossy.webp", "blue-purple-pink.lossy.webp.ycbcr.png", 150, 100, false)

    let decoded = expect Image.load(getTestFixturePath("blue-purple-pink.lossy.webp"))

    // Reference samples produced by libwebp 1.6.0 dwebp with -nofancy.
    assertWebpPixelFromTop(decoded, 0, 0, 16, 19, 15, 255)
    assertWebpPixelFromTop(decoded, 112, 58, 232, 107, 160, 255)
    assertWebpPixelFromTop(decoded, 32, 41, 38, 70, 151, 255)
    assertWebpPixelFromTop(decoded, 79, 36, 255, 219, 255, 255)
}

// Decode VP8 with a compressed ALPH chunk and verify color and alpha planes.
#test
{
    checkLossyWebp("yellow-rose.lossy-with-alpha.webp", "yellow-rose.lossy-with-alpha.webp.nycbcra.png", 400, 301, true)

    let decoded = expect Image.load(getTestFixturePath("yellow-rose.lossy-with-alpha.webp"))

    // Reference samples produced by libwebp 1.6.0 dwebp with -nofancy.
    assertWebpPixelFromTop(decoded, 106, 81, 241, 146, 3, 255)
    assertWebpPixelFromTop(decoded, 128, 47, 255, 90, 151, 255)
    assertWebpPixelFromTop(decoded, 160, 40, 255, 212, 232, 255)
    assertWebpPixelFromTop(decoded, 78, 0, 255, 221, 165, 0)
}

// Exercise no, simple and normal VP8 loop filters against official golden planes.
#test
{
    checkLossyWebp("blue-purple-pink-large.no-filter.lossy.webp",
                   "blue-purple-pink-large.no-filter.lossy.webp.ycbcr.png",
                   600,
                   400,
                   false)
    checkLossyWebp("blue-purple-pink-large.simple-filter.lossy.webp",
                   "blue-purple-pink-large.simple-filter.lossy.webp.ycbcr.png",
                   600,
                   400,
                   false)
    checkLossyWebp("blue-purple-pink-large.normal-filter.lossy.webp",
                   "blue-purple-pink-large.normal-filter.lossy.webp.ycbcr.png",
                   600,
                   400,
                   false)
}

// Multiple VP8 coefficient partitions decode independently.
#test
{
    checkLossyWebp("video-001.lossy.webp", "video-001.lossy.webp.ycbcr.png", 150, 103, false)
}

// VP8 metadata-only decoding reads the frame header without allocating pixels.
#test
{
    let bytes = expect File.readAllBytes(getTestFixturePath("blue-purple-pink.lossy.webp"))
    var options: DecodeOptions
    options.decodePixels = false
    let decoded = expect Image.decode("metadata.webp", bytes.toSlice(), options)
    Swag.require(decoded.width == 150)
    Swag.require(decoded.height == 100)
    Swag.require(decoded.pixelFormat == .RGBA8)
    Swag.require(not decoded.isValid())
}

// Animated WebP is rejected because Image represents one static image.
#test
{
    let animated: [30] u8 = [
        'R', 'I', 'F', 'F', 22, 0, 0, 0, 'W', 'E', 'B', 'P',
        'V', 'P', '8', 'X', 10, 0, 0, 0,
        2, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    var decoded: Image
    var decodeErrorOutcome: Swag.Error
    catch { decoded = try Image.decode("animated.webp", Swag.makeSlice(ref animated[0], animated.count), {}) } into decodeErrorOutcome
    let decodeError = decodeErrorOutcome.value()
    Swag.require(decodeError != null)
}

// Equivalent byte trees may ignore the tile map. Different constant alpha values still use it.
#test
{
    const UniformRgba: [168] u8 = [
        0x52, 0x49, 0x46, 0x46, 0xA0, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50, 0x56, 0x50,
        0x38, 0x4C, 0x94, 0x00, 0x00, 0x00, 0x2F, 0x06, 0x80, 0x00, 0x10, 0x84, 0x09, 0x88,
        0x88, 0x10, 0x02, 0x00, 0x00, 0x00, 0xC8, 0xF9, 0x43, 0x00, 0x00, 0x00, 0x00, 0x39,
        0x7F, 0x08, 0x00, 0x00, 0x00, 0x20, 0xE7, 0x0F, 0x01, 0x00, 0x00, 0x00, 0xE4, 0xFC,
        0x03, 0x02, 0x00, 0x00, 0x00, 0xC8, 0xF9, 0x43, 0x00, 0x00, 0x00, 0x00, 0x39, 0x7F,
        0x08, 0x00, 0x00, 0x00, 0x20, 0xE7, 0x0F, 0x01, 0x00, 0x00, 0x00, 0xE4, 0xFC, 0x03,
        0x20, 0x18, 0x06, 0x14, 0x30, 0x00, 0x13, 0x07, 0xC8, 0x97, 0x8C, 0x19, 0xD8, 0x8B,
        0x59, 0x0A, 0xC4, 0x5D, 0xC0, 0x10, 0xD4, 0x45, 0xD6, 0x03, 0xCC, 0x51, 0x2B, 0x1E,
        0xD1, 0x0F, 0x1D, 0x0D, 0xC9, 0x9B, 0x84, 0x16, 0xD9, 0x83, 0x51, 0x04, 0xC5, 0x95,
        0x4F, 0x1B, 0xD5, 0x49, 0xDA, 0x09, 0xCD, 0x5E, 0x23, 0x12, 0xDD, 0xC6, 0xB4, 0x80,
        0xC8, 0x93, 0x88, 0x9C, 0xD8, 0x8D, 0x9E, 0x8F, 0xC4, 0x99, 0x47, 0x95, 0xD4, 0x41,
        0xD2, 0x86, 0xCC, 0x56, 0x2D, 0x98, 0xDC, 0xCA, 0x38, 0x8B, 0xC2, 0xDC, 0xA1, 0x11]
    const DistinctAlpha: [138] u8 = [
        0x52, 0x49, 0x46, 0x46, 0x82, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50, 0x56, 0x50,
        0x38, 0x4C, 0x75, 0x00, 0x00, 0x00, 0x2F, 0x06, 0x80, 0x00, 0x10, 0x84, 0x09, 0x88,
        0x88, 0x10, 0x02, 0x00, 0x00, 0x00, 0xC8, 0xF9, 0x43, 0x00, 0x00, 0x00, 0x00, 0x39,
        0x7F, 0x08, 0x00, 0x00, 0x00, 0x20, 0xE7, 0xDF, 0xDE, 0x80, 0x00, 0x00, 0x00, 0x00,
        0x72, 0xFE, 0x10, 0x00, 0x00, 0x00, 0x40, 0xCE, 0x1F, 0x02, 0x00, 0x00, 0x00, 0xC8,
        0xF9, 0x37, 0x22, 0x00, 0x82, 0x61, 0x00, 0x03, 0x30, 0x81, 0x7C, 0xC9, 0x80, 0xBD,
        0x98, 0x41, 0xDC, 0x05, 0x40, 0x5D, 0x64, 0xC1, 0x1C, 0xB5, 0x10, 0xFD, 0xD0, 0x91,
        0xBC, 0x49, 0x90, 0x3D, 0x18, 0x51, 0x5C, 0xF9, 0x50, 0x9D, 0xA4, 0xD1, 0xEC, 0x35,
        0xD0, 0x6D, 0x4C, 0x89, 0x3C, 0x89, 0x88, 0xDD, 0xE8, 0x49, 0x9C, 0x79, 0x48, 0x1D,
        0x24, 0xC9, 0x6C, 0xD5, 0xC8, 0xAD, 0x8C, 0x29, 0xCC, 0x1D, 0x00, 0x00]

    for mode in 2
    {
        let data  = mode ? cast([..] const u8, DistinctAlpha) : cast([..] const u8, UniformRgba)
        let image = expect Image.decode("grouped-bytes.webp", data)
        Swag.require(image.width == 7 and image.height == 3 and image.pixelFormat == .RGBA8)
        let pixels = cast([*] const u32, image.pixels.storage())
        for row in 3
        {
            let y = 2 - row
            for x in 7
            {
                let red   = 131 - 3 * x - 5 * y
                let green = x + 17 * y
                let blue  = 12 + 13 * x + 11 * y
                let alpha = mode ? (x >= 4 ? 17 : 189) : 5 + 23 * x + 17 * y
                let color = cast(u32, red) |
                            (cast(u32, green) << 8) |
                            (cast(u32, blue) << 16) |
                            (cast(u32, alpha) << 24)
                Swag.require(pixels[row * 7 + x] == color)
            }
        }
    }
}

// Runs and nine-bit green codes interrupt complete literal groups. The odd
// image size also leaves a scalar tail for each input channel order.
#test
{
    const Width  = 263
    const Height = 257
    var original = Image.create(Width, Height, .RGBA8)
    let pixels   = cast([*] u32, original.pixels.storage())
    var state    = 0x11223344_u32
    for index in Width * Height
    {
        state         = (state * #wrap 1664525) + #wrap 1013904223
        pixels[index] = state
        if index % 29 == 13
        {
            pixels[index] = (state & 0xFFFF00FF) | (232_u32 << 8)
        }
        else if index % 29 == 14 or index % 29 == 15
        {
            pixels[index] = pixels[index - 1]
        }
    }

    for format in [PixelFormat.RGB8, PixelFormat.BGR8, PixelFormat.RGBA8, PixelFormat.BGRA8]
    {
        let source  = original.convertedTo(format)
        let encoded = expect source.encodeToBytes("raw-literals.webp")
        Swag.require(encoded.count > 25 and (encoded[25] & 7) == 0)
        let decoded  = expect Image.decode("raw-literals.webp", encoded.toSlice())
        let expected = source.convertedTo(.RGBA8)
        Swag.require(decoded.width == Width and decoded.height == Height and decoded.pixelFormat == .RGBA8)
        Swag.require(Hash.Crc64.compute(decoded.pixels.toSlice()) == Hash.Crc64.compute(expected.pixels.toSlice()))
    }
}

// Compact WebP output preserves channel order and skips already smaller or ineligible streams.
#test
{
    const Width  = 517
    const Height = 513
    let settings = Webp.EncodeOptions{compactLossless: true}
    var image    = Image.create(Width, Height, .RGBA8)
    let pixels   = cast([*] u32, image.pixels.storage())
    var state    = 0xABA42E2D_u32
    for i in Width * Height
    {
        state ^= state << 13
        state ^= state >> 17
        state ^= state << 5
        let green = state & 0xFF
        let blue  = (state >> 16) & 0xFF
        pixels[i] = 0xFF000000_u32 | (blue << 16) | (green << 8) | green
    }

    for layout in [PixelFormat.RGB8, PixelFormat.BGR8, PixelFormat.RGBA8]
    {
        let source  = image.convertedTo(layout)
        let regular = expect source.encodeToBytes("compact.webp")
        let compact = expect source.encodeToBytes("compact.webp", settings)
        if layout == .RGBA8
        {
            Swag.require(compact.count == regular.count and Memory.compare(compact.storage(), regular.storage(), compact.count) == 0)
        }
        else
        {
            Swag.require(compact.count < regular.count)
        }

        let decoded = expect Image.decode("compact.webp", compact.toSlice())
        Swag.require(decoded.width == Width and decoded.height == Height)
        Swag.require(decoded.pixels.count == image.pixels.count)
        Swag.require(Memory.compare(decoded.pixels.storage(), image.pixels.storage(), image.pixels.count) == 0)
    }

    let solid = Image.create(Width, Height, .RGB8)
    Memory.clear(solid.pixels.storage(), solid.pixels.count)
    let regular = expect solid.encodeToBytes("solid.webp")
    let compact = expect solid.encodeToBytes("solid.webp", settings)
    Swag.require(compact.count == regular.count and Memory.compare(compact.storage(), regular.storage(), compact.count) == 0)
}
