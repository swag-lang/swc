#global #[Swag.StrictSafety]

using Core

impl Image
{
    // Selects how source pixels are combined with a destination image.
    public enum MixMode
    {
        Copy           // Replace destination pixels with source pixels.
        SourceOver     // Composite straight-alpha source pixels over the destination.
    }

    mtd const doMix(dstImage: *Image, srcImage: Image, x, y: s32, mode = MixMode.Copy)
        where lends dstImage
    {
        Swag.assert(srcImage.pixelFormat.hasAlpha() or mode != .SourceOver)

        Slice.copy(dstImage.pixels.toSlice()[until .byteCount], .pixels.toSlice()[until .byteCount])

        let x64      = cast(s64, x)
        let y64      = cast(s64, y)
        let left64   = Math.max(x64, 0)
        let top64    = Math.max(y64, 0)
        let right64  = Math.min(x64 + cast(s64, srcImage.width), cast(s64, .width))
        let bottom64 = Math.min(y64 + cast(s64, srcImage.height), cast(s64, .height))
        if left64 >= right64 or top64 >= bottom64
        {
            return
        }

        let left   = cast(s32, left64)
        let top    = cast(s32, top64)
        let right  = cast(s32, right64)
        let bottom = cast(s32, bottom64)

        var context = {
            dst: dstImage.geometry(),
            src: cast(*const Image, ref srcImage),
            dstX: cast(u64, left),
            srcX: cast(u64, (left64 - x64)),
            srcY: cast(u64, (top64 - y64)),
            width: right - left,
            mode: mode}

        let stride = cast(u64, dstImage.rowStride)
        let rows   = Swag.partsOf(dstImage.pixels.toSlice()[cast(u64, top) * stride until cast(u64, bottom) * stride], stride)
        parallel for |const context, rows| row in rows.count()
        {
            let dst    = ref context.dst
            let src    = context.src
            let width  = cast(u64, context.width)
            let dstRow = rows[row][context.dstX * dst.bytesPerPixel to][until width * dst.bytesPerPixel]
            let srcRow = src.pixels.toSlice()[(context.srcY + row) * cast(u64, src.rowStride) + context.srcX * src.bytesPerPixel to][until width * src.bytesPerPixel]

            if context.mode == .Copy and
               dst.pixelFormat == src.pixelFormat and
               dst.alphaMode == src.alphaMode
            {
                Slice.copy(dstRow, srcRow)
            }
            else
            {
                for column in width
                {
                    let pixDst = dstRow[column * dst.bytesPerPixel to][until dst.bytesPerPixel]
                    let pixSrc = srcRow[column * src.bytesPerPixel to][until src.bytesPerPixel]
                    let source = readLogicalPixelValue(pixSrc, src.pixelFormat, src.alphaMode)
                    var output = source
                    if context.mode == .SourceOver
                    {
                        let destination = readLogicalPixelValue(pixDst, dst.pixelFormat, dst.alphaMode)
                        output.a = source.a + destination.a * (1.0 - source.a)
                        if output.a == 0.0
                        {
                            output = {0, 0, 0, 0}
                        }
                        else
                        {
                            let destinationFactor = destination.a * (1.0 - source.a)
                            output.r = (source.r * source.a + destination.r * destinationFactor) / output.a
                            output.g = (source.g * source.a + destination.g * destinationFactor) / output.a
                            output.b = (source.b * source.a + destination.b * destinationFactor) / output.a
                        }
                    }

                    writeLogicalPixelValue(pixDst, dst.pixelFormat, dst.alphaMode, output)
                }
            }
        }
    }

    // Draws `srcImage` into the image, in place.
    //
    // `(x, y)` places the bottom-left corner of `srcImage` in buffer coordinates: `x` counts
    // columns from the left and `y` counts rows up from the bottom of the picture. The part of
    // `srcImage` outside the image is ignored. [[Pixel.Image.MixMode.SourceOver]] requires a
    // source format with alpha.
    public mtd mix(srcImage: Image, x, y: s32, mode = MixMode.Copy)
        where ends .pixels
        where ends .workingBuffer
    {
        Swag.assert(.pixelFormat.isPacked() and srcImage.pixelFormat.isPacked(), "mixing planar images is unsupported")
        Swag.assert(.pixels.buffer != null)
        var result = .takeWorkingImage()
        .doMix(ref result, srcImage, x, y, mode)
        .applyWorkingImage(ref result)
    }

    // Returns a copy of the image with `srcImage` drawn at `(x, y)`, placed as by [[Pixel.Image.mix]].
    public mtd const mixed(srcImage: Image, x, y: s32, mode = MixMode.Copy)->Image
    {
        Swag.assert(.pixels.buffer != null)
        Swag.assert(.pixelFormat.isPacked() and srcImage.pixelFormat.isPacked(), "mixing planar images is unsupported")
        var result: #returntype = .createSimilar(.width, .height)
        .doMix(ref result, srcImage, x, y, mode)
        result.metadata = .metadata
        return result
    }
}
