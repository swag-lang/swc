#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Replaces the color of every fully transparent pixel with `color`, leaving alpha alone.
    //
    // A pixel nothing covers still carries a color, and every operation that averages
    // neighbors pulls that color into the visible edge beside it: a linear sampler
    // minifying the image, a box downsample, a tint. Black behind a shape is exactly what
    // gives a scaled-down sprite its dark halo, so an atlas or an icon usually wants white
    // there, or the color of the art around it. Only pixels at alpha zero change, so what
    // the image actually shows is untouched.
    //
    // A premultiplied image is first converted to straight alpha, preserving logical colors of
    // pixels with nonzero alpha. The image's alpha mode is then `Straight`.
    //
    // A format without an alpha channel has no fully transparent pixel and is left as is.
    mtd setTransparentColor(color: Color)
        where lends me
    {
        if not .pixelFormat.hasAlpha() or not .pixelFormat.isPacked()
        {
            return
        }

        if .alphaMode == .Premultiplied
        {
            .convertAlphaTo(.Straight)
        }

        if .pixelFormat != .BGRA8 and .pixelFormat != .RGBA8
        {
            var context = .sampleValue(color)
            .transformLogicalPixels(ref context)
            {
                let replacement = deref cast(*const PixelValue, unwrap userData)
                if value.a == 0
                {
                    value.r = replacement.r
                    value.g = replacement.g
                    value.b = replacement.b
                }
            }

            return
        }

        var replacement = .transparentColorWord(color)
        .visitVectorBytes(ref replacement) #code(block, data)
        {
            let replacementWord = cast(*u32, unwrap data)
            let pixels          = Slice.loadAt!{Math.Simd.U32x4}(block, 0)
            let replaceMask     = (pixels & Math.Simd.splat(0xFF00_0000_u32)) == Math.Simd.splat(0_u32)
            let result          = (pixels & ~replaceMask) | (Math.Simd.splat(deref replacementWord) & replaceMask)
            Slice.storeAt(block, 0, result)
        }

        let pixels = .pixels.toSlice()
        var offset = .byteCount & ~15_u64
        while offset < .byteCount
        {
            if Slice.loadAt!{u32}(pixels, offset) >> 24 == 0
            {
                Slice.storeAt(pixels, offset, replacement)
            }

            offset += 4
        }
    }
}

impl Image
{
    internal mtd const transparentColorWord(color: Color)->u32
    {
        return .pixelFormat == .BGRA8 ? Math.make32(0, color.r, color.g, color.b) :
                                        Math.make32(0, color.b, color.g, color.r)
    }
}
