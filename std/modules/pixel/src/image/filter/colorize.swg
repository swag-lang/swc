#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Tints the image with a hue and saturation while keeping each pixel's lightness.
    //
    // `hue`, `saturation`, and `strength` are clamped to [0, 1]. `strength` blends from the
    // original pixel at zero to the fully colorized one at one. Alpha is unchanged.
    mtd colorize(hue, saturation: f32, strength = 1.0)
        where lends me
    {
        if not .pixelFormat.isPacked()
        {
            return
        }

        let clampedHue        = Math.clamp(hue, 0.0, 1.0)
        let clampedSaturation = Math.clamp(saturation, 0.0, 1.0)
        let clampedStrength   = Math.clamp(strength, 0.0, 1.0)
        if not .hasStraightByteColors()
        {
            var context = {hue: clampedHue, saturation: clampedSaturation, strength: clampedStrength}
            .transformLogicalPixels(ref context)
            {
                let params    = deref cast(*const #decltype(context), unwrap userData)
                let lightness = (Math.min(value.r, value.g, value.b) + Math.max(value.r, value.g, value.b)) * 0.5
                let colorized = hslPixelValue(params.hue, params.saturation, lightness)
                value.r = Math.lerp(value.r, colorized.r, params.strength)
                value.g = Math.lerp(value.g, colorized.g, params.strength)
                value.b = Math.lerp(value.b, colorized.b, params.strength)
            }

            return
        }

        if clampedStrength == 1
        {
            var table: struct { colors: [256, 3] u8 }
            let blueFirst = .pixelFormat == .BGR8 or .pixelFormat == .BGRA8
            for i in 256
            {
                let color = Color.fromHsl(clampedHue, clampedSaturation, i / 255.0)
                table.colors[i, 0] = blueFirst ? color.b : color.r
                table.colors[i, 1] = color.g
                table.colors[i, 2] = blueFirst ? color.r : color.b
            }

            .transformPixels(ref table)
            {
                let table     = cast(*const #decltype(table), unwrap userData)
                let lowest    = Math.min(pix[0], pix[1], pix[2])
                let highest   = Math.max(pix[0], pix[1], pix[2])
                let lightness = cast(u8, ((cast(s32, highest) + cast(s32, lowest)) / 2))
                pix[0] = table.colors[lightness, 0]
                pix[1] = table.colors[lightness, 1]
                pix[2] = table.colors[lightness, 2]
            }

            return
        }

        // Precompute each lightness in the image's stored channel order.
        var colorByLightness: [256, 3] f32

        if .pixelFormat == .BGR8 or .pixelFormat == .BGRA8
        {
            for i in 256
            {
                let color = Color.fromHsl(clampedHue, clampedSaturation, i / 255.0)
                colorByLightness[i, 0] = cast(f32, color.b)
                colorByLightness[i, 1] = cast(f32, color.g)
                colorByLightness[i, 2] = cast(f32, color.r)
            }
        }
        else if .pixelFormat == .RGB8 or .pixelFormat == .RGBA8
        {
            for i in 256
            {
                let color = Color.fromHsl(clampedHue, clampedSaturation, i / 255.0)
                colorByLightness[i, 0] = cast(f32, color.r)
                colorByLightness[i, 1] = cast(f32, color.g)
                colorByLightness[i, 2] = cast(f32, color.b)
            }
        }

        var context = {colors: colorByLightness, strength: clampedStrength}
        .transformPixels(ref context)
        {
            let params    = cast(*#decltype(context), unwrap userData)
            let lowest    = Math.min(pix[0], pix[1], pix[2])
            let highest   = Math.max(pix[0], pix[1], pix[2])
            let lightness = cast(u8, ((cast(s32, highest) + cast(s32, lowest)) / 2))

            pix[0] = cast(u8, Math.lerp(cast(f32, pix[0]), params.colors[lightness, 0], params.strength))
            pix[1] = cast(u8, Math.lerp(cast(f32, pix[1]), params.colors[lightness, 1], params.strength))
            pix[2] = cast(u8, Math.lerp(cast(f32, pix[2]), params.colors[lightness, 2], params.strength))
        }
    }
}
