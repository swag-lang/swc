#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows
#global private

using Swag

// Deferred measurement must leave the rune eligible for an exact system lookup.
#[Swag.TestTag("integration.fonts")]
#test
{
    FontFamily.setSystemFontAccess(true)
    defer FontFamily.setSystemFontAccess(false)

    var cache: FontCache
    let font     = cache.createFont(expect fallbackTestFace(false), 19, .Bitmap)
    let estimate = Painter.shapeRun("\u2192", font, searchSystemFallback: false)
    Swag.require(estimate.glyphs[0].glyphIndex == 0 and font.fallbackFonts.isEmpty())

    let resolved = Painter.shapeRun("\u2192", font)
    Swag.require(resolved.glyphs[0].glyphIndex != 0 and resolved.glyphs[0].font != font)
    let cached = Painter.shapeRun("\u2192", font, searchSystemFallback: false)
    Swag.require(cached.glyphs[0].font == resolved.glyphs[0].font)
}
