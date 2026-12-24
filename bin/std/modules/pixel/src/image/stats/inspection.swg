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
        var context = {source: me, target: ref result, inspection: inspection}
        parallel for |ref context| rowIndex in cast(u64, .height)
        {
            let source = context.source
            let target = context.target
            var input  = source.pixels.storage() + rowIndex * cast(u64, source.rowStride)
            var output = target.pixels.storage() + rowIndex * cast(u64, target.rowStride)
            for source.width
            {
                var value = readLogicalPixelValue(input, source.pixelFormat, source.alphaMode)
                if source.pixelFormat.isFloat()
                {
                    // An undefined sample is shown as black, as the renderer shows it.
                    value = {definedSample(value.r), definedSample(value.g), definedSample(value.b), definedSample(value.a)}
                }

                let color = context.inspection.render(value, source.colorEncoding == .Linear)
                output[0] = color.r
                output[1] = color.g
                output[2] = color.b
                output[3] = color.a
                input     += source.bytesPerPixel
                output    += 4
            }
        }

        return result
    }
}
