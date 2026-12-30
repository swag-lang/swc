#global #[Swag.StrictSafety]
using Swag, Core

private func referenceHalfSize(source: *const Image)->Image
{
    var result: #returntype = Image.create(source.width / 2, source.height / 2, source.pixelFormat, alphaMode: source.alphaMode)
    let sourceRow0 = source.pixels.toSlice()
    for y in result.height
    {
        let row0      = sourceRow0[cast(u64, y * 2) * cast(u64, source.rowStride) until sourceRow0.count]
        let row1      = row0[source.rowStride until row0.count]
        let targetRow = result.pixels.toSlice()[cast(u64, y) * cast(u64, result.rowStride) until result.pixels.count]
        for x in result.width
        {
            let x0      = cast(u64, x * 2) * source.bytesPerPixel
            let p0      = readPixelValue(row0[x0 until x0 + source.bytesPerPixel], source.pixelFormat)
            let p1      = readPixelValue(row0[x0 + source.bytesPerPixel until x0 + source.bytesPerPixel + source.bytesPerPixel], source.pixelFormat)
            let p2      = readPixelValue(row1[x0 until x0 + source.bytesPerPixel], source.pixelFormat)
            let p3      = readPixelValue(row1[x0 + source.bytesPerPixel until x0 + source.bytesPerPixel + source.bytesPerPixel], source.pixelFormat)
            let average = PixelValue{
                (p0.r + p1.r + p2.r + p3.r) * 0.25,
                (p0.g + p1.g + p2.g + p3.g) * 0.25,
                (p0.b + p1.b + p2.b + p3.b) * 0.25,
                (p0.a + p1.a + p2.a + p3.a) * 0.25}
            writePixelValue(targetRow[cast(u64, x) * result.bytesPerPixel until cast(u64, x) * result.bytesPerPixel + result.bytesPerPixel], result.pixelFormat, average)
        }
    }

    return result
}

#test
{
    const pixels = [
        10_u8, 20_u8, 30_u8, 40_u8, 50_u8, 60_u8, 70_u8, 80_u8, 90_u8, 100_u8, 110_u8, 120_u8, 130_u8, 140_u8, 150_u8, 160_u8,
        20_u8, 30_u8, 40_u8, 50_u8, 60_u8, 70_u8, 80_u8, 90_u8, 100_u8, 110_u8, 120_u8, 130_u8, 140_u8, 150_u8, 160_u8, 170_u8,
        30_u8, 40_u8, 50_u8, 60_u8, 70_u8, 80_u8, 90_u8, 100_u8, 110_u8, 120_u8, 130_u8, 140_u8, 150_u8, 160_u8, 170_u8, 180_u8,
        40_u8, 50_u8, 60_u8, 70_u8, 80_u8, 90_u8, 100_u8, 110_u8, 120_u8, 130_u8, 140_u8, 150_u8, 160_u8, 170_u8, 180_u8, 190_u8]

    let src = makeImage(4, 4, .RGBA8, pixels)
    let out = src.halved()
    assertImage(out, 2, 2, .RGBA8)

    assertPixel(out, 0, 1, Color.fromArgb(65_u8, 42_u8, 52_u8, 62_u8))
    assertPixel(out, 1, 1, Color.fromArgb(145_u8, 118_u8, 128_u8, 138_u8))
    assertPixel(out, 0, 0, Color.fromArgb(85_u8, 60_u8, 70_u8, 80_u8))
    assertPixel(out, 1, 0, Color.fromArgb(165_u8, 138_u8, 148_u8, 158_u8))
}

// Float halfsize keeps the generic read/write path's per-channel arithmetic exactly.
#test
{
    let sizes: [4] [2] s32 = [[2, 2], [9, 7], [32, 18], [33, 27]]
    for size in sizes
    {
        let width   = size[0]
        let height  = size[1]
        var source  = Image.create(width, height, .RGBAF32, alphaMode: .Premultiplied)
        let samples = pixelValues!{f32}(source.pixels.toSlice())
        for index in (source.byteCount / 4)
        {
            samples[index] = cast(f32, ((index * 37 + cast(u64, width) * 11 + cast(u64, height) * 13) % 251)) / 250.0
        }

        let expected = referenceHalfSize(ref source)
        let actual   = source.halved()
        Swag.require(actual.alphaMode == .Premultiplied)
        Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
    }
}

#test
{
    const pixels = [17_u8, 91, 203, 0, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255]
    let straight      = Image.create(2, 2, .RGBA8, pixels)
    var premultiplied = Image.create(2, 2, .RGBA8, pixels)
    premultiplied.convertAlphaTo(.Premultiplied)

    let straightHalf = straight.halved()
    let premultHalf  = premultiplied.halved()
    Swag.require(straightHalf.alphaMode == .Straight)
    Swag.require(premultHalf.alphaMode == .Premultiplied)
    assertPixel(premultHalf, 0, 0, Color.fromArgb(191_u8, 255, 0, 0))
    assertPixel(straightHalf, 0, 0, premultHalf.pixelColor(0, 0))
}

// Both byte layouts preserve each channel's integer average for odd dimensions,
// including the final output pixel and the alpha channel.
#test
{
    for format in [PixelFormat.RGB8, .BGR8, .RGBA8, .BGRA8]
    {
        for width in [2, 3, 4, 5, 6, 7, 8, 9, 16, 17, 31, 32, 33]
        {
            for height in [2, 3, 6, 7]
            {
                var src = Image.create(width, height, format)
                for i in src.byteCount
                {
                    src.pixels[i] = cast(u8, ((i * 37 + cast(u64, width) * 11 + cast(u64, height) * 13) & 255))
                }

                if format.hasAlpha()
                {
                    src.convertAlphaTo(.Premultiplied)
                }

                let pixels = src.pixels.toSlice()
                let result = src.halved()
                Swag.require(result.width == width / 2 and result.height == height / 2)
                let out          = result.pixels.toSlice()
                let bytes        = cast(u64, src.bytesPerPixel)
                let sourceStride = cast(u64, src.rowStride)
                let targetStride = cast(u64, result.rowStride)
                for y in cast(u64, result.height)
                {
                    for x in cast(u64, result.width)
                    {
                        for channel in bytes
                        {
                            let index = 2 * y * sourceStride + 2 * x * bytes + channel
                            let sum   = cast(u32, pixels[index]) + pixels[index + bytes] +
                                        pixels[index + sourceStride] + pixels[index + sourceStride + bytes]
                            Swag.require(out[y * targetStride + x * bytes + channel] == cast(u8, (sum >> 2)))
                        }
                    }
                }
            }
        }
    }
}

// Straight-alpha halving matches the logical pixels from a premultiplied reference.
#test
{
    let formats: [9] PixelFormat = [.RGBA8, .BGRA8, .RGBA16, .RGBAF16, .RGBAF32,
                                    .GrayAlpha8, .GrayAlpha16, .GrayAlphaF16, .GrayAlphaF32]
    let sizes: [3] [2] s32 = [[3, 3], [5, 3], [7, 5]]
    for format in formats
    {
        for size in sizes
        {
            let width  = size[0]
            let height = size[1]
            var rgba   = Image.create(width, height, .RGBA8)
            for pixelIndex in cast(u64, (width * height))
            {
                let pixel = rgba.pixels.toSlice()[pixelIndex * 4 until rgba.pixels.count]
                pixel[0] = cast(u8, ((pixelIndex * 37 + 11) & 255))
                pixel[1] = cast(u8, ((pixelIndex * 19 + 53) & 255))
                pixel[2] = cast(u8, ((pixelIndex * 13 + 97) & 255))
                pixel[3] = pixelIndex % 4 == 0 ? 0 : cast(u8, ((pixelIndex * 29 + 71) & 255))
            }

            let straight  = rgba.convertedTo(format)
            var reference = straight.convertedTo(.RGBAF32)
            reference.convertAlphaTo(.Premultiplied)
            var expected = reference.halved()
            expected.convertAlphaTo(.Straight)
            let actual = straight.halved()
            Swag.require(actual.alphaMode == .Straight and expected.alphaMode == .Straight)
            Swag.require(actual.width == width / 2 and actual.height == height / 2)
            let encoded = expected.convertedTo(format)
            Swag.require(Slice.equals(actual.pixels.toSlice(), encoded.pixels.toSlice()))

            var inPlace = straight
            inPlace.halve()
            Swag.require(inPlace.width == actual.width and inPlace.height == actual.height)
            Swag.require(inPlace.pixelFormat == actual.pixelFormat and inPlace.alphaMode == actual.alphaMode)
            Swag.require(Slice.equals(inPlace.pixels.toSlice(), actual.pixels.toSlice()))
            for y in actual.height
            {
                for x in actual.width
                {
                    let actualColor   = actual.pixelColor(x, y)
                    let expectedColor = expected.pixelColor(x, y)
                    Swag.require(Math.abs(cast(s32, actualColor.r) - expectedColor.r) <= 1)
                    Swag.require(Math.abs(cast(s32, actualColor.g) - expectedColor.g) <= 1)
                    Swag.require(Math.abs(cast(s32, actualColor.b) - expectedColor.b) <= 1)
                    Swag.require(Math.abs(cast(s32, actualColor.a) - expectedColor.a) <= 1)
                }
            }
        }
    }
}
