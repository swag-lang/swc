#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Adds a signed offset to every color channel.
    //
    // `factor` is clamped to [-1, 1], where one is the full channel range; results saturate.
    // Alpha is unchanged.
    mtd lightness(factor: f32 = 0.5)
        where lends me
    {
        if not .pixelFormat.isPacked()
        {
            return
        }

        if .pixelFormat.isGrayscale() or .pixelFormat.bitDepth() != 8 or .alphaMode == .Premultiplied
        {
            var context = Math.clamp(factor, -1.0, 1.0)
            .transformLogicalPixels(ref context)
            {
                let adjustment = deref cast(*const f32, unwrap userData)
                value.r += adjustment
                value.g += adjustment
                value.b += adjustment
            }

            return
        }

        let level     = cast(s32, (Math.clamp(factor, -1.0, 1.0) * 255.0))
        let keepAlpha = .pixelFormat.hasAlpha()
        var context   = {adjustment: cast(u8, Math.abs(level)), keepAlpha: keepAlpha}
        if level >= 0
        {
            .visitVectorBytes(ref context) #code(block, data)
            {
                let params     = cast(*#decltype(context), unwrap data)
                let adjustment = Math.Simd.splat(params.adjustment)
                let alphaMask  = cast(Math.Simd.U8x16, [0_u8, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255])
                let values     = Slice.loadAt!{Math.Simd.U8x16}(block, 0)
                let adjusted   = Math.Simd.addSaturating(values, adjustment)
                if params.keepAlpha
                {
                    Slice.storeAt(block, 0, (values & alphaMask) | (adjusted & ~alphaMask))
                }
                else
                {
                    Slice.storeAt(block, 0, adjusted)
                }
            }
        }
        else
        {
            .visitVectorBytes(ref context) #code(block, data)
            {
                let params     = cast(*#decltype(context), unwrap data)
                let adjustment = Math.Simd.splat(params.adjustment)
                let alphaMask  = cast(Math.Simd.U8x16, [0_u8, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255])
                let values     = Slice.loadAt!{Math.Simd.U8x16}(block, 0)
                let adjusted   = Math.Simd.subSaturating(values, adjustment)
                if params.keepAlpha
                {
                    Slice.storeAt(block, 0, (values & alphaMask) | (adjusted & ~alphaMask))
                }
                else
                {
                    Slice.storeAt(block, 0, adjusted)
                }
            }
        }

        let pixels = .pixels.toSlice()
        var offset = .byteCount & ~15_u64
        while offset < .byteCount
        {
            if not .pixelFormat.hasAlpha() or offset & 3 != 3
            {
                pixels[offset] = cast(u8, Math.clamp(cast(s32, pixels[offset]) + level, 0, 255))
            }

            offset += 1
        }
    }
}
