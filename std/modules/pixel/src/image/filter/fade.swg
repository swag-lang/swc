#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Blends the color channels toward `color`.
    //
    // `factor` is expected in [0, 1], from the original image at zero to `color` at one.
    // Alpha is unchanged.
    mtd fade(color: Color, factor: f32 = 0.5)
        where lends me
    {
        if not .pixelFormat.isPacked()
        {
            return
        }

        if .pixelFormat.isGrayscale() or .pixelFormat.bitDepth() != 8 or .alphaMode == .Premultiplied
        {
            var target = PixelValue{cast(f32, color.r) / 255.0, cast(f32, color.g) / 255.0,
                                    cast(f32, color.b) / 255.0, cast(f32, color.a) / 255.0}
            var context = {target: target, factor: factor}
            .transformLogicalPixels(ref context)
            {
                let params = deref cast(*const #decltype(context), unwrap userData)
                value.r = Math.lerp(value.r, params.target.r, params.factor)
                value.g = Math.lerp(value.g, params.target.g, params.factor)
                value.b = Math.lerp(value.b, params.target.b, params.factor)
            }

            return
        }

        // Tables follow storage order: the first channel can be blue or red.
        var channel0Lut: [256] u8
        var channel1Lut: [256] u8
        var channel2Lut: [256] u8

        if .pixelFormat == .BGR8 or .pixelFormat == .BGRA8
        {
            for i in 256
            {
                channel0Lut[i] = cast(u8, Math.lerp(cast(f32, i), cast(f32, color.b), factor))
                channel1Lut[i] = cast(u8, Math.lerp(cast(f32, i), cast(f32, color.g), factor))
                channel2Lut[i] = cast(u8, Math.lerp(cast(f32, i), cast(f32, color.r), factor))
            }
        }
        else if .pixelFormat == .RGB8 or .pixelFormat == .RGBA8
        {
            for i in 256
            {
                channel0Lut[i] = cast(u8, Math.lerp(cast(f32, i), cast(f32, color.r), factor))
                channel1Lut[i] = cast(u8, Math.lerp(cast(f32, i), cast(f32, color.g), factor))
                channel2Lut[i] = cast(u8, Math.lerp(cast(f32, i), cast(f32, color.b), factor))
            }
        }

        .applyColorLuts(ref channel0Lut, ref channel1Lut, ref channel2Lut)
    }
}
