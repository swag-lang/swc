#global #[Swag.StrictSafety]

using Core

internal struct ColorizePalette
{
    colors: [256, 3] u8
}

internal func makeColorizePalette(hue, saturation: f32, blueFirst: bool)->ColorizePalette
{
    var result: #returntype
    for lightness in 256
    {
        let color = Color.fromHsl(hue, saturation, lightness / 255.0)
        result.colors[lightness, 0] = blueFirst ? color.b : color.r
        result.colors[lightness, 1] = color.g
        result.colors[lightness, 2] = blueFirst ? color.r : color.b
    }
    return result
}

#[Swag.Inline]
internal func colorizeByteLightness(first, green, third: u32)->u32
{
    return (Math.min(first, green, third) + Math.max(first, green, third)) / 2
}

#[Swag.Inline]
internal func colorizeBlendByte(sample, target: u8, strength: f32)->u8
{
    return cast(u8, Math.lerp(cast(f32, sample), cast(f32, target), strength))
}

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

        let blueFirst = .pixelFormat == .BGR8 or .pixelFormat == .BGRA8
        var palette = makeColorizePalette(clampedHue, clampedSaturation, blueFirst)
        if clampedStrength == 1
        {
            .transformPixels(ref palette)
            {
                let table = cast(*const ColorizePalette, unwrap userData)
                let lightness = colorizeByteLightness(cast(u32, pix[0]), cast(u32, pix[1]), cast(u32, pix[2]))
                pix[0] = table.colors[lightness, 0]
                pix[1] = table.colors[lightness, 1]
                pix[2] = table.colors[lightness, 2]
            }

            return
        }

        var context = {palette: palette, strength: clampedStrength}
        .transformPixels(ref context)
        {
            let params = cast(*const #decltype(context), unwrap userData)
            let lightness = colorizeByteLightness(cast(u32, pix[0]), cast(u32, pix[1]), cast(u32, pix[2]))
            pix[0] = colorizeBlendByte(pix[0], params.palette.colors[lightness, 0], params.strength)
            pix[1] = colorizeBlendByte(pix[1], params.palette.colors[lightness, 1], params.strength)
            pix[2] = colorizeBlendByte(pix[2], params.palette.colors[lightness, 2], params.strength)
        }
    }
}
