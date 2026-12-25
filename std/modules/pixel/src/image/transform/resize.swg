using Core

// Resolves one aspect-preserving dimension, keeping a positive request at least one pixel.
private func resizeAspectDimension(sourceSize, sourceBase, targetBase: s32)->s32
{
    // A product of two positive s32 dimensions fits in s64, preserving the exact floor.
    let scaled = cast(s64, sourceSize) * cast(s64, targetBase) / cast(s64, sourceBase)
    Swag.assert(scaled < 2_147_483_648,
                "resized dimension is outside the supported range")
    return Math.max(cast(s32, scaled), 1)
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
    {
        Swag.assert(newWidth >= 0 and newHeight >= 0 and (newWidth > 0 or newHeight > 0))
        let nw = newWidth != 0 ? newWidth : resizeAspectDimension(.width, .height, newHeight)
        let nh = newHeight != 0 ? newHeight : resizeAspectDimension(.height, .width, newWidth)
        Swag.assert(nw > 0 and nh > 0, "resized dimensions round to zero")
        if nw == .width and nh == .height
        {
            return
        }

        .allocWorkingBuffer(nw, nh, .pixelFormat)
        ResizeTools.doResize(.safeWorkingBuffer(), me, mode)
        .applyWorkingBuffer()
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
            Memory.copy(target.pixels.storage(), .pixels.storage(), .byteCount)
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

    #[Swag.Safety(.All, false)]
    func scaleRow(target: [..] u8, imgDst, imgSrc: *const Image, row: s64, contrib: *const LineContrib)
    {
        let bpp8   = imgDst.bytesPerPixel
        var dstRow = target.buffer
        let srcRow = imgSrc.pixels.storage() + row * bpp8 * imgSrc.width

        #[Swag.Mixin]
        func doIt!{BPP: u8}()
        {
            let crow0 = contrib.row.storage()
            for x in imgDst.width
            {
                let crow  = crow0 + x
                let left  = crow.left
                let right = crow.right

                #static if BPP == 32
                {
                    var da: f64
                }

                var dr, dg, db: f64
                var pw  = crow.weights.storage()
                var ptr = srcRow + left * bpp8
                for (right - left) + 1
                {
                    let f = deref pw
                    db += f * ptr[0]
                    dg += f * ptr[1]
                    dr += f * ptr[2]
                    #static if BPP == 32
                    {
                        da += f * ptr[3]
                    }

                    pw  += 1
                    ptr += bpp8
                }

                dstRow[0] = cast(u8, Math.round(db))
                dstRow[1] = cast(u8, Math.round(dg))
                dstRow[2] = cast(u8, Math.round(dr))
                #static if BPP == 32
                {
                    dstRow[3] = cast(u8, Math.round(da))
                }

                dstRow += bpp8
            }
        }

        switch imgSrc.bitsPerPixel
        {
        case 24: doIt!{24}()
        case 32: doIt!{32}()
        default: unreachable
        }
    }

    // Computes one row of the column pass, a run of samples at a time.
    //
    // Walking a picture down its columns touches another cache line at every sample. A run is
    // summed over all the source rows it needs before the next one, so each line is read once.
    // The products are fused, so that a tie rounds the same way whatever the code around them.
    #[Swag.Safety(.All, false)]
    func scaleColRow(output: [..] u8, imgDst, imgSrc: *const Image, row: s64, contrib: *const LineContrib)
    {
        let crow     = contrib.row.storage() + row
        let source   = imgSrc.pixels.storage() + cast(u64, crow.left) * cast(u64, imgSrc.rowStride)
        let target   = output.buffer
        let rowBytes = cast(u64, imgDst.width) * imgDst.bytesPerPixel
        var start: u64
        while start < rowBytes
        {
            let count  = Math.min(rowBytes - start, ColumnRun)
            var sums: [ColumnRun] f64
            var weight = crow.weights.storage()
            var line   = source + start
            for (crow.right - crow.left) + 1
            {
                let f = deref weight
                for i in count
                {
                    sums[i] = Math.mulAdd(f, line[i], sums[i])
                }

                weight += 1
                line   += cast(u64, imgSrc.rowStride)
            }

            for i in count
            {
                target[start + i] = cast(u8, Math.round(sums[i]))
            }

            start += count
        }
    }

    #[Swag.Safety(.All, false)]
    func scaleRowGeneric(target: [..] u8, imgDst, imgSrc: *const Image, row: s64, contrib: *const LineContrib)
    {
        let srcRow = imgSrc.pixels.storage() + cast(u64, row) * cast(u64, imgSrc.rowStride)
        let dstRow = target.buffer
        if imgSrc.pixelFormat == .RGBAF32 and imgDst.pixelFormat == .RGBAF32
        {
            for x in imgDst.width
            {
                let contribution = contrib.row[x]
                var sum          = PixelValue{0, 0, 0, 0}
                var weight       = contribution.weights.storage()
                for var sourceX = contribution.left; sourceX <= contribution.right; sourceX += 1
                {
                    let value  = cast([*] const f32, srcRow + cast(u64, sourceX) * imgSrc.bytesPerPixel)
                    let factor = cast(f32, deref weight)
                    sum.r  += value[0] * factor
                    sum.g  += value[1] * factor
                    sum.b  += value[2] * factor
                    sum.a  += value[3] * factor
                    weight += 1
                }

                let destination = cast([*] f32, dstRow + cast(u64, x) * imgDst.bytesPerPixel)
                destination[0] = sum.r
                destination[1] = sum.g
                destination[2] = sum.b
                destination[3] = sum.a
            }

            return
        }

        for x in imgDst.width
        {
            let contribution = contrib.row[x]
            var sum          = PixelValue{0, 0, 0, 0}
            var weight       = contribution.weights.storage()
            for var sourceX = contribution.left; sourceX <= contribution.right; sourceX += 1
            {
                let value  = readPixelValue(srcRow + cast(u64, sourceX) * imgSrc.bytesPerPixel, imgSrc.pixelFormat)
                let factor = cast(f32, deref weight)
                sum.r  += value.r * factor
                sum.g  += value.g * factor
                sum.b  += value.b * factor
                sum.a  += value.a * factor
                weight += 1
            }

            writePixelValue(dstRow + cast(u64, x) * imgDst.bytesPerPixel, imgDst.pixelFormat, sum)
        }
    }

    // Sums `count` premultiplied float pixels of the column pass from `source`, the first row that
    // contributes, into `sums`.
    #[Swag.Safety(.All, false)]
    func sumColFloats(sums: [*] Math.Simd.F32x4, source: [*] const u8, stride: u64, count: u64, crow: *const Contribution)
    {
        for i in count
        {
            sums[i] = Math.Simd.splat(0_f32)
        }

        var weight = crow.weights.storage()
        var line   = source
        for (crow.right - crow.left) + 1
        {
            let factor = Math.Simd.splat(cast(f32, deref weight))
            let pixels = cast([*] const f32, line)
            for i in count
            {
                sums[i] += Math.Simd.load(pixels + i * 4) * factor
            }

            weight += 1
            line   += stride
        }
    }

    // Computes one row of the column pass between two float pictures.
    func scaleColRowFloats(target: [..] u8, imgSrc: *const Image, row: s64, contrib: *const LineContrib)
    {
        let crow   = contrib.row.storage() + row
        let stride = cast(u64, imgSrc.rowStride)
        let source = imgSrc.pixels.storage() + cast(u64, crow.left) * stride
        sumColFloats(cast([*] Math.Simd.F32x4, target.buffer), source, stride, target.count / 16, crow)
    }

    #[Swag.Safety(.All, false)]
    func scaleColGeneric(target: Swag.Tile!{u8}, imgDst, imgSrc: *const Image, col: s64, contrib: *const LineContrib)
    {
        let srcCol = imgSrc.pixels.storage() + cast(u64, col) * imgSrc.bytesPerPixel
        for y in imgDst.height
        {
            let contribution = contrib.row[y]
            var sum          = PixelValue{0, 0, 0, 0}
            var weight       = contribution.weights.storage()
            for var sourceY = contribution.left; sourceY <= contribution.right; sourceY += 1
            {
                let value  = readPixelValue(srcCol + cast(u64, sourceY) * cast(u64, imgSrc.rowStride), imgSrc.pixelFormat)
                let factor = cast(f32, deref weight)
                sum.r  += value.r * factor
                sum.g  += value.g * factor
                sum.b  += value.b * factor
                sum.a  += value.a * factor
                weight += 1
            }

            writePixelValue(target[cast(u64, y)].buffer, imgDst.pixelFormat, sum)
        }
    }

    func scaleCol(imgDst: *Image, imgSrc: *const Image, rmode: Image.ResizeMode)
    {
        let sh      = cast(s64, imgSrc.height)
        let dh      = cast(s64, imgDst.height)
        let contrib = calcContributions(dh, sh, cast(f64, dh) / sh, rmode)
        let format  = imgSrc.pixelFormat
        let legacy  = format == .BGR8 or format == .BGRA8 or format == .RGB8 or format == .RGBA8

        // Each row, or column, owns disjoint destination pixels. The join keeps the shared
        // weights alive.
        let weights = ref contrib
        let target  = imgDst.geometry()
        if legacy or format == .RGBAF32
        {
            let rows = imgDst.storedRows()
            parallel for |rows, const target, imgSrc, weights, legacy| index in rows.count()
            {
                if legacy
                {
                    scaleColRow(rows[index], ref target, imgSrc, cast(s64, index), weights)
                }
                else
                {
                    scaleColRowFloats(rows[index], imgSrc, cast(s64, index), weights)
                }
            }

            return
        }

        let columns = Swag.tilesOf(imgDst.pixels.toSlice(), cast(u64, imgDst.rowStride), imgDst.bytesPerPixel, cast(u32, imgDst.height))
        parallel for |columns, const target, imgSrc, weights| index in columns.count()
        {
            scaleColGeneric(columns[index], ref target, imgSrc, cast(s64, index), weights)
        }
    }

    func scaleRow(imgDst: *Image, imgSrc: *const Image, rmode: Image.ResizeMode)
    {
        let sw      = cast(s64, imgSrc.width)
        let dw      = cast(s64, imgDst.width)
        let contrib = calcContributions(dw, sw, cast(f64, dw) / sw, rmode)
        let format  = imgSrc.pixelFormat
        let legacy  = format == .BGR8 or format == .BGRA8 or format == .RGB8 or format == .RGBA8

        // Rows share only the source and weights; the next pass starts after this join.
        let weights = ref contrib
        let target  = imgDst.geometry()
        let rows    = imgDst.storedRows()
        parallel for |rows, const target, imgSrc, weights, legacy| index in rows.count()
        {
            if legacy
            {
                scaleRow(rows[index], ref target, imgSrc, cast(s64, index), weights)
            }
            else
            {
                scaleRowGeneric(rows[index], ref target, imgSrc, cast(s64, index), weights)
            }
        }
    }

    // Filters straight-alpha bytes through premultiplied floats, quantized once at the end.
    //
    // The source is widened a row at a time and the result narrowed a run at a time: only the
    // picture between the two passes exists in float, not the four times larger copies of both.
    func resizeStraightBytes!{BLUEFIRST: bool}(dstImage: *Image, srcImage: *const Image, mode: Image.ResizeMode)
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
            widenRow!{BLUEFIRST}(wide[row], srcImage, cast(s64, row), columns)
        }

        let narrow = dstImage.storedRows()
        parallel for |narrow, middle, lines| row in narrow.count()
        {
            narrowRow!{BLUEFIRST}(narrow[row], middle, cast(s64, row), lines)
        }
    }

    // Premultiplies row `row` of the source as floats and filters it along the row.
    #[Swag.Safety(.All, false)]
    func widenRow!{BLUEFIRST: bool}(output: [..] u8, imgSrc: *const Image, row: s64, contrib: *const LineContrib)
    {
        let width  = cast(u64, imgSrc.width)
        let source = imgSrc.pixels.storage() + cast(u64, row) * cast(u64, imgSrc.rowStride)
        let target = cast([*] Math.Simd.F32x4, output.buffer)
        var line: Array!{f32}
        line.reserve(width * 4)
        let values = line.storage()
        for x in width
        {
            let pixel = source + x * 4
            let value = values + x * 4
            let alpha = cast(f32, pixel[3]) / 255.0
            #static if BLUEFIRST
            {
                value[0] = cast(f32, pixel[2]) / 255.0 * alpha
                value[1] = cast(f32, pixel[1]) / 255.0 * alpha
                value[2] = cast(f32, pixel[0]) / 255.0 * alpha
            }
            else
            {
                value[0] = cast(f32, pixel[0]) / 255.0 * alpha
                value[1] = cast(f32, pixel[1]) / 255.0 * alpha
                value[2] = cast(f32, pixel[2]) / 255.0 * alpha
            }

            value[3] = alpha
        }

        let crow0 = contrib.row.storage()
        for x in output.count / 16
        {
            let crow   = crow0 + x
            var sum    = Math.Simd.splat(0_f32)
            var weight = crow.weights.storage()
            var value  = values + cast(u64, crow.left) * 4
            for (crow.right - crow.left) + 1
            {
                sum    += Math.Simd.load(value) * Math.Simd.splat(cast(f32, deref weight))
                weight += 1
                value  += 4
            }

            target[x] = sum
        }
    }

    // Filters row `row` of the destination down the columns and stores it as straight bytes.
    #[Swag.Safety(.All, false)]
    func narrowRow!{BLUEFIRST: bool}(output: [..] u8, imgSrc: *const Image, row: s64, contrib: *const LineContrib)
    {
        const Run = 32_u64
        let crow   = contrib.row.storage() + row
        let stride = cast(u64, imgSrc.rowStride)
        let source = imgSrc.pixels.storage() + cast(u64, crow.left) * stride
        let target = output.buffer
        let width  = output.count / 4
        var sums: [Run] Math.Simd.F32x4
        for var start = 0_u64; start < width; start += Run
        {
            let count = Math.min(width - start, Run)
            sumColFloats(ref sums[0], source + start * 16, stride, count, crow)
            for i in count
            {
                let value = cast([*] const f32, ref sums[i])
                let pixel = target + (start + i) * 4
                let alpha = value[3]
                var red, green, blue: f32 = 0
                if alpha > 0
                {
                    red   = value[0] / alpha
                    green = value[1] / alpha
                    blue  = value[2] / alpha
                }

                #static if BLUEFIRST
                {
                    pixel[0] = normalizedToU8(blue)
                    pixel[2] = normalizedToU8(red)
                }
                else
                {
                    pixel[0] = normalizedToU8(red)
                    pixel[2] = normalizedToU8(blue)
                }

                pixel[1] = normalizedToU8(green)
                pixel[3] = normalizedToU8(alpha)
            }
        }
    }

    func doResizeFilter(dstImage: *Image, srcImage: *const Image, mode: Image.ResizeMode)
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
    {
        // Every row reads the same source columns, so their place in a row is worked out once.
        let bpp8 = cast(u64, srcImage.bytesPerPixel)
        var offsets: Array!{u64}
        offsets.reserve(cast(u64, dstImage.width))
        for x in dstImage.width
        {
            offsets.add(nearestSourceCoordinate(x, srcImage.width, dstImage.width) * bpp8)
        }

        let columns = offsets.storage()
        let target  = dstImage.geometry()
        let rows    = dstImage.storedRows()
        parallel for |rows, const target, srcImage, columns| row in rows.count()
        {
            copyNearestRow(rows[row], ref target, srcImage, cast(s32, row), columns)
        }
    }

    // Fills row `row` with the source pixels found at the byte offsets `columns` of its nearest row.
    #[Swag.Safety(.All, false)]
    func copyNearestRow(output: [..] u8, dstImage, srcImage: *const Image, row: s32, columns: [*] const u64)
    {
        let line   = nearestSourceCoordinate(row, srcImage.height, dstImage.height)
        let source = srcImage.pixels.storage() + line * cast(u64, srcImage.rowStride)
        let target = output.buffer
        let width  = cast(u64, dstImage.width)
        if srcImage.bitsPerPixel == 32
        {
            for x in width
            {
                cast([*] u32, target)[x] = deref cast(*const u32, source + columns[x])
            }

            return
        }

        // The compiler writes a copy of a constant size in place.
        let bpp8 = cast(u64, dstImage.bytesPerPixel)
        switch bpp8
        {
        case 3:
            copyNearestPixels!{3}(target, source, width, columns)

        case 16:
            copyNearestPixels!{16}(target, source, width, columns)

        default:
            for x in width
            {
                Memory.copy(target + x * bpp8, source + columns[x], bpp8)
            }
        }
    }

    #[Swag.Safety(.All, false)]
    func copyNearestPixels!{SIZE: u64}(target: [*] u8, source: [*] const u8, width: u64, columns: [*] const u64)
    {
        for x in width
        {
            Memory.copy(target + x * SIZE, source + columns[x], SIZE)
        }
    }

    func doResize(dstImage: *Image, srcImage: *const Image, mode: Image.ResizeMode)
    {
        switch mode
        {
        case .Nearest: doResizeRaw(dstImage, srcImage)
        default:       doResizeFilter(dstImage, srcImage, mode)
        }
    }
}
