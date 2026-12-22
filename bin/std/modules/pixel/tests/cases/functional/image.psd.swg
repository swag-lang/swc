#global private

using Swag, Core

func psdAddU16(result: *ConcatBuffer, value: u16)
{
    result.addNative(cast(u8, ((value >> 8) & 0xFF)))
    result.addNative(cast(u8, (value & 0xFF)))
}

func psdAddU32(result: *ConcatBuffer, value: u32)
{
    result.addNative(cast(u8, ((value >> 24) & 0xFF)))
    result.addNative(cast(u8, ((value >> 16) & 0xFF)))
    result.addNative(cast(u8, ((value >> 8) & 0xFF)))
    result.addNative(cast(u8, (value & 0xFF)))
}

func psdHeader(channels: u16, width, height: u32, depth, colorMode: u16, layerSection: [..] const u8 = "")->ConcatBuffer
{
    var result: #returntype
    result.addBytes("8BPS")
    psdAddU16(ref result, 1)
    for 6
    {
        result.addNative(0_u8)
    }

    psdAddU16(ref result, channels)
    psdAddU32(ref result, height)
    psdAddU32(ref result, width)
    psdAddU16(ref result, depth)
    psdAddU16(ref result, colorMode)
    psdAddU32(ref result, 0)     // Color mode data.
    psdAddU32(ref result, 0)     // Image resources.
    psdAddU32(ref result, cast(u32, layerSection.count))
    result.addBytes(layerSection)
    return result
}

#test
{
    var bytes = psdHeader(3, 2, 2, 8, 3)
    psdAddU16(ref bytes, 0)
    const Planes: [12] u8 = [1, 2, 3, 4, 10, 20, 30, 40, 100, 110, 120, 130]
    bytes.addBytes(Planes)

    let image = expect Image.decode("raw.psd", nnBytes(bytes.toSlice()))
    assertImage(image, 2, 2, .RGB8)
    Swag.require(image.pixelColor(0, 0) == Color.fromRgb(1, 10, 100))
    Swag.require(image.pixelColor(1, 1) == Color.fromRgb(4, 40, 130))
}

#test
{
    var bytes = psdHeader(2, 3, 1, 8, 1)
    psdAddU16(ref bytes, 1)
    psdAddU16(ref bytes, 4)
    psdAddU16(ref bytes, 4)
    const Rows: [8] u8 = [2, 10, 20, 30, 2, 40, 50, 60]
    bytes.addBytes(Rows)

    let image = expect Image.decode("packbits.psd", nnBytes(bytes.toSlice()))
    assertImage(image, 3, 1, .GrayAlpha8)
    Swag.require(image.pixelColor(0, 0) == Color.fromArgb(40, 10, 10, 10))
    Swag.require(image.pixelColor(2, 0) == Color.fromArgb(60, 30, 30, 30))
}

// A marked composite records colors mixed with white. The layer record stays independent.
#test
{
    const Samples: [16] u8 = [17, 127, 255, 255, 23, 191, 255, 180, 29, 255, 255, 223, 255, 128, 0, 64]
    for marked in [false, true]
    {
        var layers: ConcatBuffer
        psdAddU16(ref layers, marked ? 0xFFFF_u16 : 1_u16)
        for 4
        {
            psdAddU32(ref layers, 0)     // Empty layer bounds.
        }

        psdAddU16(ref layers, 0)     // Layer channel count.
        layers.addBytes("8BIMnorm")
        psdAddU32(ref layers, 0xFF00_0000)
        psdAddU32(ref layers, 12)     // Empty mask, blending ranges and layer name.
        for 3
        {
            psdAddU32(ref layers, 0)
        }

        var section: ConcatBuffer
        psdAddU32(ref section, cast(u32, layers.count()))
        section.addBytes(nnBytes(layers.toSlice()))
        psdAddU32(ref section, 0)     // Global mask.

        for compression in [0_u16, 1]
        {
            var fixture = psdHeader(4, 4, 1, 8, 3, nnBytes(section.toSlice()))
            psdAddU16(ref fixture, compression)
            if compression
            {
                for 4
                {
                    psdAddU16(ref fixture, 5)
                }
            }

            for channel in 4
            {
                if compression
                {
                    fixture.addNative(3_u8)
                }

                fixture.addBytes(Samples[channel * 4 until (channel + 1) * 4])
            }

            let encoded = nnBytes(fixture.toSlice())
            var reader  = expect ImageReader.decode("matted.psd", encoded)
            let image   = expect reader.read(0)
            assertImage(image, 4, 1, .RGBA8)
            Swag.require(reader.info.frames.count == 1 and image.alphaMode == .Straight)
            assertPixel(image, 0, 0, Color.fromRgb(17, 23, 29))
            assertPixel(image, 1, 0, marked ? Color.fromArgb(128, 0, 128, 255) : Color.fromArgb(128, 127, 191, 255))
            assertPixel(image, 2, 0, Color.fromArgb(0, 255, 255, 255))
            assertPixel(image, 3, 0, marked ? Color.fromArgb(64, 255, 0, 128) : Color.fromArgb(64, 255, 180, 223))
            let direct = expect Image.decode("matted.psd", encoded)
            Swag.require(Slice.equals(image.pixels.toSlice(), direct.pixels.toSlice()))
        }
    }
}

// Floating composites preserve negative and HDR values and alpha in both supported compression modes.
#test
{
    const Planes: [16] u32 = [0x0000_0000, 0x3F80_0000, 0x4000_0000, 0xBF00_0000,
                              0x3F00_0000, 0x4040_0000, 0x4080_0000, 0x3E00_0000,
                              0x3F80_0000, 0xC000_0000, 0x4100_0000, 0x3F33_3333,
                              0x3F80_0000, 0x3F00_0000, 0x3E80_0000, 0x0000_0000]
    for compression in [0_u16, 1]
    {
        var bytes = psdHeader(4, 2, 2, 32, 3)
        psdAddU16(ref bytes, compression)
        if compression
        {
            for 8
            {
                psdAddU16(ref bytes, 9)     // Eight literal bytes and their PackBits header.
            }
        }

        for channel in 4_u64
        {
            for y in 2_u64
            {
                if compression
                {
                    bytes.addNative(7_u8)
                }

                for x in 2_u64
                {
                    psdAddU32(ref bytes, Planes[channel * 4 + y * 2 + x])
                }
            }
        }

        let encoded = nnBytes(bytes.toSlice())
        var reader  = expect ImageReader.decode("float-composite.psd", encoded)
        let image   = expect reader.read(0)
        assertImage(image, 2, 2, .RGBAF32)
        let words = cast([*] const u32, image.pixels.storage())
        for y in 2_u64
        {
            for x in 2_u64
            {
                for channel in 4_u64
                {
                    Swag.require(words[y * 8 + x * 4 + channel] == Planes[channel * 4 + (1 - y) * 2 + x])
                }
            }
        }

        var outcome: Swag.Error
        discard catch Image.decode("truncated-float-composite.psd", encoded[until encoded.count - 1]) into outcome
        Swag.require(outcome.value() is Errors.InvalidFormatError)
    }
}

// Raw RGB and RGBA planes preserve channel order through packed blocks and the row tail.
#test
{
    for channels in [3_u16, 4_u16]
    {
        var bytes = psdHeader(channels, 33, 2, 8, 3)
        psdAddU16(ref bytes, 0)
        for channel in channels
        {
            for index in 66
            {
                bytes.addNative(cast(u8, (channel * 45 + index)))
            }
        }

        let image = expect Image.decode("raw-odd-width.psd", nnBytes(bytes.toSlice()))
        assertImage(image, 33, 2, channels == 3 ? .RGB8 : .RGBA8)
        for y in 2
        {
            for x in 33
            {
                let sample = cast(u8, (y * 33 + x))
                assertPixel(image,
                            x,
                            y,
                            Color.fromArgb(channels == 3 ? 255_u8 : sample + 135,
                                           sample,
                                           sample + 45,
                                           sample + 90))
            }
        }
    }
}

// A raw RGB composite uses its fourth plane for alpha and still validates extra planes.
#test
{
    var bytes = psdHeader(5, 1, 2, 8, 3)
    psdAddU16(ref bytes, 0)
    const Planes: [10] u8 = [1, 2, 10, 20, 30, 40, 50, 60, 90, 100]
    bytes.addBytes(Planes)

    let source = nnBytes(bytes.toSlice())
    let image  = expect Image.decode("raw-extra.psd", source)
    assertImage(image, 1, 2, .RGBA8)
    Swag.require(image.pixelColor(0, 0) == Color.fromArgb(50, 1, 10, 30))
    Swag.require(image.pixelColor(0, 1) == Color.fromArgb(60, 2, 20, 40))

    var outcome: Swag.Error
    discard catch Image.decode("truncated-extra.psd", source[until source.count - 1]) into outcome
    Swag.require(outcome.value() != null)
}

// Raw 16-bit color and alpha preserve both sample bytes through a SIMD block and its tail.
#test
{
    for channels in [2_u16, 3_u16, 4_u16]
    {
        let format = channels == 2 ? PixelFormat.GrayAlpha16 : (channels == 3 ? PixelFormat.RGB16 : PixelFormat.RGBA16)
        var bytes  = psdHeader(channels, 11, 2, 16, channels == 2 ? 1 : 3)
        psdAddU16(ref bytes, 0)
        for channel in channels
        {
            for index in 22
            {
                psdAddU16(ref bytes, cast(u16, (0x1234 + channel * 4099 + index * 257)))
            }
        }

        let image = expect Image.decode("raw-words-odd-width.psd", nnBytes(bytes.toSlice()))
        assertImage(image, 11, 2, format)
        let words = cast([*] const u16, image.pixels.storage())
        for y in 2
        {
            for x in 11
            {
                for channel in channels
                {
                    Swag.require(words[((1 - y) * 11 + x) * channels + channel] == 0x1234 + channel * 4099 + (y * 11 + x) * 257)
                }
            }
        }
    }
}

// Sixteen-bit gray rows keep both sample bytes and the last partial vector.
#test
{
    var bytes = psdHeader(1, 11, 2, 16, 1)
    psdAddU16(ref bytes, 0)
    for index in 22
    {
        psdAddU16(ref bytes, cast(u16, (0x1234 + index * 257)))
    }

    let image = expect Image.decode("gray-odd-width.psd", nnBytes(bytes.toSlice()))
    assertImage(image, 11, 2, .Gray16)
    let words = cast([*] const u16, image.pixels.storage())
    for y in 2
    {
        for x in 11
        {
            Swag.require(words[(1 - y) * 11 + x] == 0x1234 + (y * 11 + x) * 257)
        }
    }
}

#test
{
    var bytes = psdHeader(4, 1, 1, 16, 3)
    psdAddU16(ref bytes, 0)
    psdAddU16(ref bytes, 0x1234)
    psdAddU16(ref bytes, 0x5678)
    psdAddU16(ref bytes, 0x9ABC)
    psdAddU16(ref bytes, 0xDEF0)

    let image = expect Image.decode("deep.psd", nnBytes(bytes.toSlice()))
    assertImage(image, 1, 1, .RGBA16)
    let raw = cast([*] const u16, image.pixels.storage())
    Swag.require(raw[0] == 0x1234 and raw[1] == 0x5678 and raw[2] == 0x9ABC and raw[3] == 0xDEF0)

    var options: DecodeOptions
    options.decodePixels = false
    let metadataOnly = expect Image.decode("deep.psd", nnBytes(bytes.toSlice()), options)
    Swag.require(metadataOnly.width == 1 and metadataOnly.height == 1 and metadataOnly.pixelFormat == .RGBA16)
    Swag.require(not metadataOnly.isValid())
}

#test
{
    var bytes = psdHeader(4, 600_000_000, 1, 8, 3)
    var options: DecodeOptions
    options.maxPixels       = 0
    options.maxDecodedBytes = 0
    options.decodePixels    = false

    var image:        Image
    var errorOutcome: Swag.Error
    catch { image = try Image.decode("wide-row.psd", nnBytes(bytes.toSlice()), options) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

#test
{
    var bytes = psdHeader(2, 1, 1, 16, 1)
    psdAddU16(ref bytes, 0)
    psdAddU16(ref bytes, 0x2468)
    psdAddU16(ref bytes, 0xBEEF)
    let image = expect Image.decode("gray16.psd", nnBytes(bytes.toSlice()))
    assertImage(image, 1, 1, .GrayAlpha16)
    let raw = cast([*] const u16, image.pixels.storage())
    Swag.require(raw[0] == 0x2468 and raw[1] == 0xBEEF)
}

#test
{
    const Invalid: [8] u8 = [0, 1, 2, 3, 4, 5, 6, 7]
    var shortOutcome: Swag.Error
    discard catch Image.decode("bad.psd", Invalid) into shortOutcome
    let short = shortOutcome.value()
    Swag.require(short != null)

    var unsupported = psdHeader(4, 1, 1, 8, 7)
    var multichannelOutcome: Swag.Error
    discard catch Image.decode("multichannel.psd", nnBytes(unsupported.toSlice())) into multichannelOutcome
    let multichannel = multichannelOutcome.value()
    Swag.require((multichannel is UnsupportedFormatError))
}

// Several workers share the rows of a large composite. The stored form gives the reference.
#test
{
    const Width  = 517_u32
    const Height = 401_u32
    for channels in [3_u16, 5]
    {
        var packed, lengths: ConcatBuffer
        var raw = psdHeader(channels, Width, Height, 8, 3)
        psdAddU16(ref raw, 0)
        for channel in cast(u32, channels)
        {
            for y in Height
            {
                // Runs of 1 to 128 samples give every row its own packed length.
                let start = packed.count()
                let run   = 1 + (y * 7 + channel) % 128
                var x: u32
                while x < Width
                {
                    let count = Math.min(run, Width - x)
                    let value = cast(u8, (x * 3 + y * 5 + channel * 40) & 255)
                    packed.addNative(cast(u8, (257 - count) & 255))
                    packed.addNative(value)
                    for count
                    {
                        raw.addNative(value)
                    }

                    x += count
                }

                psdAddU16(ref lengths, cast(u16, packed.count() - start))
            }
        }

        var bytes = psdHeader(channels, Width, Height, 8, 3)
        psdAddU16(ref bytes, 1)
        bytes.addBytes(lengths.toArray().toSlice())
        let data = bytes.count()
        bytes.addBytes(packed.toArray().toSlice())
        let expected = expect Image.decode("raw.psd", raw.toArray().toSlice())
        let actual   = expect Image.decode("packed.psd", bytes.toArray().toSlice())
        assertImage(actual, cast(s32, Width), cast(s32, Height), channels == 3 ? .RGB8 : .RGBA8)
        Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))

        // The first row now fills up before its packets end.
        var damaged = bytes.toArray()
        var errorOutcome: Swag.Error
        for i in 8_u64
        {
            damaged[data + i * 2] = 129
        }

        catch { discard try Image.decode("damaged.psd", damaged.toSlice()) } into errorOutcome
        Swag.require(errorOutcome.value() is Errors.InvalidFormatError)
    }
}
