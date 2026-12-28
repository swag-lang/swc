#global #[Swag.StrictSafety]

using Core

#[Swag.Inline]
internal func imageGradientFactor(at, extent: s32)->f32
{
    return extent > 1 ? cast(f32, at) / cast(f32, extent - 1) : 0
}

struct FillGradient4Context
{
    topLeft, topRight, bottomLeft, bottomRight: Color
}

public impl Image
{
    // Fills the image with a horizontal gradient from `color0` on the left to `color1` on the right.
    mtd fillGradient(color0, color1: Color)
        where lends me
    {
        if not .pixelFormat.isPacked()
        {
            return
        }

        if not .hasStraightByteColors()
        {
            var context = {color0: color0, color1: color1}
            .transformLogicalPixels(ref context)
            {
                let params = deref cast(*const #decltype(context), unwrap userData)
                let factor = imageGradientFactor(x, image.width)
                let first  = image.sampleValue(params.color0)
                let second = image.sampleValue(params.color1)
                deref value = PixelValue{
                    Math.lerp(first.r, second.r, factor),
                    Math.lerp(first.g, second.g, factor),
                    Math.lerp(first.b, second.b, factor),
                    Math.lerp(first.a, second.a, factor)}
            }

            return
        }

        #[Swag.Mixin]
        mtd doIt!{PF: PixelFormat}()
        {
            let bytes = .pixels.toSlice()
            for x in .width
            {
                let pix     = bytes[cast(u64, x) * .bytesPerPixel to][until .bytesPerPixel]
                let factor0 = imageGradientFactor(x, .width)
                let b       = cast(u8, Math.lerp(cast(f32, color0.b), cast(f32, color1.b), factor0))
                let g       = cast(u8, Math.lerp(cast(f32, color0.g), cast(f32, color1.g), factor0))
                let r       = cast(u8, Math.lerp(cast(f32, color0.r), cast(f32, color1.r), factor0))
                var a       = 255_u8
                if PF.bitsPerPixel() == 32
                {
                    a = cast(u8, Math.lerp(cast(f32, color0.a), cast(f32, color1.a), factor0))
                }

                convertToRGBA8!{PF}(pix, r, g, b, a)
            }
        }

        switch .pixelFormat
        {
        case .BGR8:  .doIt!{BGR8}()
        case .BGRA8: .doIt!{BGRA8}()
        case .RGB8:  .doIt!{RGB8}()
        case .RGBA8: .doIt!{RGBA8}()
        default:     unreachable
        }

        .repeatFirstRow()
    }

    // Fills the image with a bilinear gradient between four corner colors.
    mtd fillGradient(topLeft, topRight, bottomLeft, bottomRight: Color)
        where lends me
    {
        if not .pixelFormat.isPacked()
        {
            return
        }

        var ctx = FillGradient4Context{topLeft, topRight, bottomLeft, bottomRight}
        if not .hasStraightByteColors()
        {
            .transformLogicalPixels(ref ctx)
            {
                let colors      = deref cast(*const FillGradient4Context, unwrap userData)
                let factor0     = imageGradientFactor(x, image.width)
                let factor1     = imageGradientFactor(y, image.height)
                let topLeft     = image.sampleValue(colors.topLeft)
                let topRight    = image.sampleValue(colors.topRight)
                let bottomLeft  = image.sampleValue(colors.bottomLeft)
                let bottomRight = image.sampleValue(colors.bottomRight)
                let lower       = PixelValue{
                    Math.lerp(bottomLeft.r, bottomRight.r, factor0), Math.lerp(bottomLeft.g, bottomRight.g, factor0),
                    Math.lerp(bottomLeft.b, bottomRight.b, factor0), Math.lerp(bottomLeft.a, bottomRight.a, factor0)}
                let upper = PixelValue{
                    Math.lerp(topLeft.r, topRight.r, factor0), Math.lerp(topLeft.g, topRight.g, factor0),
                    Math.lerp(topLeft.b, topRight.b, factor0), Math.lerp(topLeft.a, topRight.a, factor0)}
                deref value = PixelValue{
                    Math.lerp(lower.r, upper.r, factor1), Math.lerp(lower.g, upper.g, factor1),
                    Math.lerp(lower.b, upper.b, factor1), Math.lerp(lower.a, upper.a, factor1)}
            }

            return
        }

        #[Swag.Mixin]
        mtd doIt!{PF: PixelFormat}()
            where lends me
        {
            .transformPixels(ref ctx)
            {
                let colors  = cast(*FillGradient4Context, unwrap userData)
                let factor0 = imageGradientFactor(x, layout.width)
                let factor1 = imageGradientFactor(y, layout.height)
                let colH1   = Color.lerp(colors.topLeft, colors.topRight, factor0)
                let colH0   = Color.lerp(colors.bottomLeft, colors.bottomRight, factor0)
                let col     = Color.lerp(colH0, colH1, factor1)
                convertToRGBA8!{PF}(pix, col.r, col.g, col.b, col.a)
            }
        }

        switch .pixelFormat
        {
        case .BGR8:  .doIt!{BGR8}()
        case .BGRA8: .doIt!{BGRA8}()
        case .RGB8:  .doIt!{RGB8}()
        case .RGBA8: .doIt!{RGBA8}()
        default:     unreachable
        }
    }
}
