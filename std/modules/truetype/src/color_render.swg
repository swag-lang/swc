#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

// Draws one color of an RGBA pixel over what it already holds, through a coverage mask.
func compositeColorGlyphPixel(dst: [..] u8, color: u32, coverage: u8)
{
    let sourceAlpha = ((color >> 24) * coverage + 127) / 255
    if not sourceAlpha
    {
        return
    }

    let destinationAlpha = cast(u32, dst[3])
    let uncovered        = 255 - sourceAlpha
    let outputAlpha      = sourceAlpha + (destinationAlpha * uncovered + 127) / 255
    for channel in 3_u32
    {
        let source      = (color >> (16 - channel * 8)) & 255
        let destination = (dst[channel] * destinationAlpha * uncovered + 127) / 255
        dst[channel] = cast(u8, (source * sourceAlpha + destination + outputAlpha / 2) / outputAlpha)
    }

    dst[3] = cast(u8, outputAlpha)
}

func renderColorGlyph(face: *Face, baseGlyph: u32, paletteIndex: u16, foregroundArgb: u32) fail
    where locks FontPart
    where ends face.familyName
    where ends face.glyph
    where ends face.raster
    where ends face.work
{
    let layers = try readColorGlyphLayers(face, baseGlyph, paletteIndex)
    if layers.isEmpty()
    {
        try fault(.GlyphFormat)
    }

    // First find the union of the positioned layer bitmaps. The existing rasterizer
    // owns one reusable grayscale buffer, so the second pass renders directly into
    // the separate color destination without retaining per-layer copies.
    var hasBounds = false
    var left      = 0
    var right     = 0
    var top       = 0
    var bottom    = 0
    for layer in layers
    {
        try loadGlyphInternal(face, layer.glyphIndex)
        try renderCurrentOutline(face)
        let bitmap = ref face.glyph.bitmap
        if not bitmap.width or not bitmap.rows
        {
            continue
        }

        let layerLeft   = face.glyph.bitmapLeft
        let layerRight  = layerLeft + cast(s32, bitmap.width)
        let layerTop    = face.glyph.bitmapTop
        let layerBottom = layerTop - cast(s32, bitmap.rows)
        if not hasBounds
        {
            left      = layerLeft
            right     = layerRight
            top       = layerTop
            bottom    = layerBottom
            hasBounds = true
        }
        else
        {
            left   = Math.min(left, layerLeft)
            right  = Math.max(right, layerRight)
            top    = Math.max(top, layerTop)
            bottom = Math.min(bottom, layerBottom)
        }
    }

    try loadGlyphInternal(face, baseGlyph)
    if not hasBounds
    {
        face.raster.colorPixels.clear()
        face.glyph.setBitmap(0, 0, 0, ref face.raster.colorPixels, .ColorRgba, 0, 0)
        return
    }

    // The row stride is a signed byte count.
    let width = cast(u32, right - left)
    let rows  = cast(u32, top - bottom)
    if width > cast(u32, Swag.S32.Max / 4)
    {
        try fault(.TooLarge)
    }

    let byteCount = cast(u64, width) * rows * 4

    // The layers are drawn by the face, so that the composite image is out of it meanwhile.
    var pixels: Array!{u8}
    swap(ref pixels, ref face.raster.colorPixels)
    defer #fail swap(ref pixels, ref face.raster.colorPixels)
    pixels.resize(byteCount)
    let output = pixels.toSlice()
    Slice.clear(output)

    for layer in layers
    {
        try loadGlyphInternal(face, layer.glyphIndex)
        try renderCurrentOutline(face)
        let bitmap = ref face.glyph.bitmap
        if not bitmap.width or not bitmap.rows
        {
            continue
        }

        let color   = layer.hasColor ? layer.argb : foregroundArgb
        let offsetX = cast(u32, face.glyph.bitmapLeft - left)
        let offsetY = cast(u32, top - face.glyph.bitmapTop)
        for row in bitmap.rows
        {
            let coverage = try bitmap.row(row)
            let dstRow   = (cast(u64, offsetY + row) * width + offsetX) * 4
            for column in bitmap.width
            {
                let pixel = dstRow + cast(u64, column) * 4
                compositeColorGlyphPixel(output[pixel until pixel + 4], color, coverage[column])
            }
        }
    }

    // Leave the base glyph's outline, index, and metrics active while publishing the
    // composite bitmap from its separate buffer.
    try loadGlyphInternal(face, baseGlyph)
    face.glyph.setBitmap(rows, width, cast(s32, width * 4), ref pixels, .ColorRgba, left, top)
    swap(ref pixels, ref face.raster.colorPixels)
}
