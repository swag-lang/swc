#global #[Swag.StrictSafety]
#global private

using Swag, Core

// The font states the top of the underline. The line hangs from there, and follows the zoom of the text.
#test
{
    var cache: FontCache
    let face = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    let font = cache.createFont(face, 48, .Bitmap)
    for zoom in [1.0_f32, 2.0]
    {
        var painter: Painter
        painter.begin()
        painter.drawString(10, 100, "AB", font, Color.fromArgb(Argb.Black), .Underline, zoom)
        painter.end()

        // The decoration is recorded before the glyphs.
        var top    = Swag.F32.Max
        var bottom = -Swag.F32.Max
        for vertex in painter.vertexBuffer.toSlice()[until 6]
        {
            top    = Math.min(top, vertex.pos.y)
            bottom = Math.max(bottom, vertex.pos.y)
        }

        let thickness = Math.floor(font.underlineSize * zoom)
        Swag.require(thickness >= 2)
        Swag.require(Math.isEqualEpsilon(bottom - top, thickness, 0.01))
        Swag.require(Math.isEqualEpsilon(top - 100, (font.ascent - font.underlinePos) * zoom, 0.8))
    }
}
