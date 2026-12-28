#global #[Swag.StrictSafety]

using Core

// Resolves one aspect-preserving dimension, keeping a positive request at least one pixel.
internal func scaledImageAspect(sourceSize, sourceBase, targetBase: s32)->s64
{
    // A product of two positive s32 dimensions fits in s64, preserving the exact floor.
    let scaled = cast(s64, sourceSize) * cast(s64, targetBase) / cast(s64, sourceBase)
    return Math.max(scaled, 1_s64)
}

private func resizeAspectDimension(sourceSize, sourceBase, targetBase: s32)->s32
{
    let scaled = scaledImageAspect(sourceSize, sourceBase, targetBase)
    Swag.assert(scaled < 2_147_483_648, "resized dimension is outside the supported range")
    return cast(s32, scaled)
}

#[Swag.Inline]
internal func accumulateResizeSample(sum, value, weight: f32)->f32 => sum + value * weight

#[Swag.Inline]
internal func accumulateResizeRgb(sum, value: Math.Simd.F32x3, weight: f32)->Math.Simd.F32x3
{
    return [accumulateResizeSample(sum.x, value.x, weight),
            accumulateResizeSample(sum.y, value.y, weight),
            accumulateResizeSample(sum.z, value.z, weight)]
}

public impl Image
{
    // Resampling filter used when resizing an image.
    //
    // `Nearest` selects nearest-neighbor sampling. The remaining filters trade speed
    // for progressively smoother reconstruction and are suitable for photographic
    // or continuously toned content.
    enum ResizeMode
    {
        Nearest        // Nearest-neighbor sampling; preserves hard pixel edges.
        Bilinear       // Linear interpolation over adjacent samples.
        Bicubic        // Smooth cubic B-spline reconstruction.
        Gaussian       // Wide Gaussian reconstruction.
        Quadratic      // Quadratic reconstruction.
        Hermite        // Cubic Hermite reconstruction.
        Hamming        // Windowed-sinc Hamming reconstruction.
        CatmullRom     // Sharper Catmull-Rom cubic reconstruction.
        Area           // Averages the source pixels covered by each destination pixel.
    }

    // Resizes the image, preserving aspect ratio when one dimension is zero.
    //
    // A derived dimension rounds down and is at least one pixel.
    mtd resize(newWidth, newHeight: s32, mode = ResizeMode.Nearest)
        where ends .pixels
        where ends .workingBuffer
    {
        Swag.assert(newWidth >= 0 and newHeight >= 0 and (newWidth > 0 or newHeight > 0))
        let nw = newWidth != 0 ? newWidth : resizeAspectDimension(.width, .height, newHeight)
        let nh = newHeight != 0 ? newHeight : resizeAspectDimension(.height, .width, newWidth)
        Swag.assert(nw > 0 and nh > 0, "resized dimensions round to zero")
        if nw == .width and nh == .height
        {
            return
        }

        var result = .takeWorkingImage(nw, nh, .pixelFormat)
        ResizeTools.doResize(ref result, me, mode)
        .applyWorkingImage(ref result)
    }

    // Returns a resized copy, preserving aspect ratio when one dimension is zero.
    //
    // A derived dimension rounds down and is at least one pixel.
    mtd const resized(newWidth, newHeight: s32, mode = ResizeMode.Nearest)->Image
    {
        Swag.assert(newWidth >= 0 and newHeight >= 0 and (newWidth > 0 or newHeight > 0))
        let nw = newWidth != 0 ? newWidth : resizeAspectDimension(.width, .height, newHeight)
        let nh = newHeight != 0 ? newHeight : resizeAspectDimension(.height, .width, newWidth)
        Swag.assert(nw > 0 and nh > 0, "resized dimensions round to zero")
        if nw == .width and nh == .height
        {
            var result: #returntype = me
            return result
        }

        using ResizeTools
        var result: #returntype = .createSimilar(nw, nh)
        ResizeTools.doResize(ref result, me, mode)
        result.metadata = .metadata
        return result
    }

    // Writes a resized copy into `target`, reusing its pixel storage when it can.
    //
    // The result is the image [[Pixel.Image.resized]] returns for the same arguments, including
    // the aspect-preserving zero dimension. `target` takes this image's pixel format, alpha mode
    // and metadata, and its previous pixels are replaced. Its storage is kept when it already has the
    // resulting size, format and alpha mode, so resizing successive frames into one target
    // allocates no picture after the first. `target` must not be this image; use
    // [[Pixel.Image.resize]] to resize in place.
    mtd const resizedInto(target: *Image, newWidth, newHeight: s32, mode = ResizeMode.Nearest)
        where target.metadata keeps me
        where ends target
        where lends target
    {
        Swag.assert(target != me, "resize an image in place with Image.resize")
        Swag.assert(newWidth >= 0 and newHeight >= 0 and (newWidth > 0 or newHeight > 0))
        let nw = newWidth != 0 ? newWidth : resizeAspectDimension(.width, .height, newHeight)
        let nh = newHeight != 0 ? newHeight : resizeAspectDimension(.height, .width, newWidth)
        Swag.assert(nw > 0 and nh > 0, "resized dimensions round to zero")

        if target.width != nw or
           target.height != nh or
           target.pixelFormat != .pixelFormat or
           target.alphaMode != .alphaMode or
           target.colorEncoding != .colorEncoding
        {
            deref target = .createSimilar(nw, nh)
        }

        target.metadata = .metadata

        if nw == .width and nh == .height
        {
            Slice.copy(target.pixels.toSlice()[until .byteCount], .pixels.toSlice()[until .byteCount])
            return
        }

        ResizeTools.doResize(target, me, mode)
    }
}

namespace ResizeTools
{
    // Samples the column pass sums at a time: few enough to stay in the first cache level.
    const ColumnRun = 64_u64

    struct Contribution
    {
        weights:     Array!{f64}
        left, right: s64
    }

    impl Contribution
    {
        // Returns the weights of the source samples from `left` to `right`.
        #[Swag.Inline]
        mtd const used()->[..] const f64 => .weights.toSlice()[until .right + 1 - .left]
    }

    struct LineContrib
    {
        row:        Array!{Contribution}
        windowSize: s64
        lineLength: s64
    }

    func allocContributions(lineLength, windowSize: s64)->LineContrib
    {
        var res: #returntype
        res.windowSize = windowSize
        res.lineLength = lineLength
        res.row.resize(cast(u64, lineLength))
        for i in lineLength
        {
            res.row[i].weights.resize(cast(u64, windowSize))
        }

        return res
    }

    func getFilterWidth(rmode: Image.ResizeMode)->f64
    {
        switch rmode
        {
        case .Nearest, .Area: return 0
        case .Bilinear:       return 1
        case .Hermite:        return 1
        case .Hamming:        return 1
        case .Quadratic:      return 1.5
        case .Bicubic:        return 2
        case .CatmullRom:     return 2
        case .Gaussian:       return 3
        }
    }

    func getFilter(resf: f64, rmode: Image.ResizeMode)->f64
    {
        switch rmode
        {
        case .Nearest, .Area:
            return 0

        case .Bilinear:
            let res = Math.abs(resf)
            return res < 1 ? 1 - res : 0

        case .Bicubic:
            if resf < -2.0
            {
                return 0
            }

            if resf < -1.0
            {
                return ((2.0 + resf) * (2.0 + resf) * (2.0 + resf) / 6.0)
            }

            if resf < 0.0
            {
                return ((4.0 + resf * resf * (-6.0 - 3.0 * resf)) / 6.0)
            }

            if resf < 1.0
            {
                return ((4.0 + resf * resf * (-6.0 + 3.0 * resf)) / 6.0)
            }

            if resf < 2.0
            {
                return ((2.0 - resf) * (2.0 - resf) * (2.0 - resf) / 6.0)
            }

            return 0

        case .Gaussian:
            if Math.abs(resf) > 3.0
            {
                return 0
            }

            return Math.exp(-resf * resf * 0.5) / 0.79788456080287

        case .Hermite:
            if resf < -1.0
            {
                return 0
            }

            if resf < 0.0
            {
                return (-2.0 * resf - 3.0) * resf * resf + 1.0
            }

            if resf < 1.0
            {
                return (2.0 * resf - 3.0) * resf * resf + 1.0
            }

            return 0

        case .Hamming:
            if resf < -1.0
            {
                return 0.0
            }

            if resf < 0.0
            {
                return 0.92 * (-2.0 * resf - 3.0) * resf * resf + 1.0
            }

            if resf < 1.0
            {
                return 0.92 * (2.0 * resf - 3.0) * resf * resf + 1.0
            }

            return 0

        case .CatmullRom:
            if resf < -2.0
            {
                return 0
            }

            if resf < -1.0
            {
                return (0.5 * (4.0 + resf * (8.0 + resf * (5.0 + resf))))
            }

            if resf < 0.0
            {
                return (0.5 * (2.0 + resf * resf * (-5.0 - 3.0 * resf)))
            }

            if resf < 1.0
            {
                return (0.5 * (2.0 + resf * resf * (-5.0 + 3.0 * resf)))
            }

            if resf < 2.0
            {
                return (0.5 * (4.0 + resf * (-8.0 + resf * (5.0 - resf))))
            }

            return 0

        case .Quadratic:
            if resf < -1.5
            {
                return 0.0
            }

            if resf < -0.5
            {
                return (0.5 * (resf + 1.5) * (resf + 1.5))
            }

            if resf < 0.5
            {
                return (0.75 - resf * resf)
            }

            if resf < 1.5
            {
                return (0.5 * (resf - 1.5) * (resf - 1.5))
            }

            return 0
        }
    }

    // Measure both pixel grids in the same integer units. A source pixel spans `lineSize`
    // units and a destination pixel spans `srcSize`, so their boundaries stay exact.
    func calcAreaContributions(lineSize, srcSize: s64)->LineContrib
    {
        let windowSize = (srcSize + lineSize - 1) / lineSize + 1
        var result     = allocContributions(lineSize, windowSize)
        for u in lineSize
        {
            let start = u * srcSize
            let end   = start + srcSize
            let left  = start / lineSize
            let right = (end - 1) / lineSize
            let row   = ref result.row[u]
            row.left  = left
            row.right = right
            for source in left until right + 1
            {
                let overlap = Math.min(end, (source + 1) * lineSize) - Math.max(start, source * lineSize)
                row.weights[source - left] = cast(f64, overlap) / srcSize
            }
        }

        return result
    }

    func calcContributions(lineSize, srcSize: s64, scale: f64, rmode: Image.ResizeMode)->LineContrib
    {
        if rmode == .Area
        {
            return calcAreaContributions(lineSize, srcSize)
        }

        let filterWidth = getFilterWidth(rmode)

        var cscale, width: f64
        if scale < 1.0
        {
            width  = filterWidth / scale
            cscale = scale
        }
        else
        {
            width  = filterWidth
            cscale = 1.0
        }

        let windowSize = 2 * (cast(s64, Math.ceil(width)) + 1)

        var res: #returntype
        res = allocContributions(lineSize, windowSize)

        for u in lineSize
        {
            let center = u / scale

            var left  = cast(u64, Math.max(cast(s64, Math.floor(center - width)), 0))
            var right = cast(u64, Math.min(cast(s64, Math.ceil(center + width)), srcSize - 1))

            // Cut edge points to fit in filter window in case of spill-off
            if right - left + 1 > cast(u64, windowSize)
            {
                if left < cast(u64, (srcSize - 1) / 2)
                {
                    left += 1
                }
                else
                {
                    right -= 1
                }
            }

            // Compute weights
            var nonZeroFound = false
            var totalWeight  = 0_f64
            for var src = left; src <= right; src += 1
            {
                var resf = getFilter(cscale * (src - center), rmode)
                if resf > 0
                {
                    resf *= cscale
                }
                else
                {
                    resf = 0

                    // We are on the left side, trim left
                    if not nonZeroFound
                    {
                        left = src + 1
                        continue
                    }

                    // We are on the right side, trim right
                    right = src - 1
                    break
                }

                nonZeroFound = true
                res.row[u].weights[src - left] = resf
                totalWeight  += resf
            }

            // Normalize weight of neighboring points
            if totalWeight != 0
            {
                for src in (right - left) + 1
                {
                    res.row[u].weights[src] /= totalWeight
                }
            }

            res.row[u].left  = left
            res.row[u].right = right
        }

        return res
    }

    // Returns the row `row` of an image, from its bottom.
    #[Swag.Inline]
    func rowOf(image: *const Image, row: u64)->[..] const u8
        where result from image
    {
        return image.pixels.toSlice()[row * cast(u64, image.rowStride) to][until image.rowStride]
    }

    func scaleRow(target: [..] u8, imgSrc: *const Image, row: u64, contrib: *const LineContrib)
    {
        switch imgSrc.bitsPerPixel
        {
        case 24: scaleRowBytes!{3}(target, rowOf(imgSrc, row), contrib)
        case 32: scaleRowBytes!{4}(target, rowOf(imgSrc, row), contrib)
        default: unreachable
        }
    }

    // Round each product before adding it, as in the column pass. Contracting
    // the two operations can move a half-byte tie across the rounding boundary.
    func scaleRowBytes!{Size: u64}(target: [..] u8, source: [..] const u8, contrib: *const LineContrib)
    {
        for ref crow, x in contrib.row
        {
            var sums: [Size] f64
            let weights = crow.used()
            let pixels  = source[crow.left * cast(s64, Size) to][until weights.count * Size]
            for f, i in weights
            {
                let pixel = pixels[i * Size to][until Size]
                sums[0] = Math.mulAdd(f, pixel[0], sums[0])
                sums[1] = Math.mulAdd(f, pixel[1], sums[1])
                sums[2] = Math.mulAdd(f, pixel[2], sums[2])
                #static if Size == 4
                {
                    sums[3] = Math.mulAdd(f, pixel[3], sums[3])
                }
            }

            let output = target[x * Size to][until Size]
            for i in Size
            {
                output[i] = cast(u8, Math.round(sums[i]))
            }
        }
    }

    // Computes one row of the column pass, a run of samples at a time.
    //
    // Walking a picture down its columns touches another cache line at every sample. A run is
    // summed over all the source rows it needs before the next one, so each line is read once.
    // Keep the same separate rounding of products and sums as in the row pass.
    func scaleColRow(target: [..] u8, imgSrc: *const Image, row: u64, contrib: *const LineContrib)
    {
        let crow = ref contrib.row[row]
        var start: u64
        while start < target.count
        {
            var storage: [ColumnRun] f64
            let run  = target[start to][until Math.min(target.count - start, ColumnRun)]
            let sums = storage[until run.count]
            for f, i in crow.used()
            {
                let line = rowOf(imgSrc, cast(u64, crow.left) + i)[start to][until sums.count]
                for k in sums.count
                {
                    sums[k] = Math.mulAdd(f, line[k], sums[k])
                }
            }

            for k in run.count
            {
                run[k] = cast(u8, Math.round(sums[k]))
            }

            start += run.count
        }
    }

    func scaleRowGeneric(target: [..] u8, imgSrc: *const Image, row: u64, contrib: *const LineContrib)
    {
        using Math.Simd
        let format = imgSrc.pixelFormat
        let source = rowOf(imgSrc, row)
        if format == .RGBAF32
        {
            #[Swag.StrictFloat]
            {
                for ref contribution, x in contrib.row
                {
                    var sum     = splat(0_f32)
                    let weights = contribution.used()
                    let pixels  = source[contribution.left * 16 to][until weights.count * 16]
                    for weight, i in weights
                    {
                        sum += Slice.loadAt!{F32x4}(pixels, i * 16) * splat(cast(f32, weight))
                    }

                    Slice.storeAt(target, x * 16, sum)
                }
            }

            return
        }

        let size = cast(u64, imgSrc.bytesPerPixel)
        for ref contribution, x in contrib.row
        {
            var sum = PixelValue{0, 0, 0, 0}
            for weight, i in contribution.used()
            {
                let value  = readPixelValue(source[(cast(u64, contribution.left) + i) * size to][until size], format)
                let factor = cast(f32, weight)
                let rgb = accumulateResizeRgb([sum.r, sum.g, sum.b], [value.r, value.g, value.b], factor)
                sum = {rgb.x, rgb.y, rgb.z, sum.a + value.a * factor}
            }

            writePixelValue(target[x * size to][until size], format, sum)
        }
    }

    // Sums the premultiplied float pixels of the column pass that start at the byte `start` of each contributing row.
    #[Swag.StrictFloat]
    func sumColFloats(sums: [..] Math.Simd.F32x4, imgSrc: *const Image, start: u64, crow: *const Contribution)
    {
        for ref sum in sums
        {
            deref sum = Math.Simd.splat(0_f32)
        }

        for weight, row in crow.used()
        {
            let factor = Math.Simd.splat(cast(f32, weight))
            let line   = rowOf(imgSrc, cast(u64, crow.left) + row)[start to][until sums.count * 16]
            for i in sums.count
            {
                sums[i] += Slice.loadAt!{Math.Simd.F32x4}(line, i * 16) * factor
            }
        }
    }

    // Computes one row of the column pass between two float pictures.
    func scaleColRowFloats(target: [..] u8, imgSrc: *const Image, row: u64, contrib: *const LineContrib)
    {
        const Run = 32_u64
        var storage: [Run] Math.Simd.F32x4
        for var start = 0_u64; start < target.count; start += Run * 16
        {
            let run  = target[start to][until Math.min(target.count - start, Run * 16)]
            let sums = storage[until run.count / 16]
            sumColFloats(sums, imgSrc, start, ref contrib.row[row])
            for sum, i in sums
            {
                Slice.storeAt(run, i * 16, sum)
            }
        }
    }

    func scaleColGeneric(target: Swag.Tile!{u8}, imgSrc: *const Image, col: u64, contrib: *const LineContrib)
    {
        let size = cast(u64, imgSrc.bytesPerPixel)
        for ref contribution, y in contrib.row
        {
            var sum = PixelValue{0, 0, 0, 0}
            for weight, i in contribution.used()
            {
                let value  = readPixelValue(rowOf(imgSrc, cast(u64, contribution.left) + i)[col * size to][until size], imgSrc.pixelFormat)
                let factor = cast(f32, weight)
                let rgb = accumulateResizeRgb([sum.r, sum.g, sum.b], [value.r, value.g, value.b], factor)
                sum = {rgb.x, rgb.y, rgb.z, sum.a + value.a * factor}
            }

            writePixelValue(target[y], imgSrc.pixelFormat, sum)
        }
    }

    func scaleCol(imgDst: *Image, imgSrc: *const Image, rmode: Image.ResizeMode)
        where lends imgDst
    {
        let sh      = cast(s64, imgSrc.height)
        let dh      = cast(s64, imgDst.height)
        let contrib = calcContributions(dh, sh, cast(f64, dh) / sh, rmode)
        let format  = imgSrc.pixelFormat
        let legacy  = format == .BGR8 or format == .BGRA8 or format == .RGB8 or format == .RGBA8

        // Each row, or column, owns disjoint destination pixels. The join keeps the shared
        // weights alive.
        let weights = ref contrib
        if legacy or format == .RGBAF32
        {
            let rows = imgDst.storedRows()
            parallel for |rows, imgSrc, weights, legacy| index in rows.count()
            {
                if legacy
                {
                    scaleColRow(rows[index], imgSrc, index, weights)
                }
                else
                {
                    scaleColRowFloats(rows[index], imgSrc, index, weights)
                }
            }

            return
        }

        let columns = Swag.tilesOf(imgDst.pixels.toSlice(), cast(u64, imgDst.rowStride), imgDst.bytesPerPixel, cast(u32, imgDst.height))
        parallel for |columns, imgSrc, weights| index in columns.count()
        {
            scaleColGeneric(columns[index], imgSrc, index, weights)
        }
    }

    func scaleRow(imgDst: *Image, imgSrc: *const Image, rmode: Image.ResizeMode)
        where lends imgDst
    {
        let sw      = cast(s64, imgSrc.width)
        let dw      = cast(s64, imgDst.width)
        let contrib = calcContributions(dw, sw, cast(f64, dw) / sw, rmode)
        let format  = imgSrc.pixelFormat
        let legacy  = format == .BGR8 or format == .BGRA8 or format == .RGB8 or format == .RGBA8

        // Rows share only the source and weights; the next pass starts after this join.
        let weights = ref contrib
        let rows    = imgDst.storedRows()
        parallel for |rows, imgSrc, weights, legacy| index in rows.count()
        {
            if legacy
            {
                scaleRow(rows[index], imgSrc, index, weights)
            }
            else
            {
                scaleRowGeneric(rows[index], imgSrc, index, weights)
            }
        }
    }

    // Filters straight-alpha bytes through premultiplied floats, quantized once at the end.
    //
    // The source is widened a row at a time and the result narrowed a run at a time: only the
    // picture between the two passes exists in float, not the four times larger copies of both.
    func resizeStraightBytes!{BLUEFIRST: bool}(dstImage: *Image, srcImage: *const Image, mode: Image.ResizeMode)
        where lends dstImage
    {
        let sw         = cast(s64, srcImage.width)
        let sh         = cast(s64, srcImage.height)
        let dw         = cast(s64, dstImage.width)
        let dh         = cast(s64, dstImage.height)
        let horizontal = calcContributions(dw, sw, cast(f64, dw) / sw, mode)
        let vertical   = calcContributions(dh, sh, cast(f64, dh) / sh, mode)
        var between    = Image.create(dstImage.width, srcImage.height, .RGBAF32, alphaMode: .Premultiplied)

        let columns = ref horizontal
        let lines   = ref vertical
        let middle: *const Image = ref between
        let wide    = between.storedRows()
        parallel for |srcImage, wide, columns| row in wide.count()
        {
            widenRow!{BLUEFIRST}(wide[row], srcImage, row, columns)
        }

        let narrow = dstImage.storedRows()
        parallel for |narrow, middle, lines| row in narrow.count()
        {
            narrowRow!{BLUEFIRST}(narrow[row], middle, row, lines)
        }
    }

    // Premultiplies row `row` of the source as floats and filters it along the row.
    #[Swag.StrictFloat]
    func widenRow!{BLUEFIRST: bool}(output: [..] u8, imgSrc: *const Image, row: u64, contrib: *const LineContrib)
    {
        using Math.Simd
        const Red  = BLUEFIRST ? 2 : 0
        const Blue = 2 - Red
        let source = rowOf(imgSrc, row)
        var line: Array!{F32x4}
        line.resize(cast(u64, imgSrc.width))
        for ref value, x in line
        {
            let pixel = source[x * 4 to][until 4]
            let alpha = cast(f32, pixel[3]) / 255.0
            deref value = cast(F32x4, [cast(f32, pixel[Red]) / 255.0 * alpha, cast(f32, pixel[1]) / 255.0 * alpha, cast(f32, pixel[Blue]) / 255.0 * alpha, alpha])
        }

        for ref crow, x in contrib.row
        {
            var sum     = splat(0_f32)
            let weights = crow.used()
            let values  = line.toSlice()[crow.left to][until weights.count]
            for i in weights.count
            {
                sum += values[i] * splat(cast(f32, weights[i]))
            }

            Slice.storeAt(output, x * 16, sum)
        }
    }

    // Filters row `row` of the destination down the columns and stores it as straight bytes.
    func narrowRow!{BLUEFIRST: bool}(output: [..] u8, imgSrc: *const Image, row: u64, contrib: *const LineContrib)
    {
        const Red  = BLUEFIRST ? 2 : 0
        const Blue = 2 - Red
        const Run  = 32_u64
        var storage: [Run] Math.Simd.F32x4
        for var start = 0_u64; start < output.count; start += Run * 4
        {
            let run  = output[start to][until Math.min(output.count - start, Run * 4)]
            let sums = storage[until run.count / 4]
            sumColFloats(sums, imgSrc, start * 4, ref contrib.row[row])
            for value, i in sums
            {
                let pixel = run[i * 4 to][until 4]
                let alpha = value[3]
                var red, green, blue: f32 = 0
                if alpha > 0
                {
                    red   = value[0] / alpha
                    green = value[1] / alpha
                    blue  = value[2] / alpha
                }

                pixel[Red]  = normalizedToU8(red)
                pixel[1]    = normalizedToU8(green)
                pixel[Blue] = normalizedToU8(blue)
                pixel[3]    = normalizedToU8(alpha)
            }
        }
    }

    func doResizeFilter(dstImage: *Image, srcImage: *const Image, mode: Image.ResizeMode)
        where lends dstImage
    {
        if srcImage.pixelFormat.hasAlpha() and srcImage.alphaMode == .Straight
        {
            if srcImage.pixelFormat == .RGBA8
            {
                resizeStraightBytes!{false}(dstImage, srcImage, mode)
                return
            }

            if srcImage.pixelFormat == .BGRA8
            {
                resizeStraightBytes!{true}(dstImage, srcImage, mode)
                return
            }

            // Keep both filtered passes premultiplied in float, then quantize only after unassociation.
            var premultipliedSource = srcImage.convertedTo(.RGBAF32)
            premultipliedSource.convertAlphaTo(.Premultiplied)

            var tmp      = premultipliedSource.createSimilar(dstImage.width, srcImage.height)
            var filtered = premultipliedSource.createSimilar(dstImage.width, dstImage.height)
            scaleRow(ref tmp, ref premultipliedSource, mode)
            scaleCol(ref filtered, ref tmp, mode)
            filtered.convertAlphaTo(.Straight)
            filtered.writeConvertedPixels(dstImage)
            return
        }

        var tmp = srcImage.createSimilar(dstImage.width, srcImage.height)
        scaleRow(ref tmp, srcImage, mode)
        scaleCol(dstImage, ref tmp, mode)
    }

    func nearestSourceCoordinate(destinationCoordinate, sourceSize, destinationSize: s32)->u64
    {
        // The product of two positive s32 dimensions fits in u64 and preserves the exact floor.
        return cast(u64, destinationCoordinate) * cast(u64, sourceSize) / cast(u64, destinationSize)
    }

    func doResizeRaw(dstImage: *Image, srcImage: *const Image)
        where lends dstImage
    {
        // Every row reads the same source columns, so their place in a row is worked out once.
        let bpp8 = cast(u64, srcImage.bytesPerPixel)
        var offsets: Array!{u64}
        offsets.reserve(cast(u64, dstImage.width))
        for x in dstImage.width
        {
            offsets.add(nearestSourceCoordinate(x, srcImage.width, dstImage.width) * bpp8)
        }

        let columns = offsets.toSlice()
        let height  = dstImage.height
        let rows    = dstImage.storedRows()
        parallel for |rows, height, srcImage, columns| row in rows.count()
        {
            let line = nearestSourceCoordinate(cast(s32, row), srcImage.height, height)
            copyNearestRow(rows[row], rowOf(srcImage, line), srcImage.bytesPerPixel, columns)
        }
    }

    // Fills a row with the pixels of `source` found at the byte offsets `columns`.
    func copyNearestRow(target: [..] u8, source: [..] const u8, size: u64, columns: [..] const u64)
    {
        // The compiler writes a copy of a constant size in place.
        switch size
        {
        case 3:
            copyNearestPixels!{3}(target, source, columns)

        case 4:
            for column, x in columns
            {
                Slice.storeAt(target, x * 4, Slice.loadAt!{u32}(source, column))
            }

        case 16:
            copyNearestPixels!{16}(target, source, columns)

        default:
            for column, x in columns
            {
                Slice.copy(target[x * size to][until size], source[column to][until size])
            }
        }
    }

    func copyNearestPixels!{SIZE: u64}(target: [..] u8, source: [..] const u8, columns: [..] const u64)
    {
        for column, x in columns
        {
            Slice.copy(target[x * SIZE to][until SIZE], source[column to][until SIZE])
        }
    }

    func doResize(dstImage: *Image, srcImage: *const Image, mode: Image.ResizeMode)
        where lends dstImage
    {
        switch mode
        {
        case .Nearest: doResizeRaw(dstImage, srcImage)
        default:       doResizeFilter(dstImage, srcImage, mode)
        }
    }
}
