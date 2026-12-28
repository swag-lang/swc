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

        let tables = fadeColorTables(color, factor, .pixelFormat == .BGR8 or .pixelFormat == .BGRA8)
        .applyColorLuts(ref tables[0], ref tables[1], ref tables[2])
    }
}

internal func fadeColorTables(color: Color, factor: f32, blueFirst: bool)->[3] [256] u8
{
    let targets = blueFirst ? [color.b, color.g, color.r] : [color.r, color.g, color.b]
    var tables: #returntype
    for channel in 3
    {
        let component = cast(f32, targets[channel])
        for i in tables[channel].count
        {
            tables[channel][i] = cast(u8, Math.lerp(cast(f32, i), component, factor))
        }
    }
    return tables
}
