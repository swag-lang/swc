#global #[Swag.StrictSafety]

using Core

impl Image
{
    internal mtd const expandedDimensions(l, t, r, b: s32)->struct { width, height: s64 }
    {
        return {cast(s64, .width) + l + r, cast(s64, .height) + t + b}
    }

    mtd const expandedSize(l, t, r, b: s32)->struct { w, h: s32 }
    {
        let size = .expandedDimensions(l, t, r, b)
        Swag.assert(size.width > 0 and
                    size.width <= Swag.S32.Max and
                    size.height > 0 and
                    size.height <= Swag.S32.Max)
        return {w: cast(s32, size.width), h: cast(s32, size.height)}
    }

    mtd const doExpand(dstImage: *Image, left, bottom: s32, color: Color)
        where lends dstImage
    {
        dstImage.fill(color)

        // The bottom margin places the source in the bottom-up destination buffer.
        let region = clipImageMix(dstImage.width, dstImage.height, .width, .height, left, bottom)
        if region.width == 0
        {
            return
        }

        let pixelBytes   = cast(u64, .bytesPerPixel)
        let sourceStride = cast(u64, .rowStride)
        let targetStride = cast(u64, dstImage.rowStride)
        let copyBytes    = cast(u64, region.width) * pixelBytes
        let source       = cast(u64, region.srcY) * sourceStride + cast(u64, region.srcX) * pixelBytes
        let target       = cast(u64, region.dstY) * targetStride + cast(u64, region.dstX) * pixelBytes

        for row in cast(u64, region.height)
        {
            let from = source + row * sourceStride
            let into = target + row * targetStride
            Slice.copy(dstImage.pixels.toSlice()[into until into + copyBytes], .pixels.toSlice()[from until from + copyBytes])
        }
    }

    // Grows the image by a margin on each side, filled with `color`.
    //
    // `l`, `t`, `r` and `b` are the left, top, right and bottom margins in pixels, in picture
    // coordinates like [[Pixel.Image.crop]]. A negative margin removes that many pixels from its
    // side instead. The resulting width and height must each be positive and fit in `s32`.
    public mtd expand(l, t, r, b: s32, color: Color = Color.fromArgb(Argb.White))
        where ends .pixels
        where ends .workingBuffer
    {
        let {w: cw, h: ch} = .expandedSize(l, t, r, b)
        var result         = .takeWorkingImage(cw, ch, .pixelFormat)
        .doExpand(ref result, l, b, color)
        .applyWorkingImage(ref result)
    }

    // Returns a copy expanded under the dimension and margin rules of [[Pixel.Image.expand]].
    public mtd const expanded(l, t, r, b: s32, color: Color = Color.fromArgb(Argb.White))->Image
    {
        let {w: cw, h: ch}      = .expandedSize(l, t, r, b)
        var result: #returntype = .createSimilar(cw, ch)
        .doExpand(ref result, l, b, color)
        result.metadata = .metadata
        return result
    }
}
