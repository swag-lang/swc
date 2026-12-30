#global #[Swag.StrictSafety]
using Swag, Core

private func referenceScaleRow(imgDst: *Image, imgSrc: *const Image, row: s64, contrib: *const ResizeTools.LineContrib)
{
    let srcRow = imgSrc.pixels.toSlice()[cast(u64, row) * cast(u64, imgSrc.rowStride) until imgSrc.pixels.count]
    let dstRow = imgDst.pixels.toSlice()[cast(u64, row) * cast(u64, imgDst.rowStride) until imgDst.pixels.count]
    for x in imgDst.width
    {
        let contribution = contrib.row[x]
        var sum          = PixelValue{0, 0, 0, 0}
        var weight = 0_u64
        for var sourceX = contribution.left; sourceX <= contribution.right; sourceX += 1
        {
            let value  = readPixelValue(srcRow[cast(u64, sourceX) * imgSrc.bytesPerPixel until cast(u64, sourceX) * imgSrc.bytesPerPixel + imgSrc.bytesPerPixel], imgSrc.pixelFormat)
            let factor = cast(f32, contribution.weights[weight])
            sum.r  += value.r * factor
            sum.g  += value.g * factor
            sum.b  += value.b * factor
            sum.a  += value.a * factor
            weight += 1
        }

        writePixelValue(dstRow[cast(u64, x) * imgDst.bytesPerPixel until cast(u64, x) * imgDst.bytesPerPixel + imgDst.bytesPerPixel], imgDst.pixelFormat, sum)
    }
}

private func referenceScaleCol(imgDst: *Image, imgSrc: *const Image, col: s64, contrib: *const ResizeTools.LineContrib)
{
    let srcCol = imgSrc.pixels.toSlice()[cast(u64, col) * imgSrc.bytesPerPixel until imgSrc.pixels.count]
    let dstCol = imgDst.pixels.toSlice()[cast(u64, col) * imgDst.bytesPerPixel until imgDst.pixels.count]
    for y in imgDst.height
    {
        let contribution = contrib.row[y]
        var sum          = PixelValue{0, 0, 0, 0}
        var weight = 0_u64
        for var sourceY = contribution.left; sourceY <= contribution.right; sourceY += 1
        {
            let value  = readPixelValue(srcCol[cast(u64, sourceY) * cast(u64, imgSrc.rowStride) until cast(u64, sourceY) * cast(u64, imgSrc.rowStride) + imgSrc.bytesPerPixel], imgSrc.pixelFormat)
            let factor = cast(f32, contribution.weights[weight])
            sum.r  += value.r * factor
            sum.g  += value.g * factor
            sum.b  += value.b * factor
            sum.a  += value.a * factor
            weight += 1
        }

        writePixelValue(dstCol[cast(u64, y) * cast(u64, imgDst.rowStride) until cast(u64, y) * cast(u64, imgDst.rowStride) + imgDst.bytesPerPixel], imgDst.pixelFormat, sum)
    }
}

// Byte columns, one at a time, summed in double precision.
private func referenceScaleByteCol(imgDst: *Image, imgSrc: *const Image, col: s64, contrib: *const ResizeTools.LineContrib)
{
    let srcCol = imgSrc.pixels.toSlice()[cast(u64, col) * imgSrc.bytesPerPixel until imgSrc.pixels.count]
    let dstCol = imgDst.pixels.toSlice()[cast(u64, col) * imgDst.bytesPerPixel until imgDst.pixels.count]
    for y in imgDst.height
    {
        let contribution = contrib.row[y]
        for channel in imgDst.bytesPerPixel
        {
            var sum: f64
            var weight = 0_u64
            for var sourceY = contribution.left; sourceY <= contribution.right; sourceY += 1
            {
                sum    += contribution.weights[weight] * srcCol[cast(u64, sourceY) * cast(u64, imgSrc.rowStride) + channel]
                weight += 1
            }

            dstCol[cast(u64, y) * cast(u64, imgDst.rowStride) + channel] = cast(u8, Math.round(sum))
        }
    }
}

private func requireResizeMatches(actual, expected: *const Image)
{
    if actual.pixelFormat == .RGBAF32
    {
        let actualPixels   = pixelValues!{f32}(actual.pixels.toSlice())
        let expectedPixels = pixelValues!{f32}(expected.pixels.toSlice())
        for index in expected.byteCount / 4
        {
            Swag.require(Math.abs(actualPixels[index] - expectedPixels[index]) <= 0.000001_f32)
        }

        return
    }

    if actual.pixelFormat == .RGBA8 or actual.pixelFormat == .BGRA8
    {
        let actualBytes = actual.pixels.toSlice()
        let expectedBytes = expected.pixels.toSlice()
        for index in expected.byteCount
        {
            if index % 4 == 3
            {
                Swag.require(actualBytes[index] == expectedBytes[index])
            }
            else
            {
                let delta = Math.abs(cast(s32, actualBytes[index]) - cast(s32, expectedBytes[index]))
                Swag.require(delta <= 1)
            }
        }

        return
    }

    if actual.pixelFormat == .RGB8 or actual.pixelFormat == .BGR8 or actual.pixelFormat == .Gray8
    {
        let actualBytes   = actual.pixels.toSlice()
        let expectedBytes = expected.pixels.toSlice()
        for index in expected.byteCount
        {
            let delta = Math.abs(cast(s32, actualBytes[index]) - cast(s32, expectedBytes[index]))
            Swag.require(delta <= 1)
        }

        return
    }

    if actual.pixelFormat == .RGBA16
    {
        let actualPixels   = pixelValues!{u16}(actual.pixels.toSlice())
        let expectedPixels = pixelValues!{u16}(expected.pixels.toSlice())
        for index in expected.byteCount / 2
        {
            let delta = Math.abs(cast(s32, actualPixels[index]) - cast(s32, expectedPixels[index]))
            Swag.require(delta <= 1)
        }

        return
    }

    Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
}

// Recompute filtered pixels through the generic read/write helpers as an independent reference.
private func serialFilteredResize(source: *const Image, width, height: s32, mode: Image.ResizeMode)->Image
{
    var convertedSource: Image
    var workSource       = source
    let needsPremultiply = source.pixelFormat.hasAlpha() and source.alphaMode == .Straight
    if needsPremultiply
    {
        convertedSource = source.convertedTo(.RGBAF32)
        convertedSource.convertAlphaTo(.Premultiplied)
        workSource = ref convertedSource
    }

    let outputAlphaMode     = needsPremultiply ? AlphaMode.Premultiplied : source.alphaMode
    let outputFormat        = needsPremultiply ? PixelFormat.RGBAF32 : source.pixelFormat
    var intermediate        = Image.create(width, source.height, outputFormat, alphaMode: outputAlphaMode)
    var result: #returntype = Image.create(width, height, outputFormat, alphaMode: outputAlphaMode)
    let horizontal          = ResizeTools.calcContributions(width, source.width, cast(f64, width) / source.width, mode)
    let vertical            = ResizeTools.calcContributions(height, source.height, cast(f64, height) / source.height, mode)
    let format              = workSource.pixelFormat
    let legacy              = format == .RGB8 or format == .RGBA8 or format == .BGR8 or format == .BGRA8
    let rows                = intermediate.storedRows()
    let columns             = Swag.tilesOf(result.pixels.toSlice(), cast(u64, result.rowStride), result.bytesPerPixel, cast(u32, height))
    for row in source.height
    {
        if legacy
        {
            ResizeTools.scaleRow(rows[row], workSource, row, ref horizontal)
        }
        else if format == .RGBAF32
        {
            referenceScaleRow(ref intermediate, workSource, row, ref horizontal)
        }
        else
        {
            ResizeTools.scaleRowGeneric(rows[row], workSource, row, ref horizontal)
        }
    }

    for column in width
    {
        if legacy
        {
            referenceScaleByteCol(ref result, ref intermediate, column, ref vertical)
        }
        else if format == .RGBAF32
        {
            referenceScaleCol(ref result, ref intermediate, column, ref vertical)
        }
        else
        {
            ResizeTools.scaleColGeneric(columns[column], ref intermediate, column, ref vertical)
        }
    }

    if needsPremultiply
    {
        result.convertAlphaTo(.Straight)
        return result.convertedTo(source.pixelFormat)
    }

    return result
}

#[Swag.TestTag("parallel")]
#test
{
    let savedWorkers = Swag.workerCount()
    defer Swag.setWorkerCount(savedWorkers)
    Swag.setWorkerCount(4)
    Swag.startWorkers()
    let formats:    [6] PixelFormat      = [.RGB8, .RGBA8, .BGRA8, .Gray8, .RGBA16, .RGBAF32]
    let modes:      [7] Image.ResizeMode = [.Bilinear, .Bicubic, .Gaussian, .Quadratic, .Hermite, .Hamming, .CatmullRom]
    let dimensions: [6] [2] s32          = [[31, 33], [32, 32], [33, 33], [1, 1031], [1031, 1], [97, 71]]
    var pattern = Image.create(67, 69, .RGBA8)
    for index in pattern.byteCount
    {
        pattern.pixels[index] = cast(u8, ((index * 47 + index / 13 + 29) & 0xFF))
    }

    for format in formats
    {
        let source    = pattern.convertedTo(format)
        let unchanged = source
        for mode in modes
        {
            for size in dimensions
            {
                let expected = serialFilteredResize(ref source, size[0], size[1], mode)
                let actual   = source.resized(size[0], size[1], mode)
                assertImage(actual, size[0], size[1], format)
                Swag.require(actual.alphaMode == source.alphaMode)
                requireResizeMatches(ref actual, ref expected)
                var inPlace = source
                inPlace.resize(size[0], size[1], mode)
                requireResizeMatches(ref inPlace, ref expected)
            }
        }

        Swag.require(Slice.equals(source.pixels.toSlice(), unchanged.pixels.toSlice()))
    }
}

#[Swag.TestTag("parallel")]
#test
{
    let savedWorkers = Swag.workerCount()
    defer Swag.setWorkerCount(savedWorkers)
    Swag.setWorkerCount(4)
    Swag.startWorkers()
    var source = Image.create(63, 65, .RGBA8)
    for index in source.byteCount
    {
        source.pixels[index] = cast(u8, ((index * 31 + 7) & 0xFF))
    }

    let expected  = serialFilteredResize(ref source, 97, 71, .Bicubic)
    let reference = ref expected
    parallel for |ref source, reference| 7
    {
        let actual = source.resized(97, 71, .Bicubic)
        Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
    }
}

#test
{
    let tall     = Image.create(1, 3, .RGB8)
    let tallCopy = tall.resized(0, 2, .Nearest)
    assertImage(tallCopy, 1, 2, .RGB8)
    var tallInPlace = tall
    tallInPlace.resize(0, 2, .Nearest)
    assertImage(tallInPlace, 1, 2, .RGB8)

    let wide     = Image.create(3, 1, .RGB8)
    let wideCopy = wide.resized(2, 0, .Nearest)
    assertImage(wideCopy, 2, 1, .RGB8)
    var wideInPlace = wide
    wideInPlace.resize(2, 0, .Nearest)
    assertImage(wideInPlace, 2, 1, .RGB8)
}

#test
{
    let source   = Image.create(5, 3, .Gray8)
    let byWidth  = source.resized(2, 0)
    let byHeight = source.resized(0, 2)
    assertImage(byWidth, 2, 1, .Gray8)
    assertImage(byHeight, 3, 2, .Gray8)

    let sourcePointer  = ref source
    let zeroDimensions = Swag.catchPanic(func|sourcePointer|()
    {
        discard sourcePointer.resized(0, 0)
    })
    Swag.require(zeroDimensions.raised)
}

#test
{
    const rawPixels = [
        10_u8, 20_u8, 30_u8, 40_u8, 50_u8, 60_u8, 70_u8, 80_u8,
        90_u8, 100_u8, 110_u8, 120_u8, 130_u8, 140_u8, 150_u8, 160_u8]

    let rawSrc = makeImage(2, 2, .RGBA8, rawPixels)
    let rawOut = rawSrc.resized(4, 0, .Nearest)
    assertImage(rawOut, 4, 4, .RGBA8)

    assertPixel(rawOut, 0, 3, Color.fromArgb(40_u8, 10_u8, 20_u8, 30_u8))
    assertPixel(rawOut, 1, 3, Color.fromArgb(40_u8, 10_u8, 20_u8, 30_u8))
    assertPixel(rawOut, 2, 3, Color.fromArgb(80_u8, 50_u8, 60_u8, 70_u8))
    assertPixel(rawOut, 3, 3, Color.fromArgb(80_u8, 50_u8, 60_u8, 70_u8))
    assertPixel(rawOut, 0, 0, Color.fromArgb(120_u8, 90_u8, 100_u8, 110_u8))
    assertPixel(rawOut, 1, 0, Color.fromArgb(120_u8, 90_u8, 100_u8, 110_u8))
    assertPixel(rawOut, 2, 0, Color.fromArgb(160_u8, 130_u8, 140_u8, 150_u8))
    assertPixel(rawOut, 3, 0, Color.fromArgb(160_u8, 130_u8, 140_u8, 150_u8))

    const filteredPixels = [
        7_u8, 17_u8, 27_u8, 37_u8]

    let filteredSrc = makeImage(1, 1, .RGBA8, filteredPixels)
    let filteredOut = filteredSrc.resized(3, 2, .Bicubic)
    assertImage(filteredOut, 3, 2, .RGBA8)
    assertPixel(filteredOut, 0, 1, Color.fromArgb(37_u8, 7_u8, 17_u8, 27_u8))
    assertPixel(filteredOut, 2, 1, Color.fromArgb(37_u8, 7_u8, 17_u8, 27_u8))
    assertPixel(filteredOut, 0, 0, Color.fromArgb(37_u8, 7_u8, 17_u8, 27_u8))
    assertPixel(filteredOut, 2, 0, Color.fromArgb(37_u8, 7_u8, 17_u8, 27_u8))
}

// The last sample covers 1/6 of 56 and 5/6 of 5. Rounding the products
// separately yields 13.5. Contracting the last multiply-add gives just under it.
#test
{
    for format in [PixelFormat.RGB8, .BGR8, .RGBA8, .BGRA8]
    {
        let alpha = format.hasAlpha() ? AlphaMode.Premultiplied : AlphaMode.Straight
        var line  = Image.create(6, 1, format, alphaMode: alpha)
        let size  = line.bytesPerPixel
        for ref sample, index in line.pixels
        {
            deref sample = index < 5 * size ? 56 : 5
        }

        let filtered = line.resized(5, 1, .Area)
        for channel in size
        {
            Swag.require(filtered.pixels[4 * size + channel] == 14)
        }
    }
}

#test
{
    const edgePixels = [17_u8, 91, 203, 0, 255, 0, 0, 255]
    let straight      = Image.create(2, 1, .RGBA8, edgePixels)
    var premultiplied = Image.create(2, 1, .RGBA8, edgePixels)
    premultiplied.convertAlphaTo(.Premultiplied)

    for mode in [Image.ResizeMode.Bilinear, Image.ResizeMode.Bicubic]
    {
        let straightResize = straight.resized(1, 1, mode)
        let premultResize  = premultiplied.resized(1, 1, mode)
        let expected       = premultResize.pixelColor(0, 0)

        Swag.require(straightResize.alphaMode == .Straight)
        Swag.require(premultResize.alphaMode == .Premultiplied)
        Swag.require(expected.r == 255 and expected.g == 0 and expected.b == 0)
        Swag.require(expected.a > 0 and expected.a < 255)
        if mode == .Bilinear
        {
            Swag.require(expected.a == 85)
        }

        assertPixel(straightResize, 0, 0, expected)
    }

    let nearest = straight.resized(4, 1, .Nearest)
    Swag.require(nearest.alphaMode == .Straight)
    Swag.require(Slice.equals(nearest.pixels.toSlice()[0 until 4], edgePixels[0 until 4]))
    assertPixel(nearest, 3, 0, Color.fromArgb(255_u8, 255, 0, 0))
    Swag.require(Slice.equals(straight.pixels.toSlice(), edgePixels))

    let single = Image.create(1, 1, .RGBA8, [7_u8, 17, 27, 37]).resized(3, 2, .Bicubic)
    assertPixel(single, 0, 1, Color.fromArgb(37_u8, 7, 17, 27))
}

// Fused straight-alpha byte conversion preserves exact pixels and odd-width row tails.
#test
{
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        var source    = Image.create(7, 5, format, alphaMode: .Straight)
        let blueFirst = format == .BGRA8
        for y in source.height
        {
            for x in source.width
            {
                let offset = cast(u64, y) * cast(u64, source.rowStride) + cast(u64, x) * 4
                let red    = cast(u8, (x * 37 + y * 11) & 0xFF)
                let green  = cast(u8, (x * 13 + y * 53) & 0xFF)
                let blue   = cast(u8, (x * 71 + y * 7) & 0xFF)
                if blueFirst
                {
                    source.pixels[offset + 0] = blue
                    source.pixels[offset + 2] = red
                }
                else
                {
                    source.pixels[offset + 0] = red
                    source.pixels[offset + 2] = blue
                }

                source.pixels[offset + 1] = green
                var alpha: u8 = 0
                switch (x + y) % 3
                {
                case 1: alpha = 127
                case 2: alpha = 255
                }

                source.pixels[offset + 3] = alpha
            }
        }

        for mode in [Image.ResizeMode.Bilinear, .Bicubic]
        {
            // Wider than the runs the column pass sums, and one pixel past a run.
            for size in [[129_s32, 9], [33, 66]]
            {
                let expected = serialFilteredResize(ref source, size[0], size[1], mode)
                let actual   = source.resized(size[0], size[1], mode)
                Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
            }

            let expected = serialFilteredResize(ref source, 11, 9, mode)
            let actual   = source.resized(11, 9, mode)
            Swag.require(actual.alphaMode == .Straight)
            Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))

            var inPlace = source
            inPlace.resize(11, 9, mode)
            Swag.require(Slice.equals(inPlace.pixels.toSlice(), expected.pixels.toSlice()))

            var target = Image.create(3, 5, format)
            source.resizedInto(ref target, 11, 9, mode)
            Swag.require(Slice.equals(target.pixels.toSlice(), expected.pixels.toSlice()))
        }
    }
}

// Nearest sampling copies whole pixels of every depth from the exact floor of their place.
#test
{
    var pattern = Image.create(13, 7, .RGBA8)
    for index in pattern.byteCount
    {
        pattern.pixels[index] = cast(u8, (index * 47 + index / 13 + 29) & 0xFF)
    }

    for format in [PixelFormat.Gray8, .RGB8, .BGRA8, .RGBA16]
    {
        let source = pattern.convertedTo(format)
        let depth  = cast(u64, source.bytesPerPixel)
        for size in [[31_s32, 19], [5, 3], [13, 20], [1, 1]]
        {
            let actual = source.resized(size[0], size[1], .Nearest)
            assertImage(actual, size[0], size[1], format)
            for y in size[1]
            {
                for x in size[0]
                {
                    let from = cast(u64, y * 7 / size[1]) * cast(u64, source.rowStride) + cast(u64, x * 13 / size[0]) * depth
                    let at   = cast(u64, y) * cast(u64, actual.rowStride) + cast(u64, x) * depth
                    Swag.require(Slice.equals(actual.pixels.toSlice()[at until at + depth], source.pixels.toSlice()[from until from + depth]))
                }
            }
        }
    }
}

// Resizing into a target matches the returned copy, keeps the target's storage across frames,
// and gives a stale target the source's size, format and alpha mode.
#test
{
    var source = Image.create(37, 29, .BGRA8)
    for index in source.byteCount
    {
        source.pixels[index] = cast(u8, ((index * 53 + 11) & 0xFF))
    }

    var metadata: ImageMetadata
    metadata.signature = 42
    metadata.tag       = "opaque"
    metadata.value.add(0x5A_u8)
    source.metadata.add(#move metadata)

    var target = Image.create(5, 7, .RGB8)
    for mode in [Image.ResizeMode.Nearest, Image.ResizeMode.Bilinear, Image.ResizeMode.Bicubic]
    {
        let expected = source.resized(19, 0, mode)
        source.resizedInto(ref target, 19, 0, mode)
        assertImage(target, expected.width, expected.height, .BGRA8)
        Swag.require(target.alphaMode == source.alphaMode)
        Swag.require(target.metadata.count == 1 and target.metadata[0].value[0] == 0x5A)
        Swag.require(expected.metadata.count == target.metadata.count)
        Swag.require(Slice.equals(target.pixels.toSlice(), expected.pixels.toSlice()))
    }

    // Successive frames reuse the target's pixels.
    let storage = cast(u64, target.pixels.buffer)
    for frame in 3
    {
        source.pixels[0] = cast(u8, frame)
        source.resizedInto(ref target, 19, 0, .Bilinear)
        Swag.require(cast(u64, target.pixels.buffer) == storage)
        let expected = source.resized(19, 0, .Bilinear)
        Swag.require(Slice.equals(target.pixels.toSlice(), expected.pixels.toSlice()))
    }

    // The source's own size copies its pixels.
    var premultiplied = source
    premultiplied.convertAlphaTo(.Premultiplied)
    premultiplied.resizedInto(ref target, 37, 29, .Bicubic)
    assertImage(target, 37, 29, .BGRA8)
    Swag.require(target.alphaMode == .Premultiplied)
    Swag.require(Slice.equals(target.pixels.toSlice(), premultiplied.pixels.toSlice()))

    for format in [PixelFormat.RGBA16, .RGBAF32]
    {
        let input    = source.convertedTo(format)
        let expected = serialFilteredResize(ref input, 19, 21, .Bilinear)
        let actual   = input.resized(19, 21, .Bilinear)
        var reused   = Image.create(19, 21, format)
        let pixels = cast(u64, reused.pixels.buffer)
        input.resizedInto(ref reused, 19, 21, .Bilinear)
        Swag.require(cast(u64, reused.pixels.buffer) == pixels)
        Swag.require(reused.alphaMode == .Straight)
        requireResizeMatches(ref reused, ref expected)
        Swag.require(Slice.equals(reused.pixels.toSlice(), actual.pixels.toSlice()))
    }
}

// Nonintegral footprints share the centre column and row between adjacent pixels.
#test
{
    var source = Image.create(5, 3, .RGB8)
    for y in 3
    {
        for x in 5
        {
            let value  = cast(u8, 30 * (x + y))
            let offset = ((2 - y) * 5 + x) * 3
            source.pixels[offset + 0] = value
            source.pixels[offset + 1] = value
            source.pixels[offset + 2] = value
        }
    }

    let resized = source.resized(2, 2, .Area)
    assertPixel(resized, 0, 0, Color.fromRgb(34, 34, 34))
    assertPixel(resized, 1, 0, Color.fromRgb(106, 106, 106))
    assertPixel(resized, 0, 1, Color.fromRgb(74, 74, 74))
    assertPixel(resized, 1, 1, Color.fromRgb(146, 146, 146))
}

// The two destination pixels each receive a third of the opaque red centre pixel.
#test
{
    let source  = Image.create(3, 1, .RGBA8, [0_u8, 0, 255, 0, 255, 0, 0, 255, 0, 255, 0, 0])
    let resized = source.resized(2, 1, .Area)
    Swag.require(resized.alphaMode == .Straight)
    let red = Color.fromArgb(85_u8, 255, 0, 0)
    assertPixel(resized, 0, 0, red)
    assertPixel(resized, 1, 0, red)
}

// Nine samples of 13 and one of 8 average to 12.5. Rounding each product before
// accumulation gives 12.499997 after alpha division. Check both axes.
#test
{
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        for width in [1_s32, 10]
        {
            var input = Image.create(width, 10 / width, format)
            for ref byte, index in input.pixels
            {
                deref byte = index % 4 == 3 ? 255 : (index < 36 ? 13 : 8)
            }

            let result = input.resized(1, 1, .Area)
            for channel in 4
            {
                let expected = channel == 3 ? 255_u8 : 13_u8
                Swag.require(result.pixels[channel] == expected)
            }
        }
    }
}
