#global #[Swag.StrictSafety]

using Swag, Core

impl ImageReader
{
    #[Swag.Inline]
    func blendOver(source, behind: PixelValue)->PixelValue
    {
        let remainder = behind.a * (1 - source.a)
        let alpha     = source.a + remainder
        if alpha > 0
        {
            let red   = (source.r * source.a + behind.r * remainder) / alpha
            let green = (source.g * source.a + behind.g * remainder) / alpha
            let blue  = (source.b * source.a + behind.b * remainder) / alpha
            return {red, green, blue, alpha}
        }

        return {0, 0, 0, 0}
    }

    #[Swag.Inline]
    func blendRgba8Divide!{Shift: u32}(source, behind, sourceWeight, behindWeight, divisor, reciprocal, bias: Math.Simd.U32x4)->Math.Simd.U32x4
    {
        let sourceByte = (source >> Shift) & 255_u32
        let behindByte = (behind >> Shift) & 255_u32
        let numerator  = sourceByte * sourceWeight + behindByte * behindWeight + bias

        // The rounded numerator is below 2^24 and at most 255.5 times
        // the divisor, so its product with the Q24 reciprocal fits in a dword.
        let estimate = (numerator * reciprocal) >> 24
        let residual = numerator - estimate * divisor
        return (estimate - (residual >= divisor)) << Shift
    }

    #[Swag.Inline]
    func blendRgba8Lanes(source, behind: Math.Simd.U32x4)->Math.Simd.U32x4
    {
        using Math.Simd
        let sourceAlpha  = source >> 24
        let behindAlpha  = behind >> 24
        let sourceWeight = sourceAlpha * 255_u32
        let behindWeight = behindAlpha * (splat(255_u32) - sourceAlpha)
        let alpha        = sourceWeight + behindWeight
        let divisor      = Swag.max(alpha, splat(1_u32))
        let lanes        = cast([4] u32, divisor)
        const ReciprocalScale = 0x00FF_FFFF_u32
        let reciprocal = cast(U32x4, [ReciprocalScale / lanes[0], ReciprocalScale / lanes[1],
                                      ReciprocalScale / lanes[2], ReciprocalScale / lanes[3]])
        let bias = alpha >> 1

        // The input to the multiply is at most 65,152, within the exact range of division by 255.
        let roundedAlpha = ((alpha + 127_u32) * 0x8081_u32) >> 23
        return blendRgba8Divide!{0}(source, behind, sourceWeight, behindWeight, divisor, reciprocal, bias) |
               blendRgba8Divide!{8}(source, behind, sourceWeight, behindWeight, divisor, reciprocal, bias) |
               blendRgba8Divide!{16}(source, behind, sourceWeight, behindWeight, divisor, reciprocal, bias) |
               (roundedAlpha << 24)
    }

    #[Swag.Inline]
    func blendRgba8Channel!{Shift: u32}(source, behind, sourceWeight, behindWeight, alpha: u32)->u32
    {
        let sourceByte = (source >> Shift) & 255
        let behindByte = (behind >> Shift) & 255
        let numerator  = sourceByte * sourceWeight + behindByte * behindWeight
        return ((numerator + alpha / 2) / alpha) << Shift
    }

    #[Swag.Inline]
    func blendRgba8Pixel(source, behind: u32)->u32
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
        return blendRgba8Channel!{0}(source, behind, sourceWeight, behindWeight, alpha) |
               blendRgba8Channel!{8}(source, behind, sourceWeight, behindWeight, alpha) |
               blendRgba8Channel!{16}(source, behind, sourceWeight, behindWeight, alpha) |
               (((alpha + 127) / 255) << 24)
    }

    func blendRgba8Row(source: [..] const u8, target: [..] u8, width: u64)
    {
        let zero    = Math.Simd.splat(0_u32)
        let maximum = Math.Simd.splat(255_u32)
        var x: u64
        while width - x >= 4
        {
            let colors = Slice.loadAt!{Math.Simd.U32x4}(source, x * 4)
            let alpha  = colors >> 24
            let opaque = alpha == maximum
            let behind = Slice.loadAt!{Math.Simd.U32x4}(target, x * 4)
            if Math.Simd.bitmask(opaque | (alpha == zero)) == 0xF
            {
                // A transparent source retains visible destination colors and clears hidden RGB.
                let visible = (behind >> 24) != zero
                Slice.storeAt(target, x * 4, (colors & opaque) | (behind & visible & ~opaque))
            }
            else
            {
                Slice.storeAt(target, x * 4, blendRgba8Lanes(colors, behind))
            }

            x += 4
        }

        for pixel in x until width
        {
            Slice.storeAt(target, pixel * 4, blendRgba8Pixel(Slice.loadAt!{u32}(source, pixel * 4), Slice.loadAt!{u32}(target, pixel * 4)))
        }
    }

    // Source-over on clear pixels only needs to discard RGB for fully transparent source pixels.
    func copyOverTransparentRgba8(source: [..] const u8, target: [..] u8, width: u64)
    {
        using Math.Simd
        let zero = splat(0_u32)
        var x: u64
        while width - x >= 4
        {
            let colors = Slice.loadAt!{U32x4}(source, x * 4)
            Slice.storeAt(target, x * 4, colors & ((colors >> 24) != zero))
            x += 4
        }

        for pixel in x until width
        {
            let color = Slice.loadAt!{u32}(source, pixel * 4)
            Slice.storeAt(target, pixel * 4, color >> 24 ? color : 0_u32)
        }
    }
}
