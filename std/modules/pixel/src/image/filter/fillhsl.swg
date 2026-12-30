#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Selects the HSL or RGB gradient written by [[Pixel.Image.fillHsl]].
    enum FillHslType
    {
        HueVert                 // Hue varies from top to bottom.
        HueHorz                 // Hue varies from left to right.
        SaturationVert          // Saturation varies from top to bottom at the supplied hue.
        SaturationHorz          // Saturation varies from left to right at the supplied hue.
        LightnessVert           // Lightness varies from top to bottom at the supplied hue and saturation.
        LightnessHorz           // Lightness varies from left to right at the supplied hue and saturation.
        HueSaturation           // Hue and saturation span the two image axes.
        HueLightness            // Hue and lightness span the two image axes.
        SaturationLightness     // Saturation and lightness span the two image axes.
        GreenBlue               // Green and blue span the two image axes; red comes from `color`.
        RedBlue                 // Red and blue span the two image axes; green comes from `color`.
        RedGreen                // Red and green span the two image axes; blue comes from `color`.
    }

    // Replaces the image with a color-selection gradient.
    //
    // `color` supplies channels held constant by the selected gradient. The operation
    // supports every packed image format. Existing alpha is replaced with full opacity.
    mtd fillHsl(fillType: FillHslType, color: Color = Color.fromArgb(Argb.White))
        where lends me
    {
        if not .pixelFormat.isPacked()
        {
            return
        }

        let hsl = color.toHsl()
        if not .hasStraightByteColors()
        {
            var context = {fillType: fillType, color: color, hsl: hsl}
            .transformLogicalPixels(ref context)
            {
                let params = deref cast(*const #decltype(context), unwrap userData)
                let fx     = x / cast(f32, image.width)
                let fy     = y / cast(f32, image.height)
                let down   = (image.height - y - 1) / cast(f32, image.height)
                var result: PixelValue
                switch #complete params.fillType
                {
                case .HueVert:
                    result = hslPixelValue(down, 1, 0.5)

                case .HueHorz:
                    result = hslPixelValue(fx, 1, 0.5)

                case .SaturationVert:
                    result = hslPixelValue(params.hsl.h, down, 0.5)

                case .SaturationHorz:
                    result = hslPixelValue(params.hsl.h, fx, 0.5)

                case .LightnessVert:
                    result = hslPixelValue(params.hsl.h, params.hsl.s, down)

                case .LightnessHorz:
                    result = hslPixelValue(params.hsl.h, params.hsl.s, fx)

                case .HueSaturation:
                    result = hslPixelValue(fx, fy, 0.5)

                case .HueLightness:
                    result = hslPixelValue(fx, 1, fy)

                case .SaturationLightness:
                    var lightness = 0.5 + (1 - fx) * 0.5
                    lightness = Math.lerp(0, lightness, fy)
                    result    = hslPixelValue(params.hsl.h, fx, lightness)

                case .GreenBlue:
                    result = PixelValue{params.color.r / 255.0, fx, 1 - fy, 1}

                case .RedBlue:
                    result = PixelValue{fx, params.color.g / 255.0, 1 - fy, 1}

                case .RedGreen:
                    result = PixelValue{fx, 1 - fy, params.color.b / 255.0, 1}
                }

                deref value = result
            }

            return
        }

        var fill = HslFill{fillType, color, hsl.h, hsl.s}
        if fillType == .HueHorz or fillType == .SaturationHorz or fillType == .LightnessHorz
        {
            // Every row is the same.
            let bytes = .pixels.toSlice()
            for x in .width
            {
                let pixel = bytes[cast(u64, x) * .bytesPerPixel to][until .bytesPerPixel]
                writeOpaquePixel(pixel, .pixelFormat, fill.colorAt(x, 0, .width, .height))
            }

            .repeatFirstRow()
            return
        }

        .transformPixels(ref fill)
        {
            let fill = cast(*const HslFill, unwrap userData)
            writeOpaquePixel(pix, layout.pixelFormat, fill.colorAt(x, y, layout.width, layout.height))
        }
    }
}

// The gradient that [[Pixel.Image.fillHsl]] draws, with the channels it holds constant.
private struct HslFill
{
    fillType:   Image.FillHslType
    color:      Color
    hue:        f32
    saturation: f32
}

private impl HslFill
{
    // Returns the color of a stored pixel. The rows are stored from the bottom, so the vertical
    // axis is zero there.
    #[Swag.Inline]
    mtd const colorAt(x, y, width, height: s32)->Color
    {
        let fx   = x / cast(f32, width)
        let fy   = y / cast(f32, height)
        let down = (height - y - 1) / cast(f32, height)
        switch #complete .fillType
        {
        case .HueVert:
            return Color.fromHsl(down, 1, 0.5)

        case .HueHorz:
            return Color.fromHsl(fx, 1, 0.5)

        case .SaturationVert:
            return Color.fromHsl(.hue, down, 0.5)

        case .SaturationHorz:
            return Color.fromHsl(.hue, fx, 0.5)

        case .LightnessVert:
            return Color.fromHsl(.hue, .saturation, down)

        case .LightnessHorz:
            return Color.fromHsl(.hue, .saturation, fx)

        case .HueSaturation:
            return Color.fromHsl(fx, fy, 0.5)

        case .HueLightness:
            return Color.fromHsl(fx, 1, fy)

        case .SaturationLightness:
            let lightest = 0.5 + (1 - fx) * 0.5
            return Color.fromHsl(.hue, fx, Math.lerp(0, lightest, fy))

        case .GreenBlue:
            return Color.fromRgbF32(.color.r / 255.0, fx, 1 - fy)

        case .RedBlue:
            return Color.fromRgbF32(fx, .color.g / 255.0, 1 - fy)

        case .RedGreen:
            return Color.fromRgbF32(fx, 1 - fy, .color.b / 255.0)
        }
    }
}

#[Swag.Inline]
private func writeOpaquePixel(pixel: [..] u8, format: PixelFormat, color: Color)
{
    let red = format == .RGB8 or format == .RGBA8 ? 0_u64 : 2
    pixel[red]     = color.r
    pixel[1]       = color.g
    pixel[2 - red] = color.b
    if format.hasAlpha()
    {
        pixel[3] = 255
    }
}
