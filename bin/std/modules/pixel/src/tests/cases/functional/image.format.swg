#global if #command == Swag.CompilerCommand.Test

using Swag, Core

const PackedFormats: [18] PixelFormat = [
    .Gray8, .GrayAlpha8, .Gray16, .GrayAlpha16, .GrayF16, .GrayAlphaF16, .GrayF32, .GrayAlphaF32,
    .BGR8, .BGRA8, .RGB8, .RGBA8, .RGB16, .RGBA16, .RGBF16, .RGBAF16, .RGBF32, .RGBAF32]

// ImageFormat.matches compares the extension only, case-insensitively, and a format
// declaring several spellings claims every one of them.
#test
{
    let png = ImageFormat{"PNG", ".png"}
    Swag.require(png.matches("capture.png"))
    Swag.require(png.matches("C:/a folder/CAPTURE.PNG"))
    Swag.require(not png.matches("capture.jpg"))
    Swag.require(not png.matches("png"))
    Swag.require(not png.matches("capture"))
    Swag.require(not png.matches(""))

    let jpeg = ImageFormat{"JPEG", ".jpg;.jpeg"}
    Swag.require(jpeg.matches("photo.jpg"))
    Swag.require(jpeg.matches("photo.jpeg"))
    Swag.require(Image.canLoad("photo.JPE"))
    Swag.require(Image.canLoad("photo.jfif"))
    Swag.require(Image.canLoad("photo.jif") and Image.canLoad("photo.jfi"))
    Swag.require(Image.canSave("photo.jif") and Image.canSave("photo.jfi"))
}

// Every packed format publishes exact storage geometry and alpha/sample traits.
#test
{
    Swag.require(cast(u8, PixelFormat.BGR8) == 0 and cast(u8, PixelFormat.BGRA8) == 1)
    Swag.require(cast(u8, PixelFormat.RGB8) == 2 and cast(u8, PixelFormat.RGBA8) == 3)
    Swag.require(cast(u8, PixelFormat.Yuv420) == 4)

    const Bits:      [18] u8   = [8, 16, 16, 32, 16, 32, 32, 64, 24, 32, 24, 32, 48, 64, 48, 64, 96, 128]
    const Channels:  [18] u8   = [1, 2, 1, 2, 1, 2, 1, 2, 3, 4, 3, 4, 3, 4, 3, 4, 3, 4]
    const Alpha:     [18] bool = [false, true, false, true, false, true, false, true, false, true, false, true, false, true, false, true, false, true]
    const Float:     [18] bool = [false, false, false, false, true, true, true, true, false, false, false, false, false, false, true, true, true, true]
    const Integer:   [18] bool = [true, true, true, true, false, false, false, false, true, true, true, true, true, true, false, false, false, false]
    const Grayscale: [18] bool = [true, true, true, true, true, true, true, true, false, false, false, false, false, false, false, false, false, false]
    for format, index in PackedFormats
    {
        Swag.require(format.isPacked())
        Swag.require(format.bitsPerPixel() == Bits[index])
        Swag.require(format.channels() == Channels[index])
        Swag.require(format.hasAlpha() == Alpha[index])
        Swag.require(format.isFloat() == Float[index])
        Swag.require(format.isNormalizedInteger() == Integer[index])
        Swag.require(format.isGrayscale() == Grayscale[index])
    }

    Swag.require(not PixelFormat.Yuv420.isPacked())
    Swag.require(not PixelFormat.Yuv420.isFloat() and not PixelFormat.Yuv444.isFloat())
    Swag.require(not PixelFormat.Yuv420.isNormalizedInteger() and not PixelFormat.Yuv444.isNormalizedInteger())
    Swag.require(not PixelFormat.Yuv420.isGrayscale() and not PixelFormat.Yuv444.isGrayscale())
}

// Conversion preserves logical 8-bit colors through integer, half, full-float, and grayscale storage.
#test
{
    var source = Image.create(2, 1, .RGBA8)
    let pixels = source.pixels.storage()
    pixels[0] = 12
    pixels[1] = 91
    pixels[2] = 203
    pixels[3] = 77
    pixels[4] = 240
    pixels[5] = 33
    pixels[6] = 8
    pixels[7] = 255

    for format in [PixelFormat.RGB16, PixelFormat.RGBA16, PixelFormat.RGBF16, PixelFormat.RGBAF16, PixelFormat.RGBF32, PixelFormat.RGBAF32]
    {
        let converted = source.convertedTo(format)
        let restored  = converted.convertedTo(.RGBA8)
        for x in 2
        {
            let expected = source.pixelColor(x, 0)
            let actual   = restored.pixelColor(x, 0)
            Swag.require(actual.r == expected.r and actual.g == expected.g and actual.b == expected.b)
            Swag.require(actual.a == (format.hasAlpha() ? expected.a : 255))
        }
    }

    let gray = source.convertedTo(.GrayAlpha8)
    Swag.require(gray.pixelFormat == .GrayAlpha8 and gray.bytesPerPixel == 2)
    Swag.require(gray.pixelColor(0, 0).a == 77)
    Swag.require(gray.pixelColor(0, 0).r == gray.pixelColor(0, 0).g and gray.pixelColor(0, 0).g == gray.pixelColor(0, 0).b)
}

// Binary16 conversion keeps normal, subnormal, signed-zero, infinity, and NaN classes.
#test
{
    // The exact halfway point between zero and the smallest half subnormal rounds to even zero.
    // Its adjacent binary32 values prove that the interval above it rounds up, preserving sign.
    Swag.require(floatToHalf(cast #bit (f32, 0x32FFFFFF_u32)) == 0)
    Swag.require(floatToHalf(cast #bit (f32, 0x33000000_u32)) == 0)
    Swag.require(floatToHalf(cast #bit (f32, 0x33000001_u32)) == 1)
    Swag.require(floatToHalf(cast #bit (f32, 0xB2FFFFFF_u32)) == 0x8000)
    Swag.require(floatToHalf(cast #bit (f32, 0xB3000000_u32)) == 0x8000)
    Swag.require(floatToHalf(cast #bit (f32, 0xB3000001_u32)) == 0x8001)

    // Rounding around the largest subnormal keeps the tie-to-even boundary at 0x0400.
    Swag.require(floatToHalf(cast #bit (f32, 0x387FDFFF_u32)) == 0x03FF)
    Swag.require(floatToHalf(cast #bit (f32, 0x387FE000_u32)) == 0x0400)
    Swag.require(floatToHalf(cast #bit (f32, 0x387FE001_u32)) == 0x0400)
    Swag.require(floatToHalf(cast #bit (f32, 0xB87FDFFF_u32)) == 0x83FF)
    Swag.require(floatToHalf(cast #bit (f32, 0xB87FE000_u32)) == 0x8400)
    Swag.require(floatToHalf(cast #bit (f32, 0xB87FE001_u32)) == 0x8400)

    // The overflow midpoint rounds to infinity, the even neighbor of max finite.
    Swag.require(floatToHalf(cast #bit (f32, 0x477FEFFF_u32)) == 0x7BFF)
    Swag.require(floatToHalf(cast #bit (f32, 0x477FF000_u32)) == 0x7C00)
    Swag.require(floatToHalf(cast #bit (f32, 0x477FF001_u32)) == 0x7C00)

    for value in [0.0_f32, -0.0_f32, 1.0_f32, -2.0_f32, 0.00006103515625_f32, 0.000000059604645_f32, 65504.0_f32]
    {
        let restored = halfToFloat(floatToHalf(value))
        Swag.require(cast #bit (u32, restored) == cast #bit (u32, value))
    }

    let positiveInfinity = cast #bit (f32, 0x7F800000_u32)
    let nan = cast #bit (f32, 0x7FC01234_u32)
    Swag.require(cast #bit (u32, halfToFloat(floatToHalf(positiveInfinity))) == 0x7F800000)
    Swag.require(halfToFloat(floatToHalf(nan)) != halfToFloat(floatToHalf(nan)))
}

// Alpha association is explicit and converts stored samples while preserving logical color.
#test
{
    const Bytes: [4] u8 = [200, 100, 50, 128]
    let straight      = Image.create(1, 1, .RGBA8, Bytes)
    let premultiplied = straight.convertedAlphaTo(.Premultiplied)
    Swag.require(straight.alphaMode == .Straight)
    Swag.require(premultiplied.alphaMode == .Premultiplied)
    Swag.require(Math.abs(cast(s32, premultiplied.pixels.storage()[0]) - 100) <= 1)
    Swag.require(Math.abs(cast(s32, premultiplied.pixels.storage()[1]) - 50) <= 1)
    Swag.require(Math.abs(cast(s32, premultiplied.pixels.storage()[2]) - 25) <= 1)
    let logical = premultiplied.pixelColor(0, 0)
    Swag.require(Math.abs(cast(s32, logical.r) - 200) <= 1)
    Swag.require(Math.abs(cast(s32, logical.g) - 100) <= 1)
    Swag.require(Math.abs(cast(s32, logical.b) - 50) <= 1)
    Swag.require(logical.a == 128)

    let restored = premultiplied.convertedAlphaTo(.Straight)
    Swag.require(restored.alphaMode == .Straight)
    Swag.require(Math.abs(cast(s32, restored.pixels.storage()[0]) - 200) <= 1)
    Swag.require(Math.abs(cast(s32, restored.pixels.storage()[1]) - 100) <= 1)
    Swag.require(Math.abs(cast(s32, restored.pixels.storage()[2]) - 50) <= 1)
    Swag.require(restored.pixels.storage()[3] == 128)
}

// Packed 8-bit alpha conversion agrees with the scalar logical-color helpers for every sample.
#test
{
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        var source = Image.create(256, 256, format, alphaMode: .Premultiplied)
        let pixels = source.pixels.storage()
        for alpha in 256
        {
            for sample in 256
            {
                let pixel = pixels + (alpha * 256 + sample) * 4
                pixel[0] = cast(u8, sample)
                pixel[1] = cast(u8, 255 - sample)
                pixel[2] = cast #wrap(u8, sample * 73)
                pixel[3] = cast(u8, alpha)
            }
        }

        var metadata: ImageMetadata
        metadata.signature = 73
        metadata.tag       = "alpha-test"
        metadata.value.add(0x5A_u8)
        source.metadata.add(#move metadata)

        let before = Hash.Crc32.compute(source.pixels.toSlice())
        let copy   = source.convertedAlphaTo(.Straight)
        Swag.require(copy.alphaMode == .Straight and copy.pixelFormat == format)
        Swag.require(copy.width == source.width and copy.height == source.height)
        Swag.require(copy.metadata.count == 1 and copy.metadata[0].signature == 73)
        Swag.require(copy.metadata[0].isTag("alpha-test"))
        Swag.require(copy.metadata[0].value.count == 1 and copy.metadata[0].value[0] == 0x5A)
        Swag.require(source.alphaMode == .Premultiplied)
        Swag.require(Hash.Crc32.compute(source.pixels.toSlice()) == before)

        var inPlace = source
        inPlace.convertAlphaTo(.Straight)
        Swag.require(inPlace.alphaMode == .Straight)
        Swag.require(Memory.compare(copy.pixels.storage(), inPlace.pixels.storage(), copy.byteCount) == 0)

        let converted = copy.pixels.storage()
        for i in 256 * 256
        {
            var expected: [4] u8
            let logical = readLogicalPixelValue(pixels + i * 4, format, .Premultiplied)
            writePixelValue(ref expected[0], format, logical)
            Swag.require(Memory.compare(converted + i * 4, ref expected[0], 4) == 0)
        }
    }
}

// Converting a fully transparent pixel clears hidden RGB in either alpha association.
#test
{
    const hiddenRgb: [4] u8 = [123, 45, 67, 0]
    var straight = Image.create(1, 1, .RGBA8, hiddenRgb)
    straight.convertAlphaTo(.Premultiplied)
    Swag.require(straight.alphaMode == .Premultiplied)
    Swag.require(straight.pixels.storage()[0] == 0 and
                 straight.pixels.storage()[1] == 0 and
                 straight.pixels.storage()[2] == 0 and
                 straight.pixels.storage()[3] == 0)

    var malformedPremultiplied = Image.create(1, 1, .RGBA8, hiddenRgb, alphaMode: .Premultiplied)
    malformedPremultiplied.convertAlphaTo(.Straight)
    Swag.require(malformedPremultiplied.alphaMode == .Straight)
    Swag.require(malformedPremultiplied.pixels.storage()[0] == 0 and
                 malformedPremultiplied.pixels.storage()[1] == 0 and
                 malformedPremultiplied.pixels.storage()[2] == 0 and
                 malformedPremultiplied.pixels.storage()[3] == 0)
    Swag.require(malformedPremultiplied.pixelColor(0, 0) == Color.fromArgb(0, 0, 0, 0))
}

// Every registered encoder and decoder declares a usable format, and the declared
// extensions are exactly what canSave/canLoad accept: the registry has one source of
// truth, so a format list built for a file dialog cannot offer an unwritable filter.
#test
{
    let encodable = Image.encodableFormats()
    Swag.require(encodable.count >= 12)
    for ref format in encodable
    {
        Swag.require(format.name.count != 0)
        for ext in Tokenize.split(format.extensions, ';'_rune)
        {
            Swag.require(Utf8.startsWith(ext, "."))
            Swag.require(Image.canSave(Format.toString("image%", ext)))
        }
    }

    let decodable = Image.decodableFormats()
    Swag.require(decodable.count >= 13)
    for ref format in decodable
    {
        Swag.require(format.name.count != 0)
        for ext in Tokenize.split(format.extensions, ';'_rune)
        {
            Swag.require(Utf8.startsWith(ext, "."))
            Swag.require(Image.canLoad(Format.toString("image%", ext)))
        }
    }
}

// An extension no registered codec claims is rejected by both halves of the registry,
// and the matching encode/decode entry points fail rather than picking an arbitrary codec.
#test
{
    Swag.require(not Image.canSave("capture.unknown"))
    Swag.require(not Image.canLoad("capture.unknown"))
    Swag.require(not Image.canSave("capture"))

    var img = Image.create(2, 2, .RGBA8)
    img.clear()
    var errEncodeOutcome: Swag.Error
    discard catch img.encode("capture.unknown") into errEncodeOutcome
    let errEncode = errEncodeOutcome.value()
    Swag.require(errEncode != null)

    var errDecodeOutcome: Swag.Error
    discard catch Image.decode("capture.unknown", img.pixels.toSlice()) into errDecodeOutcome
    let errDecode = errDecodeOutcome.value()
    Swag.require(errDecode != null)
}

// Packed formats participate in the same geometric transforms without assuming a
// three- or four-byte pixel. Reversible transforms must preserve every storage bit.
#test
{
    for format in PackedFormats
    {
        var source = Image.create(4, 4, format)
        for i in source.byteCount
        {
            source.pixels.storage()[i] = cast(u8, ((i * 29 + 7) & 0xFF))
        }

        let mirrored = source.mirrored().mirrored()
        let flipped  = source.flipped().flipped()
        let turned   = source.rotated(.Clockwise90).rotated(.Clockwise270)
        Swag.require(Memory.compare(source.pixels.storage(), mirrored.pixels.storage(), source.byteCount) == 0)
        Swag.require(Memory.compare(source.pixels.storage(), flipped.pixels.storage(), source.byteCount) == 0)
        Swag.require(Memory.compare(source.pixels.storage(), turned.pixels.storage(), source.byteCount) == 0)

        let nearest = source.resized(7, 5, .Nearest)
        let smooth  = source.resized(3, 3, .Bilinear)
        let half    = source.halved()
        assertImage(nearest, 7, 5, format)
        assertImage(smooth, 3, 3, format)
        assertImage(half, 2, 2, format)
    }
}

// Every packed representation can convert to every other packed representation.
// Alpha association survives when both sides can express alpha and otherwise resets
// to the only meaningful straight representation.
#test
{
    for sourceFormat in PackedFormats
    {
        var source = Image.create(3, 2, sourceFormat)
        source.fill(Color.fromArgb(137, 31, 109, 223))
        if sourceFormat.hasAlpha()
        {
            source.convertAlphaTo(.Premultiplied)
        }

        for destinationFormat in PackedFormats
        {
            let converted = source.convertedTo(destinationFormat)
            assertImage(converted, 3, 2, destinationFormat)
            let expectedAlphaMode = sourceFormat.hasAlpha() and destinationFormat.hasAlpha() ? AlphaMode.Premultiplied : AlphaMode.Straight
            Swag.require(converted.alphaMode == expectedAlphaMode)
        }
    }
}

// Filters use a precision-aware scalar path outside their optimized 8-bit cases.
// This exercises grayscale, integer, HDR, and premultiplied-alpha storage through
// every color/filter family and verifies that the format contract stays intact.
#test
{
    for format in PackedFormats
    {
        var image = Image.create(4, 4, format)
        image.fillGradient(Color.fromArgb(64, 10, 40, 90), Color.fromArgb(220, 230, 170, 30))
        image.fillGradient(Color.fromArgb(10, 20, 30, 40), Color.fromArgb(50, 60, 70, 80), Color.fromArgb(90, 100, 110, 120), Color.fromArgb(130, 140, 150, 160))
        image.fillHsl(.HueSaturation)
        image.invert()
        image.fade(Color.fromRgb(20, 80, 140), 0.25)
        image.contrast(0.2)
        image.gamma(1.8)
        image.lightness(0.1)
        image.grayscale(0.4)
        image.colorize(0.7, 0.6, 0.5)
        image.setChannel(.Green, .MeanRGB)
        image.applyKernel(.GaussianBlur3x3Light)
        assertImage(image, 4, 4, format)

        if format.hasAlpha()
        {
            image.convertAlphaTo(.Premultiplied)
            image.fade(Color.fromArgb(100, 30, 60, 90), 0.3)
            image.keyOutGround(Color.fromRgb(0, 0, 0), Color.fromRgb(255, 255, 255))
            image.setAlpha(96)
            Swag.require(image.alphaMode == .Premultiplied)
            image.setTransparentColor(Color.fromRgb(12, 34, 56))
            Swag.require(image.alphaMode == .Straight)
        }
    }
}

// Region mixing converts compatible packed formats and alpha associations on the fly.
#test
{
    var source = Image.create(2, 2, .RGBAF32)
    source.fill(Color.fromArgb(128, 240, 80, 20))
    source.convertAlphaTo(.Premultiplied)

    for format in [PixelFormat.Gray8, PixelFormat.GrayAlpha8, PixelFormat.BGR8, PixelFormat.BGRA8,
                   PixelFormat.RGB16, PixelFormat.RGBA16, PixelFormat.RGBF16, PixelFormat.RGBAF32]
    {
        var destination = Image.create(3, 3, format)
        destination.fill(Color.fromArgb(200, 10, 30, 50))
        destination.mix(source, 1, 1, .Copy)
        destination.mix(source, 0, 0, .SourceOver)
        assertImage(destination, 3, 3, format)
    }
}

// Splitting a large image into alpha batches preserves the whole packed buffer.
#test
{
    var image = Image.create(4097, 4097, .BGRA8, alphaMode: .Premultiplied)
    let words = cast([*] u32, image.pixels.storage())
    let count = image.byteCount / 4
    var state = 0x7892B1FD_u32
    for index in count
    {
        state        = state * #wrap 1664525 + #wrap 1013904223
        words[index] = state
    }

    var expected = image.pixels
    PackedPixel.writeStraightAlpha8(expected.storage(), expected.storage(), count, false)
    image.convertAlphaTo(.Straight)
    Swag.require(image.alphaMode == .Straight)
    Swag.require(Memory.compare(image.pixels.storage(), expected.storage(), image.byteCount) == 0)
}

// An opaque alpha conversion preserves RGB, including a partial vector at the row end.
#test
{
    for opaque in [true, false]
    {
        var image = Image.create(41, 25, .RGBA8, alphaMode: .Premultiplied)
        let words = cast([*] u32, image.pixels.storage())
        let count = image.byteCount / 4
        for i in count
        {
            words[i] = 0xFF132F5C
        }

        if not opaque
        {
            words[count - 1] &= 0x00FFFFFF
        }

        image.convertAlphaTo(.Straight)
        Swag.require(image.alphaMode == .Straight)
        for i in count - 1
        {
            Swag.require(words[i] == 0xFF132F5C)
        }

        Swag.require(words[count - 1] == (opaque ? 0xFF132F5C_u32 : 0_u32))
    }
}

// The wide opacity scan reads only valid packed pixels at every possible tail length.
#test
{
    for format in [PixelFormat.RGBA8, PixelFormat.BGRA8]
    {
        for tail in 8_u64
        {
            let count = 1024 + tail
            for opaque in [true, false]
            {
                var image = Image.create(cast(s32, count), 1, format, alphaMode: .Premultiplied)
                let words = cast([*] u32, image.pixels.storage())
                for i in count
                {
                    words[i] = 0xFF132F5C
                }

                // Keep both endpoints opaque to reach the vector or overlapping tail read.
                let transparent = count - 2
                if not opaque
                {
                    words[transparent] &= 0x00FFFFFF
                }

                image.convertAlphaTo(.Straight)
                Swag.require(image.alphaMode == .Straight)
                for i in count
                {
                    let expected = not opaque and i == transparent ? 0_u32 : 0xFF132F5C_u32
                    Swag.require(words[i] == expected)
                }
            }
        }
    }
}
