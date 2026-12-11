#global if #command == Swag.CompilerCommand.Test

using Swag, Core, Core.Errors

func makeWebpUiCompressionFixture()->Image
{
    const Width  = 256
    const Height = 160
    var image = Image.create(Width, Height, .RGB8)
    for y in Height
    {
        for x in Width
        {
            let offset = cast(u64, (y * Width + x) * 3)
            var red, green, blue: u8
            if y < 28
            {
                red   = 31
                green = 47
                blue  = 71
            }
            else if x < 42
            {
                red   = 225
                green = 230
                blue  = 235
            }
            else
            {
                red   = 248
                green = 249
                blue  = 250
            }

            image.pixels[offset]     = red
            image.pixels[offset + 1] = green
            image.pixels[offset + 2] = blue
        }
    }

    // Buttons, cards, and thin text-like rules create an interface-style raster.
    for y in 42 until 72
    {
        for x in 58 until 126
        {
            let offset = cast(u64, (y * Width + x) * 3)
            image.pixels[offset]     = 38
            image.pixels[offset + 1] = 111
            image.pixels[offset + 2] = 187
        }
    }

    for row in 5
    {
        let y = 90 + row * 12
        for x in 58 until 224 - ((row * 29) % 70)
        {
            let offset = cast(u64, (y * Width + x) * 3)
            image.pixels[offset]     = 93
            image.pixels[offset + 1] = 102
            image.pixels[offset + 2] = 112
        }
    }

    return image
}

func webpMeanAbsoluteRgbError(source: *const Image, decoded: *const Image)->u64
{
    var error: u64
    let pixels = cast(u64, source.width) * cast(u64, source.height)
    for pixel in pixels
    {
        let sourceOffset  = pixel * 3
        let decodedOffset = pixel * 4
        for channel in 3
        {
            let a = cast(s32, source.pixels[sourceOffset + channel])
            let b = cast(s32, decoded.pixels[decodedOffset + channel])
            error += cast(u64, Math.abs(a - b))
        }
    }

    return error * 1000 / (pixels * 3)
}

// Every VP8 4x4 luma mode round-trips through its context-coded decision tree.
#test
{
    const Modes: [10] u8 = [Webp.VP8_PRED_DC, Webp.VP8_PRED_TM, Webp.VP8_PRED_VE,
                            Webp.VP8_PRED_HE, Webp.VP8_PRED_RD, Webp.VP8_PRED_VR,
                            Webp.VP8_PRED_LD, Webp.VP8_PRED_VL, Webp.VP8_PRED_HD,
                            Webp.VP8_PRED_HU]
    var writer: Webp.Vp8BoolWriter!{false, false, false}
    for mode, index in Modes
    {
        writer.putY4Mode(mode, mode, Modes[(index + 1) % Modes.count])
    }

    writer.finish()

    let data = cast([*] const u8, writer.bytes.storage())
    var partition: Webp.Vp8Partition
    partition.init(data, cast(u32, writer.bytes.count))
    let probabilities = cast([*] const u8, ref Webp.VP8_PRED_PROB[0])
    for mode, index in Modes
    {
        let top     = mode
        let left    = Modes[(index + 1) % Modes.count]
        let context = probabilities + cast(u64, top) * 90 + cast(u64, left) * 9
        Swag.require(Webp.vp8ReadPredY4(ref partition, context) == mode)
    }

    Swag.require(not partition.unexpectedEnd)
}

// Quality settings trade encoded size for distortion on interface-like artwork.
#test
{
    let image = makeWebpUiCompressionFixture()
    const Qualities: [3] u8 = [40, 70, 95]
    var sizes:         [3] u64
    var compactSizes:  [3] u64
    var errors:        [3] u64
    var compactErrors: [3] u64
    for quality, index in Qualities
    {
        let encoded = expect image.encodeToBytes("ui-quality.webp", Webp.EncodeOptions{compression: .Lossy, quality: quality})
        let decoded = expect Image.decode("ui-quality.webp", encoded.toSlice())
        sizes[index]  = encoded.count
        errors[index] = webpMeanAbsoluteRgbError(ref image, ref decoded)

        let compactOptions = Webp.EncodeOptions{compression: .Lossy, quality: quality, compactLossy: true}
        let compact        = expect image.encodeToBytes("ui-quality-compact.webp", compactOptions)
        let compactDecoded = expect Image.decode("ui-quality-compact.webp", compact.toSlice())
        compactSizes[index]  = compact.count
        compactErrors[index] = webpMeanAbsoluteRgbError(ref image, ref compactDecoded)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), compactDecoded.pixels.toSlice()))
    }

    Swag.require(sizes[0] == 1610 and sizes[1] == 2458 and sizes[2] == 4676)
    Swag.require(errors[0] == 4643 and errors[1] == 2627 and errors[2] == 883)
    Swag.require(compactSizes[0] == 986 and compactSizes[1] == 1380 and compactSizes[2] == 2324)
    for index in sizes.count
    {
        Swag.require(compactSizes[index] <= sizes[index] and compactErrors[index] == errors[index])
    }

    Swag.require(sizes[0] < sizes[1] and sizes[1] < sizes[2])
    Swag.require(errors[0] > errors[1] and errors[1] > errors[2])
}

// Adaptive 4x4 prediction can reduce VP8 size and improve reconstruction on UI art.
#test
{
    let image = makeWebpUiCompressionFixture()
    const Qualities: [2] u8 = [70, 95]
    for quality in Qualities
    {
        let standard = expect image.encodeToBytes("ui-standard.webp",
                                                  Webp.EncodeOptions{compression: .Lossy, quality: quality})
        let adaptive = expect image.encodeToBytes("ui-adaptive.webp",
                                                  Webp.EncodeOptions{compression: .Lossy, quality: quality, adaptiveLossyPrediction: true})
        let standardDecoded = expect Image.decode("ui-standard.webp", standard.toSlice())
        let adaptiveDecoded = expect Image.decode("ui-adaptive.webp", adaptive.toSlice())
        let standardError   = webpMeanAbsoluteRgbError(ref image, ref standardDecoded)
        let adaptiveError   = webpMeanAbsoluteRgbError(ref image, ref adaptiveDecoded)
        Swag.require(adaptive.count <= standard.count)
        Swag.require(adaptiveError <= standardError)

        let compactAdaptive = expect image.encodeToBytes("ui-adaptive-compact.webp",
                                                         Webp.EncodeOptions{compression: .Lossy, quality: quality,
                                                                            compactLossy: true, adaptiveLossyPrediction: true})
        let compactDecoded = expect Image.decode("ui-adaptive-compact.webp", compactAdaptive.toSlice())
        Swag.require(compactAdaptive.count <= standard.count)
        Swag.require(Slice.equals(adaptiveDecoded.pixels.toSlice(), compactDecoded.pixels.toSlice()))
    }
}

// Adaptive prediction lowers the file size and RGB error on a photographic fixture.
#test
{
    let image    = expect Image.load(getTestFixturePath("test-a.jpg"))
    let standard = expect image.encodeToBytes("photo-standard.webp",
                                              Webp.EncodeOptions{compression: .Lossy, quality: 90})
    let adaptive = expect image.encodeToBytes("photo-adaptive.webp",
                                              Webp.EncodeOptions{compression: .Lossy, quality: 90, adaptiveLossyPrediction: true})
    let standardDecoded = expect Image.decode("photo-standard.webp", standard.toSlice())
    let adaptiveDecoded = expect Image.decode("photo-adaptive.webp", adaptive.toSlice())
    Swag.require(adaptive.count < standard.count)
    Swag.require(webpMeanAbsoluteRgbError(ref image, ref adaptiveDecoded) <
                 webpMeanAbsoluteRgbError(ref image, ref standardDecoded))

    let compactAdaptive = expect image.encodeToBytes("photo-adaptive-compact.webp",
                                                     Webp.EncodeOptions{compression: .Lossy, quality: 90,
                                                                        compactLossy: true, adaptiveLossyPrediction: true})
    let compactDecoded = expect Image.decode("photo-adaptive-compact.webp", compactAdaptive.toSlice())
    Swag.require(compactAdaptive.count <= standard.count)
    Swag.require(Slice.equals(adaptiveDecoded.pixels.toSlice(), compactDecoded.pixels.toSlice()))
}

// Directional 4x4 predictors keep diagonal artwork within the standard file size.
#test
{
    const Width  = 96
    const Height = 96
    var image = Image.create(Width, Height, .RGB8)
    for y in Height
    {
        for x in Width
        {
            let offset = cast(u64, (y * Width + x) * 3)
            let phase  = (((x + y) / 6) + ((x - y + Height) / 6)) & 1
            image.pixels[offset]     = phase ? 240 : 16
            image.pixels[offset + 1] = phase ? 52 : 214
            image.pixels[offset + 2] = phase ? 184 : 32
        }
    }

    let standard = expect image.encodeToBytes("diagonal-standard.webp",
                                              Webp.EncodeOptions{compression: .Lossy, quality: 80})
    var searched: ConcatBuffer
    discard expect Webp.encodeLossyVp8Core!{true, false, false, false, true}(ref searched, ref image, 80)
    let directional = expect Image.decode("diagonal-directional.webp", searched.toSlice())
    let adaptive    = expect image.encodeToBytes("diagonal-adaptive.webp",
                                                 Webp.EncodeOptions{compression: .Lossy, quality: 80, adaptiveLossyPrediction: true})
    let decoded = expect Image.decode("diagonal-adaptive.webp", adaptive.toSlice())
    Swag.require(adaptive.count <= standard.count and
                 decoded.width == Width and
                 decoded.height == Height and
                 directional.width == Width and
                 directional.height == Height)

    let compact = expect image.encodeToBytes("diagonal-adaptive-compact.webp",
                                             Webp.EncodeOptions{compression: .Lossy, quality: 80, adaptiveLossyPrediction: true, compactLossy: true})
    let compactDecoded = expect Image.decode("diagonal-adaptive-compact.webp", compact.toSlice())
    Swag.require(compact.count <= standard.count and
                 Slice.equals(decoded.pixels.toSlice(), compactDecoded.pixels.toSlice()))
}

// Adaptive and compact prediction preserve alpha on odd RGBA and grayscale-alpha rows.
#test
{
    const Width  = 129
    const Height = 65
    for format in [PixelFormat.RGBA8, PixelFormat.GrayAlpha8]
    {
        var image    = Image.create(Width, Height, format)
        let channels = image.bytesPerPixel
        for y in Height
        {
            for x in Width
            {
                let offset = cast(u64, (y * Width + x)) * channels
                for channel in channels - 1
                {
                    image.pixels[offset + channel] = cast(u8, ((13 * x + 19 * y + 67 * channel) & 255))
                }

                image.pixels[offset + channels - 1] = cast(u8, (((x / 8 + y / 4) * 47) & 255))
            }
        }

        let standard = expect image.encodeToBytes("odd-alpha-standard.webp",
                                                  Webp.EncodeOptions{compression: .Lossy, quality: 80})
        let adaptive = expect image.encodeToBytes("odd-alpha-adaptive.webp",
                                                  Webp.EncodeOptions{compression: .Lossy, quality: 80, adaptiveLossyPrediction: true})
        let decoded = expect Image.decode("odd-alpha-adaptive.webp", adaptive.toSlice())
        let compact = expect image.encodeToBytes("odd-alpha-adaptive-compact.webp",
                                                 Webp.EncodeOptions{compression: .Lossy, quality: 80, adaptiveLossyPrediction: true, compactLossy: true})
        let compactDecoded = expect Image.decode("odd-alpha-adaptive-compact.webp", compact.toSlice())

        Swag.require(adaptive.count <= standard.count and
                     compact.count <= standard.count and
                     decoded.width == Width and
                     decoded.height == Height and
                     compactDecoded.width == Width and
                     compactDecoded.height == Height)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), compactDecoded.pixels.toSlice()))
        for pixel in Width * Height
        {
            let alpha = image.pixels[cast(u64, pixel * channels + channels - 1)]
            Swag.require(decoded.pixels[4 * pixel + 3] == alpha and compactDecoded.pixels[4 * pixel + 3] == alpha)
        }
    }
}

// Compact VP8 keeps the same reconstruction on photographic RGB and alpha sources.
#test
{
    const FileNames:     [2] string = ["jpeg-440-odd.jpg", "yellow-rose.lossy-with-alpha.webp"]
    const StandardSizes: [2] u64    = [1212, 19890]
    const CompactSizes:  [2] u64    = [978, 19112]
    for fileName, index in FileNames
    {
        let image    = expect Image.load(getTestFixturePath(fileName))
        let standard = expect image.encodeToBytes("photo.webp", Webp.EncodeOptions{compression: .Lossy, quality: 75})
        let compact  = expect image.encodeToBytes("photo-compact.webp",
                                                  Webp.EncodeOptions{compression: .Lossy, quality: 75, compactLossy: true})
        let standardDecoded = expect Image.decode("photo.webp", standard.toSlice())
        let compactDecoded  = expect Image.decode("photo-compact.webp", compact.toSlice())
        Swag.require(standard.count == StandardSizes[index] and compact.count == CompactSizes[index])
        Swag.require(compact.count < standard.count)
        Swag.require(Slice.equals(standardDecoded.pixels.toSlice(), compactDecoded.pixels.toSlice()))
    }
}

// WebP format dispatch selects a lossy VP8 stream and preserves bottom-up image geometry.
#test
{
    const Width  = 31
    const Height = 33
    var rgb: [Width * Height * 3] u8
    for y in Height
    {
        for x in Width
        {
            let offset = (y * Width + x) * 3
            let level  = y < Height / 2 ? 152 : 0
            rgb[offset]     = cast(u8, (level + ((19 * x + 7 * y) & 63)))
            rgb[offset + 1] = cast(u8, (level + ((3 * x + 31 * y) & 63)))
            rgb[offset + 2] = cast(u8, (level + ((10 * x + 23 * y) & 63)))
        }
    }

    let image = Image.create(Width, Height, .RGB8, rgb)
    var sizes: [2] u64
    for index in 2
    {
        let options = Webp.EncodeOptions{compression: .Lossy, quality: cast(u8, index * 100)}
        let encoded = expect image.encodeToBytes("lossy-odd.webp", options)
        Swag.require(encoded[12] == 'V' and encoded[13] == 'P' and encoded[14] == '8' and encoded[15] == ' ')
        let decoded = expect Image.decode("lossy-odd.webp", encoded.toSlice())
        Swag.require(decoded.width == Width and decoded.height == Height)
        Swag.require(decoded.pixelColor(0, 0).r < decoded.pixelColor(0, Height - 1).r)
        sizes[index] = encoded.count
    }

    Swag.require(sizes[1] > sizes[0])
    let implicit = expect image.encodeToBytes("lossless-default.webp")
    let explicit = expect image.encodeToBytes("lossless-explicit.webp", Webp.EncodeOptions{})
    Swag.require(implicit[15] == 'L' and implicit.count == explicit.count)
    for i in implicit.count
    {
        Swag.require(implicit[i] == explicit[i])
    }
}

// WebP lossy options validate format, quality and the 14-bit dimensions.
#test
{
    let image       = Image.create(1, 1, .RGB8, [11_u8, 33, 55])
    let unsupported = Image.create(1, 1, .Gray16)
    let wide        = Image.create(16384, 1, .RGB8)
    let supported   = Webp.EncodeOptions{compression: .Lossy}
    var failure: Swag.Error
    discard catch image.encodeToBytes("invalid.webp", Webp.EncodeOptions{compression: .Lossy, quality: 101}) into failure
    Swag.require(failure.value() is BadParameterError)
    discard catch image.encodeToBytes("invalid.webp", 75_u8) into failure
    Swag.require(failure.value() is BadParameterError)
    discard catch unsupported.encodeToBytes("invalid.webp", supported) into failure
    Swag.require(failure.value() is UnsupportedFormatError)
    discard catch wide.encodeToBytes("invalid.webp", supported) into failure
    Swag.require(failure.value() is UnsupportedFormatError)

    let encoded = expect image.encodeToBytes("lossy-single.webp", supported)
    let decoded = expect Image.decode("lossy-single.webp", encoded.toSlice())
    Swag.require(decoded.width == 1 and decoded.height == 1 and decoded.pixels.count == 4)
    let compact = expect image.encodeToBytes("lossy-single-compact.webp",
                                             Webp.EncodeOptions{compression: .Lossy, compactLossy: true})
    Swag.require(Slice.equals(encoded.toSlice(), compact.toSlice()))
}

// Exact predictor matches skip transforms without changing the VP8 bitstream.
#test
{
    const Width  = 65
    const Height = 61
    var image = Image.create(Width, Height, .RGB8)
    for pixel in Width * Height
    {
        image.pixels[pixel * 3]     = 51
        image.pixels[pixel * 3 + 1] = 128
        image.pixels[pixel * 3 + 2] = 203
    }

    var reference, candidate, production: ConcatBuffer
    discard expect Webp.encodeLossyVp8Core!{false, false, false, false, false}(ref reference, ref image, 100)
    let shortcutCount = expect Webp.encodeLossyVp8Core!{true, true, false, false, false}(ref candidate, ref image, 100)
    discard expect Webp.encodeLossyVp8Core!{true, false, false, false, false}(ref production, ref image, 100)

    Swag.require(shortcutCount > 0)
    Swag.require(Slice.equals(reference.toSlice(), candidate.toSlice()))
    Swag.require(Slice.equals(reference.toSlice(), production.toSlice()))
}

// Flat blocks beside a textured block keep VP8 shortcut contexts byte-exact.
#test
{
    const Width  = 33
    const Height = 35
    var image = Image.create(Width, Height, .RGB8)
    for y in Height
    {
        for x in Width
        {
            let offset = (y * Width + x) * 3
            if x < 16 and y < 16
            {
                image.pixels[offset]     = cast(u8, (19 + ((13 * x + 3 * y) & 63)))
                image.pixels[offset + 1] = cast(u8, (73 + ((5 * x + 11 * y) & 63)))
                image.pixels[offset + 2] = cast(u8, (147 + ((7 * x + 17 * y) & 63)))
            }
            else if x < 16
            {
                image.pixels[offset]     = 40
                image.pixels[offset + 1] = 120
                image.pixels[offset + 2] = 200
            }
            else if y < 16
            {
                image.pixels[offset]     = 190
                image.pixels[offset + 1] = 35
                image.pixels[offset + 2] = 80
            }
            else
            {
                image.pixels[offset]     = 67
                image.pixels[offset + 1] = 181
                image.pixels[offset + 2] = 92
            }
        }
    }

    var reference, candidate, production: ConcatBuffer
    discard expect Webp.encodeLossyVp8Core!{false, false, false, false, false}(ref reference, ref image, 100)
    let shortcutCount = expect Webp.encodeLossyVp8Core!{true, true, false, false, false}(ref candidate, ref image, 100)
    discard expect Webp.encodeLossyVp8Core!{true, false, false, false, false}(ref production, ref image, 100)

    Swag.require(shortcutCount > 0)
    Swag.require(Slice.equals(reference.toSlice(), candidate.toSlice()))
    Swag.require(Slice.equals(reference.toSlice(), production.toSlice()))

    let encoded = expect image.encodeToBytes("mixed-predictor.webp", Webp.EncodeOptions{compression: .Lossy, quality: 100})
    let decoded = expect Image.decode("mixed-predictor.webp", encoded.toSlice())
    Swag.require(decoded.width == Width and decoded.height == Height)
}

// The compressed alpha layer preserves every source value across odd-sized rows.
#test
{
    const Width  = 129
    const Height = 65
    let settings = Webp.EncodeOptions{compression: .Lossy}
    for format in [PixelFormat.RGBA8, PixelFormat.BGRA8, PixelFormat.GrayAlpha8]
    {
        var image    = Image.create(Width, Height, format)
        let channels = image.bytesPerPixel
        for y in Height
        {
            for x in Width
            {
                let offset = cast(u64, (y * Width + x)) * channels
                let alpha  = cast(u8, (((x / 8 + y / 4) * 47) & 255))
                for channel in channels - 1
                {
                    image.pixels[offset + channel] = cast(u8, ((17 * x + 23 * y + 71 * channel) & 255))
                }

                image.pixels[offset + channels - 1] = alpha
            }
        }

        let encoded   = expect image.encodeToBytes("lossy-alpha.webp", settings)
        let container = expect Webp.parseContainer(encoded.toSlice())
        Swag.require(container.image.kind == Webp.WEBP_FOURCC_VP8 and
                     container.hasExtendedHeader and
                     container.expectsAlpha)
        Swag.require(container.canvasWidth == Width and container.canvasHeight == Height)
        let packed = unwrap container.alpha.data
        Swag.require(packed[0] == 1 and container.alpha.size < Width * Height + 1)
        let decoded = expect Image.decode("lossy-alpha.webp", encoded.toSlice())
        Swag.require(decoded.width == Width and decoded.height == Height)
        for pixel in Width * Height
        {
            Swag.require(decoded.pixels[4 * pixel + 3] == image.pixels[channels * pixel + channels - 1])
        }
    }
}

// A one-pixel alpha layer fits in the raw representation without losing transparency.
#test
{
    let input     = Image.create(1, 1, .RGBA8, [219_u8, 41, 79, 0])
    let settings  = Webp.EncodeOptions{compression: .Lossy, quality: 100}
    let encoded   = expect input.encodeToBytes("lossy-transparent.webp", settings)
    let container = expect Webp.parseContainer(encoded.toSlice())
    let packed    = unwrap container.alpha.data
    Swag.require(container.alpha.size == 2 and packed[0] == 0 and packed[1] == 0)
    let decoded = expect Image.decode("lossy-transparent.webp", encoded.toSlice())
    Swag.require(decoded.pixels[3] == 0)
}

// Opaque input selects the same VP8 bitstream regardless of RGB channel order.
#test
{
    const Width  = 17
    const Height = 3
    let choices = Webp.EncodeOptions{compression: .Lossy, quality: 100}
    var rgb     = Image.create(Width, Height, .RGB8)
    for i in rgb.byteCount
    {
        rgb.pixels[i] = cast(u8, ((71 * i + 55) & 255))
    }

    // One full-width macroblock and one cropped edge exercise both conversion paths.
    let bgr  = rgb.convertedTo(.BGR8)
    let rgba = rgb.convertedTo(.RGBA8)
    let bgra = rgb.convertedTo(.BGRA8)
    for compact in [false, true]
    {
        var options = choices
        options.compactLossy = compact
        let expected = expect rgb.encodeToBytes("opaque.webp", options)
        for image in [ref bgr, ref rgba, ref bgra]
        {
            let observed = expect image.encodeToBytes("opaque.webp", options)
            Swag.require(observed.count == expected.count and observed[15] == ' ')
            for index in expected.count
            {
                Swag.require(observed[index] == expected[index])
            }
        }

        let gray        = Image.create(1, 1, .Gray8, [112_u8])
        let grayRgb     = Image.create(1, 1, .RGB8, [112_u8, 112, 112])
        let encodedGray = expect gray.encodeToBytes("gray.webp", options)
        let encodedRgb  = expect grayRgb.encodeToBytes("gray.webp", options)
        Swag.require(encodedGray.count == encodedRgb.count)
        for index in encodedGray.count
        {
            Swag.require(encodedGray[index] == encodedRgb[index])
        }
    }
}

// All gray values match the RGB path in complete macroblocks and at odd edges.
#test
{
    const Sizes: [2] {width: s32, height: s32} = [{16, 16}, {17, 19}]
    for size in Sizes
    {
        for alpha in [false, true]
        {
            var gray          = Image.create(size.width, size.height, alpha ? .GrayAlpha8 : .Gray8)
            var color         = Image.create(size.width, size.height, alpha ? .RGBA8 : .RGB8)
            let grayChannels  = gray.bytesPerPixel
            let colorChannels = color.bytesPerPixel
            for i in cast(u64, size.width * size.height)
            {
                let value   = cast #wrap(u8, i)
                let grayAt  = i * grayChannels
                let colorAt = i * colorChannels
                gray.pixels[grayAt] = value
                for channel in 3
                {
                    color.pixels[colorAt + channel] = value
                }

                if alpha
                {
                    let opacity = cast #wrap(u8, 73 * i + 11)
                    gray.pixels[grayAt + 1]   = opacity
                    color.pixels[colorAt + 3] = opacity
                }
            }

            for quality in [0_u8, 80_u8, 100_u8]
            {
                for compact in [false, true]
                {
                    let options  = Webp.EncodeOptions{compression: .Lossy, quality: quality, compactLossy: compact}
                    let actual   = expect gray.encodeToBytes("gray.webp", options)
                    let expected = expect color.encodeToBytes("gray.webp", options)
                    if compact
                    {
                        let actualDecoded           = expect Image.decode("gray.webp", actual.toSlice())
                        let expectedDecoded         = expect Image.decode("gray.webp", expected.toSlice())
                        let standardOptions         = Webp.EncodeOptions{compression: .Lossy, quality: quality}
                        let actualStandard          = expect gray.encodeToBytes("gray-standard.webp", standardOptions)
                        let expectedStandard        = expect color.encodeToBytes("rgb-standard.webp", standardOptions)
                        let actualStandardDecoded   = expect Image.decode("gray-standard.webp", actualStandard.toSlice())
                        let expectedStandardDecoded = expect Image.decode("rgb-standard.webp", expectedStandard.toSlice())
                        Swag.require(actual.count <= actualStandard.count and expected.count <= expectedStandard.count)
                        Swag.require(Slice.equals(actualDecoded.pixels.toSlice(), actualStandardDecoded.pixels.toSlice()))
                        Swag.require(Slice.equals(expectedDecoded.pixels.toSlice(), expectedStandardDecoded.pixels.toSlice()))
                        Swag.require(Slice.equals(actualDecoded.pixels.toSlice(), expectedDecoded.pixels.toSlice()))
                    }
                    else
                    {
                        Swag.require(Slice.equals(actual.toSlice(), expected.toSlice()))
                    }
                }
            }
        }
    }
}

// The first partition retains its exact bytes after repeated DC macroblock modes.
#test
{
    const Cases: [4] {width, height: s32, quality, quantizerByte: u8, partitionBytes: u32} =
        [{1, 1, 100, 0x00, 7}, {17, 33, 80, 0x32, 10}, {65, 49, 0, 0xFE, 17}, {521, 65, 80, 0x32, 91}]
    for sample in Cases
    {
        let image = Image.create(sample.width, sample.height, .Gray8)
        Memory.clear(image.pixels.storage(), image.byteCount)
        let options   = Webp.EncodeOptions{compression: .Lossy, quality: sample.quality}
        let packet    = expect image.encodeToBytes("control.webp", options)
        let container = expect Webp.parseContainer(packet.toSlice())
        let payload   = unwrap container.image.data
        Swag.require(container.image.kind == Webp.WEBP_FOURCC_VP8 and container.image.size >= 10)
        let size = Webp.readU24(payload) >> 5
        Swag.require(size == sample.partitionBytes and 10 + size <= container.image.size)
        for i in size
        {
            Swag.require(payload[10 + i] == (i == 2 ? sample.quantizerByte : 0))
        }
    }
}
