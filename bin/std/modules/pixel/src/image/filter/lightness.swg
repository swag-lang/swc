#global #[Swag.Proven(.BoundCheck)]
using Core

public impl Image
{
    // Adds a signed offset to every color channel.
    //
    // `factor` is clamped to [-1, 1], where one is the full channel range; results saturate.
    // Alpha is unchanged.
    mtd lightness(factor: f32 = 0.5)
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
                let values     = Math.Simd.load(block)
                let adjusted   = Math.Simd.addSaturating(values, adjustment)
                if params.keepAlpha
                {
                    Math.Simd.store(block, (values & alphaMask) | (adjusted & ~alphaMask))
                }
                else
                {
                    Math.Simd.store(block, adjusted)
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
                let values     = Math.Simd.load(block)
                let adjusted   = Math.Simd.subSaturating(values, adjustment)
                if params.keepAlpha
                {
                    Math.Simd.store(block, (values & alphaMask) | (adjusted & ~alphaMask))
                }
                else
                {
                    Math.Simd.store(block, adjusted)
                }
            }
        }

        let pixels = .pixels.storage()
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
