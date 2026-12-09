#global #[Swag.Proven(.BoundCheck)]
using Core

public impl Image
{
    // Selects the HSL or RGB gradient written by [[Pixel.Image.fillHsl]].
    enum FillHslType
    {
        HueVert                 // Hue varies from top to bottom.
        HueHorz                 // Hue varies from left to right.
        SaturationVert          // Saturation varies vertically at the supplied hue.
        SaturationHorz          // Saturation varies horizontally at the supplied hue.
        LightnessVert           // Lightness varies vertically at the supplied hue and saturation.
        LightnessHorz           // Lightness varies horizontally at the supplied hue and saturation.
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
                var result: PixelValue
                switch #complete params.fillType
                {
                case .HueVert:
                    let hue = (image.height - y - 1) / cast(f32, image.height)
                    result = hslPixelValue(hue, 1, 0.5)

                case .HueHorz:
                    result = hslPixelValue(fx, 1, 0.5)

                case .SaturationVert:
                    result = hslPixelValue(params.hsl.h, fy, 0.5)

                case .SaturationHorz:
                    result = hslPixelValue(params.hsl.h, fx, 0.5)

                case .LightnessVert:
                    result = hslPixelValue(params.hsl.h, 1, fy)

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

        var swapRB = .pixelFormat == .RGB8 or .pixelFormat == .RGBA8

        switch #complete fillType
        {
        case .HueVert:
            .visitPixels(ref swapRB)
            {
                let swapRB  = deref cast(*const bool, unwrap userData)
                let factor0 = (image.height - y - 1) / cast(f32, image.height)
                let col     = Color.fromHsl(factor0, 1, 0.5)
                if swapRB
                {
                    pix[0] = col.r
                    pix[1] = col.g
                    pix[2] = col.b
                }
                else
                {
                    pix[0] = col.b
                    pix[1] = col.g
                    pix[2] = col.r
                }

                if image.pixelFormat.hasAlpha()
                {
                    pix[3] = 255
                }
            }

        case .HueHorz:
            var pix = .pixels.storage()
            for x in .width
            {
                let factor0 = x / cast(f32, .width)
                let col     = Color.fromHsl(factor0, 1, 0.5)
                if swapRB
                {
                    pix[0] = col.r
                    pix[1] = col.g
                    pix[2] = col.b
                }
                else
                {
                    pix[0] = col.b
                    pix[1] = col.g
                    pix[2] = col.r
                }

                if .pixelFormat.hasAlpha()
                {
                    pix[3] = 255
                }

                pix += .bytesPerPixel
            }

            .visitPixels(stride: .width)
            {
                Memory.copy(pix, cast([*] u8, image.pixels.storage()), cast(u64, image.width) * image.bytesPerPixel)
            }

        case .SaturationVert:
            var pms = {hsl: hsl, swapRB: swapRB}
            .visitPixels(ref pms)
            {
                let params  = deref cast(*const #decltype(pms), unwrap userData)
                let swapRB  = params.swapRB
                let factor0 = y / cast(f32, image.height)
                let col     = Color.fromHsl(params.hsl.h, factor0, 0.5)
                if swapRB
                {
                    pix[0] = col.r
                    pix[1] = col.g
                    pix[2] = col.b
                }
                else
                {
                    pix[0] = col.b
                    pix[1] = col.g
                    pix[2] = col.r
                }

                if image.pixelFormat.hasAlpha()
                {
                    pix[3] = 255
                }
            }

        case .SaturationHorz:
            var pix = .pixels.storage()
            for x in .width
            {
                let factor0 = x / cast(f32, .width)
                let col     = Color.fromHsl(hsl.h, factor0, 0.5)
                if swapRB
                {
                    pix[0] = col.r
                    pix[1] = col.g
                    pix[2] = col.b
                }
                else
                {
                    pix[0] = col.b
                    pix[1] = col.g
                    pix[2] = col.r
                }

                if .pixelFormat.hasAlpha()
                {
                    pix[3] = 255
                }

                pix += .bytesPerPixel
            }

            .visitPixels(stride: .width)
            {
                Memory.copy(pix, cast([*] u8, image.pixels.storage()), cast(u64, image.width) * image.bytesPerPixel)
            }

        case .LightnessVert:
            var pms = {hsl: hsl, swapRB: swapRB}
            .visitPixels(ref pms)
            {
                let params  = deref cast(*const #decltype(pms), unwrap userData)
                let swapRB  = params.swapRB
                let factor0 = y / cast(f32, image.height)
                let col     = Color.fromHsl(params.hsl.h, 1, factor0)
                if swapRB
                {
                    pix[0] = col.r
                    pix[1] = col.g
                    pix[2] = col.b
                }
                else
                {
                    pix[0] = col.b
                    pix[1] = col.g
                    pix[2] = col.r
                }

                if image.pixelFormat.hasAlpha()
                {
                    pix[3] = 255
                }
            }

        case .LightnessHorz:
            var pix = .pixels.storage()
            for x in .width
            {
                let factor0 = x / cast(f32, .width)
                let col     = Color.fromHsl(hsl.h, hsl.s, factor0)
                if swapRB
                {
                    pix[0] = col.r
                    pix[1] = col.g
                    pix[2] = col.b
                }
                else
                {
                    pix[0] = col.b
                    pix[1] = col.g
                    pix[2] = col.r
                }

                if .pixelFormat.hasAlpha()
                {
                    pix[3] = 255
                }

                pix += .bytesPerPixel
            }

            .visitPixels(stride: .width)
            {
                Memory.copy(pix, cast([*] u8, image.pixels.storage()), cast(u64, image.width) * image.bytesPerPixel)
            }

        case .HueSaturation:
            var pms = {hsl: hsl, swapRB: swapRB}
            .visitPixels(ref pms)
            {
                let params  = deref cast(*const #decltype(pms), unwrap userData)
                let factor0 = x / cast(f32, image.width)
                let factor1 = y / cast(f32, image.height)
                let col     = Color.fromHsl(factor0, factor1, 0.5)
                if params.swapRB
                {
                    pix[0] = col.r
                    pix[1] = col.g
                    pix[2] = col.b
                }
                else
                {
                    pix[0] = col.b
                    pix[1] = col.g
                    pix[2] = col.r
                }

                if image.pixelFormat.hasAlpha()
                {
                    pix[3] = 255
                }
            }

        case .HueLightness:
            var pms = {hsl: hsl, swapRB: swapRB}
            .visitPixels(ref pms)
            {
                let params  = deref cast(*const #decltype(pms), unwrap userData)
                let factor0 = x / cast(f32, image.width)
                let factor1 = y / cast(f32, image.height)
                let col     = Color.fromHsl(factor0, 1, factor1)
                if params.swapRB
                {
                    pix[0] = col.r
                    pix[1] = col.g
                    pix[2] = col.b
                }
                else
                {
                    pix[0] = col.b
                    pix[1] = col.g
                    pix[2] = col.r
                }

                if image.pixelFormat.hasAlpha()
                {
                    pix[3] = 255
                }
            }

        case .SaturationLightness:
            var pms = {hsl: hsl, swapRB: swapRB}
            .visitPixels(ref pms)
            {
                let params  = deref cast(*const #decltype(pms), unwrap userData)
                let factor0 = x / cast(f32, image.width)
                let factor1 = y / cast(f32, image.height)
                var l       = 0.5 + ((1 - factor0) * 0.5)
                l = Math.lerp(0, l, factor1)
                let col = Color.fromHsl(params.hsl.h, factor0, l)
                if params.swapRB
                {
                    pix[0] = col.r
                    pix[1] = col.g
                    pix[2] = col.b
                }
                else
                {
                    pix[0] = col.b
                    pix[1] = col.g
                    pix[2] = col.r
                }

                if image.pixelFormat.hasAlpha()
                {
                    pix[3] = 255
                }
            }

        case .GreenBlue:
            var pms = {fixedRed: color.r / 255.0, swapRB: swapRB}
            .visitPixels(ref pms)
            {
                let params  = deref cast(*const #decltype(pms), unwrap userData)
                let factor0 = x / cast(f32, image.width)
                let factor1 = 1 - (y / cast(f32, image.height))
                let col     = Color.fromRgbF32(params.fixedRed, factor0, factor1)
                if params.swapRB
                {
                    pix[0] = col.r
                    pix[1] = col.g
                    pix[2] = col.b
                }
                else
                {
                    pix[0] = col.b
                    pix[1] = col.g
                    pix[2] = col.r
                }

                if image.pixelFormat.hasAlpha()
                {
                    pix[3] = 255
                }
            }

        case .RedBlue:
            var pms = {fixedGreen: color.g / 255.0, swapRB: swapRB}
            .visitPixels(ref pms)
            {
                let params  = deref cast(*const #decltype(pms), unwrap userData)
                let factor0 = x / cast(f32, image.width)
                let factor1 = 1 - (y / cast(f32, image.height))
                let col     = Color.fromRgbF32(factor0, params.fixedGreen, factor1)
                if params.swapRB
                {
                    pix[0] = col.r
                    pix[1] = col.g
                    pix[2] = col.b
                }
                else
                {
                    pix[0] = col.b
                    pix[1] = col.g
                    pix[2] = col.r
                }

                if image.pixelFormat.hasAlpha()
                {
                    pix[3] = 255
                }
            }

        case .RedGreen:
            var pms = {fixedBlue: color.b / 255.0, swapRB: swapRB}
            .visitPixels(ref pms)
            {
                let params  = deref cast(*const #decltype(pms), unwrap userData)
                let factor0 = x / cast(f32, image.width)
                let factor1 = 1 - (y / cast(f32, image.height))
                let col     = Color.fromRgbF32(factor0, factor1, params.fixedBlue)
                if params.swapRB
                {
                    pix[0] = col.r
                    pix[1] = col.g
                    pix[2] = col.b
                }
                else
                {
                    pix[0] = col.b
                    pix[1] = col.g
                    pix[2] = col.r
                }

                if image.pixelFormat.hasAlpha()
                {
                    pix[3] = 255
                }
            }
        }
    }
}
