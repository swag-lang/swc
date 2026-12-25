#global public

using Core

impl Painter
{
    // Draws a text run using the ordered COLR version 0 layers and the selected CPAL palette.
    //
    // Glyph placement and fallback faces follow [[Pixel.Painter.drawString]]. `foreground`
    // paints unlayered glyphs and any layer that refers to the current text color. COLR
    // version 1 fonts can supply legacy version 0 layers. A glyph with invalid color data
    // or an unavailable palette uses its ordinary outline.
    mtd drawStringWithColorGlyphs(left, top: f32, text: string, font: *Font, foreground: Color, paletteIndex = 0_u16)
        where me keeps font
        where ends .commandBuffer
        where ends .vertexBuffer
        where ends any Face.glyph
    {
        if text.count == 0 or .layoutOnly
        {
            return
        }

        let info = Painter.computeTextDrawInfo(font, 1, .textTransformScale())
        Painter.shapeRunInto(ref .scratchShaped, text, info.drawFont)
        let glyphs = .scratchShaped.glyphs.toSlice()
        let ink    = Brush.createSolid(foreground)

        var drawRun: ShapedRun = {font: info.drawFont}
        var plainStart         = 0_u64
        var plainLeft          = left
        var x                  = left
        for glyph, index in glyphs
        {
            let step = Painter.advanceTextX(x, glyph.offsetX, glyph.advanceX, info)
            x = step.rightX
            if glyph.isTab
            {
                continue
            }

            let glyphFont = glyph.font orelse info.drawFont
            let layers    = catch glyphFont.cache.typeFace.face.getColorLayers(glyph.glyphIndex, paletteIndex) orelse {}
            if layers.isEmpty()
            {
                continue
            }

            if plainStart < index
            {
                drawRun.glyphs.clear()
                drawRun.glyphs.add(glyphs[plainStart until index])
                .drawShapedRun(plainLeft, top, ref drawRun, font, ink)
            }

            // Every layer shares the positioned base glyph's origin. Only the base glyph
            // contributes kerning and an advance to the following glyph.
            drawRun.glyphs.resize(1)
            for layer in layers
            {
                drawRun.glyphs[0] = {glyphIndex: layer.glyphIndex,
                                     desc: glyphFont.getGlyphDescByIndex(layer.glyphIndex),
                                     offsetY: glyph.offsetY, font: glyph.font}
                let brush = layer.hasColor ? Brush.createSolid(Color.fromArgb(layer.argb)) : ink
                .drawShapedRun(step.glyphX, top, ref drawRun, font, brush)
            }

            plainStart = index + 1
            plainLeft  = x
        }

        if plainStart == 0
        {
            .drawShapedRun(left, top, ref .scratchShaped, font, ink)
        }
        else if plainStart < glyphs.count
        {
            drawRun.glyphs.clear()
            drawRun.glyphs.add(glyphs[plainStart until glyphs.count])
            .drawShapedRun(plainLeft, top, ref drawRun, font, ink)
        }
    }
}
