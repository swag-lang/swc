#global #[Swag.StrictSafety]

using Core

impl Image
{
    mtd const expandedSize(l, t, r, b: s32)->struct { w, h: s32 }
    {
        let width  = cast(s64, .width) + l + r
        let height = cast(s64, .height) + t + b
        Swag.assert(width > 0 and
                    width <= Swag.S32.Max and
                    height > 0 and
                    height <= Swag.S32.Max)
        return {w: cast(s32, width), h: cast(s32, height)}
    }

    mtd const doExpand(dstImage: *Image, l, t, r, b: s32, color: Color)
        where lends dstImage
    {
        dstImage.fill(color)

        // Rows are stored bottom-up, so the first buffer rows are the bottom of the picture: the
        // vertical offset comes from the bottom margin.
        let retainedWidth  = .width + Math.min(l, 0) + Math.min(r, 0)
        let retainedHeight = .height + Math.min(t, 0) + Math.min(b, 0)
        if retainedWidth <= 0 or retainedHeight <= 0
        {
            return
        }

        let dstX = l < 0 ? 0 : l
        let dstY = b < 0 ? 0 : b
        let srcX = l < 0 ? -l : 0
        let srcY = b < 0 ? -b : 0

        let pixelBytes   = cast(u64, .bytesPerPixel)
        let sourceStride = cast(u64, .rowStride)
        let targetStride = cast(u64, dstImage.rowStride)
        let copyBytes    = cast(u64, retainedWidth) * pixelBytes
        let source       = cast(u64, srcY) * sourceStride + cast(u64, srcX) * pixelBytes
        let target       = cast(u64, dstY) * targetStride + cast(u64, dstX) * pixelBytes

        for row in cast(u64, retainedHeight)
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
        .doExpand(ref result, l, t, r, b, color)
        .applyWorkingImage(ref result)
    }

    // Returns a copy expanded under the dimension and margin rules of [[Pixel.Image.expand]].
    public mtd const expanded(l, t, r, b: s32, color: Color = Color.fromArgb(Argb.White))->Image
    {
        let {w: cw, h: ch}      = .expandedSize(l, t, r, b)
        var result: #returntype = .createSimilar(cw, ch)
        .doExpand(ref result, l, t, r, b, color)
        result.metadata = .metadata
        return result
    }
}
