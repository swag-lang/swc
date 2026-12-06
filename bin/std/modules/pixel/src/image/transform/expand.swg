using Core

impl Image
{
    mtd const getWH(l, t, r, b: s32)->{ w, h: s32 }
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

        let srcW = retainedWidth * .bytesPerPixel
        let srcH = retainedHeight

        var dstPix = dstImage.pixels.storage() + dstY * dstImage.rowStride
        dstPix += dstX * .bytesPerPixel

        for cy in srcH
        {
            var srcPix = .pixels.storage() + (srcY + cy) * .rowStride
            srcPix += cast(u64, (srcX * .bytesPerPixel))
            Memory.copy(dstPix, srcPix, srcW)
            dstPix += dstImage.rowStride
        }
    }

    // Grows the image by a margin on each side, filled with `color`.
    //
    // `l`, `t`, `r` and `b` are the left, top, right and bottom margins in pixels, in picture
    // coordinates like [[Pixel.Image.crop]]. A negative margin removes that many pixels from its
    // side instead. The resulting width and height must each be positive and fit in `s32`.
    public mtd expand(l, t, r, b: s32, color: Color = Color.fromArgb(Argb.White))
    {
        let {w: cw, h: ch} = .getWH(l, t, r, b)
        .allocWorkingBuffer(cw, ch, .pixelFormat)
        .doExpand(.safeWorkingBuffer(), l, t, r, b, color)
        .applyWorkingBuffer()
    }

    // Returns a copy expanded under the dimension and margin rules of [[Pixel.Image.expand]].
    public mtd const expanded(l, t, r, b: s32, color: Color = Color.fromArgb(Argb.White))->Image
    {
        let {w: cw, h: ch}      = .getWH(l, t, r, b)
        var result: #returntype = create(cw, ch, .pixelFormat, alphaMode: me.alphaMode)
        .doExpand(ref result, l, t, r, b, color)
        result.metadata = .metadata
        return result
    }
}
