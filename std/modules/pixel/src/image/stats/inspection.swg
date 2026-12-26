#global #[Swag.StrictSafety]
#global public

using Core

// Chooses what an inspected picture shows of its samples.
enum ImageRendition
{
    Composite     // Stored colors with their alpha.
    Opaque        // Stored colors without their alpha, which reveals the colors hidden under it.
    Red           // Red samples, in shades of gray.
    Green         // Green samples, in shades of gray.
    Blue          // Blue samples, in shades of gray.
    Alpha         // Alpha samples, in shades of gray: black is transparent and white is opaque.
    Luminance     // Rec. 709 weighting of the stored colors, in shades of gray.
}

// Describes how [[Pixel.Image.inspected]] renders a picture for inspection.
struct ImageInspection
{
    public
    {
        rendition:      ImageRendition         // Samples to show.
        markClipping:   bool     // Whether clipped pixels take the two colors below.
        thresholds:     ClippingThresholds     // Samples considered clipped.
        shadowColor:    Color = Argb.Blue      // Color of a pixel clipped to black.
        highlightColor: Color = Argb.Red       // Color of a pixel clipped to white.
    }
}

impl ImageInspection
{
    // Reports whether the inspection changes nothing of the picture.
    mtd const isNeutral()->bool => .rendition == .Composite and not .markClipping
}

#[Swag.Inline]
private func definedSample(value: f32)->f32 => Math.isNaN(value) ? 0 : value

private impl ImageInspection
{
    #[Swag.Inline]
    mtd const render(value: PixelValue, linear: bool)->Color
    {
        // Light is encoded for display once the stored samples have been judged.
        var shown: f32
        switch .rendition
        {
        case .Red:
            shown = value.r

        case .Green:
            shown = value.g

        case .Blue:
            shown = value.b

        case .Alpha:
            shown = value.a

        case .Luminance:
            shown = pixelLuminance(value)

        default:
            if .markClipping
            {
                if .thresholds.isHighlightColor(value)
                {
                    return .highlightColor
                }

                if .thresholds.isShadowColor(value)
                {
                    return .shadowColor
                }
            }

            let color = linear ? encodeLight(value, .RGBA8) : value
            return Color{r: normalizedToU8(color.r),
                         g: normalizedToU8(color.g),
                         b: normalizedToU8(color.b),
                         a: .rendition == .Opaque ? 255_u8 : normalizedToU8(value.a)}
        }

        // Alpha carries coverage rather than light, so its ends are not clipped detail.
        if .markClipping and .rendition != .Alpha
        {
            if .thresholds.isHighlight(shown)
            {
                return .highlightColor
            }

            if .thresholds.isShadow(shown)
            {
                return .shadowColor
            }
        }

        let level = linear and .rendition != .Alpha ? linearToSrgbByte(shown) : normalizedToU8(shown)
        return Color{r: level, g: level, b: level, a: 255}
    }
}

impl Image
{
    // Returns the picture as `inspection` renders it, in [[Pixel.PixelFormat.RGBA8]].
    //
    // Clipping is decided from the stored samples before they are reduced to eight bits. A color
    // rendition marks a pixel as [[Pixel.ClippingThresholds]] states, a channel or luminance
    // rendition from the samples it shows, and an alpha rendition marks nothing. Linear light is
    // then clipped at one and encoded as sRGB. The image itself is unchanged. Returns an invalid
    // image when this one is.
    mtd const inspected(inspection: ImageInspection)->Image
    {
        var result: #returntype
        if not .isValid()
        {
            return result
        }

        result = Image.create(.width, .height, .RGBA8)
        result.setColorEncoding(.colorEncoding == .Linear ? .Srgb : .colorEncoding)
        let source: *const Image = me
        let rows = result.storedRows()
        parallel for |source, rows, const inspection| rowIndex in rows.count()
        {
            let size   = cast(u64, source.bytesPerPixel)
            let input  = source.pixels.toSlice()[rowIndex * cast(u64, source.rowStride) to][until source.rowStride]
            let output = rows[rowIndex]
            for column in cast(u64, source.width)
            {
                var value = readLogicalPixelValue(input[column * size to][until size], source.pixelFormat, source.alphaMode)
                if source.pixelFormat.isFloat()
                {
                    // An undefined sample is shown as black, as the renderer shows it.
                    value = {definedSample(value.r), definedSample(value.g), definedSample(value.b), definedSample(value.a)}
                }

                let color = inspection.render(value, source.colorEncoding == .Linear)
                output[column * 4]     = color.r
                output[column * 4 + 1] = color.g
                output[column * 4 + 2] = color.b
                output[column * 4 + 3] = color.a
            }
        }

        return result
    }
}
