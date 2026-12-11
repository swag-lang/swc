#global if #command == Swag.CompilerCommand.Test
#global private

using Core

func renderBungeeSpecimen(font: *Font, palette = 0_u16, colorGlyphs = true)->Image
{
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Argb.White)
    if colorGlyphs
    {
        painter.drawStringWithColorGlyphs(5.25, 4, "Ag3", font, Argb.Black, palette)
    }
    else
    {
        painter.drawString(5.25, 4, "Ag3", font, Argb.Black)
    }

    painter.end()
    return renderCpu(160, 88, ref painter)
}

// Reuse TrueType's licensed Bungee fixture. The three base glyphs each have two ordered layers.
#test
{
    let path = Path.combine(testSourceRoot(), "../../../truetype/src/tests/fixtures/ttf/bungee-color-regular.ttf")
    let face = expect TypeFace.load(path)
    var cache: FontCache
    for mode in [FontRenderMode.Bitmap, .Msdf]
    {
        let font     = cache.createFont(face, 64, mode)
        let image    = renderBungeeSpecimen(font)
        let original = renderBungeeSpecimen(font, colorGlyphs: false)
        let red      = Color.fromArgb(0xFFC90900)
        for glyph in 3
        {
            // Inside the opaque A, g, and 3 the thin peach highlights mix with the red fill.
            let left = 13 + 44 * cast(s32, glyph)
            var fills, highlights: u64
            for y in image.height
            {
                for x in left until left + 30
                {
                    let color = image.pixelColor(x, y)
                    if color == red
                    {
                        fills += 1
                    }
                    else if original.pixelColor(x, y) == Argb.Black and color.g > red.g and color.b > red.b
                    {
                        highlights += 1
                    }
                }
            }

            Swag.require(fills > 20 and highlights > 20)
        }

        // An unavailable palette leaves the monochrome run, including its positioning, intact.
        let fallback = renderBungeeSpecimen(font, palette: 1)
        Swag.require(Memory.compare(original.pixels.storage(), fallback.pixels.storage(), original.byteCount) == 0)
    }
}
