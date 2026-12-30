#global #[Swag.StrictSafety]
using Swag, Core

private func simdTailSeed(width, height: s32, pf: PixelFormat)->Array!{u8}
{
    let bytesPerPixel = cast(u64, (pf.bitsPerPixel() >> 3))
    var result: #returntype
    result.resize(cast(u64, (width * height)) * bytesPerPixel)
    for index in result.count
    {
        result[index] = cast(u8, ((index * 37 + 11) & 0xFF))
    }

    if pf.hasAlpha()
    {
        for pixel in cast(u64, (width * height))
        {
            result[pixel * 4 + 3] = pixel % 3 == 0 ? 0 : cast(u8, ((pixel * 13 + 17) & 0xFF))
        }
    }

    return result
}

private func simdTailAssertBytes(image: *const Image, expected: *const Array!{u8}, stage: string, pf: PixelFormat, width: s32)
{
    Swag.require(image.byteCount == expected.count)
    if not Slice.equals(image.pixels.toSlice()[0 until expected.count], expected.toSlice()[0 until expected.count])
    {
        for index in expected.count
        {
            if image.pixels[index] != expected[index]
            {
                Console.printf("SIMD tail mismatch: stage=%, format=%, width=%, byte=%, actual=%, expected=%\n", stage, cast(u32, pf), width, index, image.pixels[index], expected[index])
                break
            }
        }

        Swag.require(false)
    }
}

private func simdTailCheckFilters(pf: PixelFormat, width: s32)
{
    const Height = 3
    let bytesPerPixel = cast(u64, (pf.bitsPerPixel() >> 3))

    var expected = simdTailSeed(width, Height, pf)
    var image    = Image.create(width, Height, pf, expected.toSlice())
    for pixel in cast(u64, (width * Height))
    {
        for channel in 3_u32
        {
            expected[pixel * bytesPerPixel + channel] ^= 255
        }
    }

    image.invert()
    simdTailAssertBytes(ref image, ref expected, "invert", pf, width)

    expected = simdTailSeed(width, Height, pf)
    image    = Image.create(width, Height, pf, expected.toSlice())
    for pixel in cast(u64, (width * Height))
    {
        for channel in 3_u32
        {
            let offset = pixel * bytesPerPixel + channel
            expected[offset] = cast(u8, Math.min(cast(s32, expected[offset]) + 51, 255))
        }
    }

    image.lightness(0.2)
    simdTailAssertBytes(ref image, ref expected, "lightness", pf, width)

    expected = simdTailSeed(width, Height, pf)
    image    = Image.create(width, Height, pf, expected.toSlice())
    let blueFirst = pf == .BGR8 or pf == .BGRA8
    let weight0   = blueFirst ? 19_s32 : 54_s32
    let weight2   = blueFirst ? 54_s32 : 19_s32
    for pixel in cast(u64, (width * Height))
    {
        let offset = pixel * bytesPerPixel
        let gray   = cast(u8, ((expected[offset] * weight0 + expected[offset + 1] * 183_s32 + expected[offset + 2] * weight2) >> 8))
        expected[offset]     = gray
        expected[offset + 1] = gray
        expected[offset + 2] = gray
    }

    image.grayscale()
    simdTailAssertBytes(ref image, ref expected, "grayscale", pf, width)

    let source = simdTailSeed(width, Height, pf)
    expected.resize(source.count)
    for row in Height
    {
        for x in width
        {
            let srcOffset = (cast(u64, row) * cast(u64, width) + cast(u64, (width - x - 1))) * bytesPerPixel
            let dstOffset = (cast(u64, row) * cast(u64, width) + cast(u64, x)) * bytesPerPixel
            Slice.copy(expected.toSlice()[dstOffset until dstOffset + bytesPerPixel], source.toSlice()[srcOffset until srcOffset + bytesPerPixel])
        }
    }

    let mirrored = Image.create(width, Height, pf, source.toSlice()).mirrored()
    simdTailAssertBytes(ref mirrored, ref expected, "mirror", pf, width)

    expected = simdTailSeed(width, Height, pf)
    image    = Image.create(width, Height, pf, expected.toSlice())
    for pixel in cast(u64, (width * Height))
    {
        let offset = pixel * bytesPerPixel
        expected[offset]     = 73
        expected[offset + 1] = 73
        expected[offset + 2] = 73
    }

    image.setChannel(.RGB, .Color, 73)
    simdTailAssertBytes(ref image, ref expected, "setChannel", pf, width)

    if pf == .BGRA8
    {
        expected = simdTailSeed(width, Height, pf)
        image    = Image.create(width, Height, pf, expected.toSlice())
        for pixel in cast(u64, (width * Height))
        {
            expected[pixel * 4 + 3] = 91
        }

        image.setAlpha(91)
        simdTailAssertBytes(ref image, ref expected, "setAlpha", pf, width)
    }

    if pf.hasAlpha()
    {
        expected = simdTailSeed(width, Height, pf)
        image    = Image.create(width, Height, pf, expected.toSlice())
        for pixel in cast(u64, (width * Height))
        {
            let offset = pixel * 4
            if expected[offset + 3] == 0
            {
                expected[offset]     = blueFirst ? 177 : 23
                expected[offset + 1] = 91
                expected[offset + 2] = blueFirst ? 23 : 177
            }
        }

        image.setTransparentColor(Color.fromRgb(23, 91, 177))
        simdTailAssertBytes(ref image, ref expected, "setTransparentColor", pf, width)
    }
}

// Repeated filters exercise the runtime's cost hints on small and large buffers, including
// unaligned row lengths and scalar tails on either side of the SIMD work.
#test
{
    let widths: [9] s32 = [5, 6, 7, 10, 257, 8191, 21845, 21846, 65537]
    for width in widths
    {
        simdTailCheckFilters(.BGR8, width)
        simdTailCheckFilters(.RGB8, width)
        simdTailCheckFilters(.BGRA8, width)
        simdTailCheckFilters(.RGBA8, width)
    }
}

private func simdTailCheckConversion(srcPf, dstPf: PixelFormat, width: s32)
{
    const Height = 3
    let sourceBytes = simdTailSeed(width, Height, srcPf)
    let srcBpp      = cast(u64, (srcPf.bitsPerPixel() >> 3))
    let dstBpp      = cast(u64, (dstPf.bitsPerPixel() >> 3))
    let srcBlue     = srcPf == .BGR8 or srcPf == .BGRA8
    let dstBlue     = dstPf == .BGR8 or dstPf == .BGRA8
    var expected: Array!{u8}
    expected.resize(cast(u64, (width * Height)) * dstBpp)
    for pixel in cast(u64, (width * Height))
    {
        let source = sourceBytes.toSlice()[pixel * srcBpp until sourceBytes.count]
        let target = expected.toSlice()[pixel * dstBpp until expected.count]
        let red    = srcBlue ? source[2] : source[0]
        let blue   = srcBlue ? source[0] : source[2]
        target[0] = dstBlue ? blue : red
        target[1] = source[1]
        target[2] = dstBlue ? red : blue
        if dstBpp == 4
        {
            target[3] = srcBpp == 4 ? source[3] : 255
        }
    }

    let converted = Image.create(width, Height, srcPf, sourceBytes.toSlice()).convertedTo(dstPf)
    simdTailAssertBytes(ref converted, ref expected, "conversion", dstPf, width)
}

#test
{
    for bytesPerPixel in [3_u64, 4_u64]
    {
        for width in 20_u64
        {
            let pixelCount = width + 1
            var source:   Array!{u8}
            var actual:   Array!{u8}
            var expected: Array!{u8}
            source.resize(1 + pixelCount * bytesPerPixel + 1)
            actual.resize(3 + pixelCount * bytesPerPixel + 1)
            expected.resize(actual.count)
            for i in source.count
            {
                source[i] = cast(u8, ((i * 31 + 7) & 0xFF))
            }

            for i in actual.count
            {
                actual[i]   = 0xA5
                expected[i] = 0xA5
            }

            for pixel in pixelCount
            {
                let srcOffset = 1 + pixel * bytesPerPixel
                let dstOffset = 3 + pixel * bytesPerPixel
                expected[dstOffset]     = source[srcOffset + 2]
                expected[dstOffset + 1] = source[srcOffset + 1]
                expected[dstOffset + 2] = source[srcOffset]
                if bytesPerPixel == 4
                {
                    expected[dstOffset + 3] = source[srcOffset + 3]
                }
            }

            if bytesPerPixel == 3
            {
                let bytes = pixelCount * bytesPerPixel
                Swag.require(PackedPixel.swapRedBlue24Row(source[1 until 1 + bytes], actual[3 until 3 + bytes]))
            }
            else
            {
                PackedPixel.swapRedBlue32(source.toSlice()[1 until 1 + pixelCount * 4], actual.toSlice()[3 until 3 + pixelCount * 4])
            }

            for i in actual.count
            {
                Swag.require(actual[i] == expected[i])
            }
        }
    }

    var overlapping: [6] u8 = [1, 2, 3, 4, 5, 6]
    Swag.require(not PackedPixel.swapRedBlue24Row(overlapping[0 until 3], overlapping[1 until 4]))
    Swag.require(Slice.equals(overlapping, [1_u8, 2, 3, 4, 5, 6]))
}

#test
{
    for width in 19
    {
        let actualWidth = width + 1
        simdTailCheckFilters(.BGR8, actualWidth)
        simdTailCheckFilters(.RGB8, actualWidth)
        simdTailCheckFilters(.BGRA8, actualWidth)
        simdTailCheckFilters(.RGBA8, actualWidth)

        simdTailCheckConversion(.BGR8, .RGB8, actualWidth)
        simdTailCheckConversion(.BGR8, .BGRA8, actualWidth)
        simdTailCheckConversion(.BGR8, .RGBA8, actualWidth)
        simdTailCheckConversion(.RGB8, .BGR8, actualWidth)
        simdTailCheckConversion(.RGB8, .BGRA8, actualWidth)
        simdTailCheckConversion(.RGB8, .RGBA8, actualWidth)
        simdTailCheckConversion(.BGRA8, .BGR8, actualWidth)
        simdTailCheckConversion(.BGRA8, .RGB8, actualWidth)
        simdTailCheckConversion(.BGRA8, .RGBA8, actualWidth)
        simdTailCheckConversion(.RGBA8, .BGR8, actualWidth)
        simdTailCheckConversion(.RGBA8, .RGB8, actualWidth)
        simdTailCheckConversion(.RGBA8, .BGRA8, actualWidth)
    }
}

// The exchange of red and blue also works in place, whatever the count of pixels.
#test
{
    for pixelCount in 1_u64 until 70
    {
        var pixels: Array!{u8}
        for i in pixelCount * 3
        {
            pixels.add(cast(u8, (i * 37 + 11) & 255))
        }

        let original = pixels
        PackedPixel.swapRedBlue24(pixels.toSlice(), pixels.toSlice())
        for i in pixelCount * 3
        {
            Swag.require(pixels[i] == original[i / 3 * 3 + 2 - i % 3])
        }

        let whole = pixelCount * 3 / 4 * 4
        pixels = original
        PackedPixel.swapRedBlue32(pixels.toSlice()[until whole], pixels.toSlice()[until whole])
        for i in whole
        {
            Swag.require(pixels[i] == original[i % 4 == 3 ? i : i / 4 * 4 + 2 - i % 4])
        }
    }
}
