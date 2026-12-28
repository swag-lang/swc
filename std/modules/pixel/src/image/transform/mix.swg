#global #[Swag.StrictSafety]

using Core

internal struct ImageMixRegion
{
    dstX, dstY:    s32
    srcX, srcY:    s32
    width, height: s32
}

// Intersects rectangles in bottom-up buffer coordinates before narrowing their offsets.
internal func clipImageMix(dstWidth, dstHeight, srcWidth, srcHeight, x, y: s32)->ImageMixRegion
{
    let x64     = cast(s64, x)
    let y64     = cast(s64, y)
    let left    = Math.max(x64, 0)
    let lowRow  = Math.max(y64, 0)
    let right   = Math.min(x64 + cast(s64, srcWidth), cast(s64, dstWidth))
    let highRow = Math.min(y64 + cast(s64, srcHeight), cast(s64, dstHeight))
    if left >= right or lowRow >= highRow
    {
        return {}
    }

    return {dstX: cast(s32, left), dstY: cast(s32, lowRow),
            srcX: cast(s32, left - x64), srcY: cast(s32, lowRow - y64),
            width: cast(s32, right - left), height: cast(s32, highRow - lowRow)}
}

#[Swag.Inline]
private func blendRgba8Channel!{Shift: u32, Saturate: bool}(source, behind, sourceWeight, behindWeight, divisor: u32)->u32
{
    let sourceByte = (source >> Shift) & 255
    let behindByte = (behind >> Shift) & 255
    let numerator  = sourceByte * sourceWeight + behindByte * behindWeight
    let color = (numerator + divisor / 2) / divisor
    return (Saturate ? Math.min(color, 255) : color) << Shift
}

#[Swag.Inline]
private func blendRgba8Colors!{Saturate: bool}(source, behind, sourceWeight, behindWeight, divisor: u32)->u32
{
    return blendRgba8Channel!{0, Saturate}(source, behind, sourceWeight, behindWeight, divisor) |
           blendRgba8Channel!{8, Saturate}(source, behind, sourceWeight, behindWeight, divisor) |
           blendRgba8Channel!{16, Saturate}(source, behind, sourceWeight, behindWeight, divisor)
}

#[Swag.Inline]
internal func blendRgba8Pixel(source, behind: u32)->u32
{
    let sourceAlpha = source >> 24
    let behindAlpha = behind >> 24
    if not sourceAlpha
    {
        return behindAlpha ? behind : 0
    }

    if sourceAlpha == 255 or not behindAlpha
    {
        return source
    }

    // The weights share a denominator of 255 squared. Cancel it for each color so
    // exact half-byte values round up regardless of floating-point contraction.
    let sourceWeight = sourceAlpha * 255
    let behindWeight = behindAlpha * (255 - sourceAlpha)
    let alpha        = sourceWeight + behindWeight
    return blendRgba8Colors!{false}(source, behind, sourceWeight, behindWeight, alpha) |
           (((alpha + 127) / 255) << 24)
}

#[Swag.Inline]
internal func blendPremultipliedRgba8Pixel(source, behind: u32)->u32
{
    let sourceAlpha = source >> 24
    let behindAlpha = behind >> 24
    let transmission = 255 - sourceAlpha
    let alpha = (sourceAlpha * 255 + behindAlpha * transmission + 127) / 255

    // Unassociation and the final reassociation cancel when the input has
    // coverage. Zero-alpha inputs contribute zero even with hidden colors.
    // Malformed colors keep their stored magnitude until the final saturation.
    let sourceWeight = sourceAlpha ? 255_u32 : 0_u32
    let behindWeight = behindAlpha ? transmission : 0_u32
    return blendRgba8Colors!{true}(source, behind, sourceWeight, behindWeight, 255) | (alpha << 24)
}

impl Image
{
    // Selects how source pixels are combined with a destination image.
    public enum MixMode
    {
        Copy           // Replace destination pixels with source pixels.
        SourceOver     // Composite source pixels over the destination.
    }

    mtd const doMix(dstImage: *Image, srcImage: Image, x, y: s32, mode = MixMode.Copy)
        where lends dstImage
    {
        Swag.assert(srcImage.pixelFormat.hasAlpha() or mode != .SourceOver)

        Slice.copy(dstImage.pixels.toSlice()[until .byteCount], .pixels.toSlice()[until .byteCount])

        let region = clipImageMix(.width, .height, srcImage.width, srcImage.height, x, y)
        if region.width == 0
        {
            return
        }

        var context = {
            dst: dstImage.geometry(),
            src: cast(*const Image, ref srcImage),
            dstX: cast(u64, region.dstX),
            srcX: cast(u64, region.srcX),
            srcY: cast(u64, region.srcY),
            width: region.width,
            mode: mode}

        let stride = cast(u64, dstImage.rowStride)
        let first = cast(u64, region.dstY) * stride
        let last  = first + cast(u64, region.height) * stride
        let rows  = Swag.partsOf(dstImage.pixels.toSlice()[first until last], stride)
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
