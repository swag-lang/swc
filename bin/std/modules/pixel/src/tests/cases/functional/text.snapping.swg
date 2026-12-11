#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Accumulated advances must use the same rounding with and without automatic FMA contraction.
// A one-ULP drift here can select another quarter-pixel glyph several characters later.
#test
{
    var info: TextDrawInfo
    info.scale = 0.8
    let first  = Painter.advanceTextX(8.099998474, 0, 9, info)
    let second = Painter.advanceTextX(first.rightX, 0, 9, info)
    Swag.require(first.glyphX == 8.099998474_f32)
    Swag.require(first.rightX == 15.299999237_f32)
    Swag.require(second.rightX == 22.5_f32)

    let offset = Painter.advanceTextX(-8.099998474, -9, -9, info)
    Swag.require(offset.glyphX == -15.299999237_f32)
    Swag.require(offset.rightX == -22.5_f32)
}

func assertSnappedGlyphPhase(left, origin: f32, phase: u32)
{
    var cache: FontCache
    let face      = expect TypeFace.load(getTestFixturePath("segoe-ui.ttf"))
    let font      = cache.createFont(face, 12, .Bitmap)
    let drawnFont = Font.resolveDrawFont(font, 15)

    var painter: Painter
    painter.setContentScale(1.25)
    painter.begin()
    painter.translateTransform(origin, 0)
    painter.drawString(left, 0, "4", font, Color.fromArgb(Argb.Black))
    painter.end()

    let expected = drawnFont.cache.getGlyphDescByIndex(drawnFont.glyphIndex('4'), phase)
    Swag.require(painter.vertexBuffer.count == 6)
    Swag.require(painter.vertexBuffer[0].uv == Math.Vector2{expected.uv.x, expected.uv.y})
}

// Adjacent representable positions straddle a quarter-pixel midpoint after translation and
// 125% scaling. Quantization must not move the lower position onto that midpoint first.
#test
{
    assertSnappedGlyphPhase(8.099998474, 67, 3)
    assertSnappedGlyphPhase(8.100001335, 67, 0)
    assertSnappedGlyphPhase(-8.099998474, -67, 1)
    assertSnappedGlyphPhase(-8.100001335, -67, 0)
}

// Measure the same quads the painter records under fractional translation and an affine draw.
#test
{
    var cache: FontCache
    let face       = expect TypeFace.load(getTestFixturePath("segoe-ui.ttf"))
    let placements = [Math.Transform2.createTranslation(67.125, -20.375), Math.Transform2{2, 0.25, -0.5, 1.5, 0, 0}]
    for mode in [FontRenderMode.Bitmap, .Msdf]
    {
        let font   = cache.createFont(face, 12, mode)
        var shaped = Painter.shapeRun("fg y", font)
        for placement in placements
        {
            var painter: Painter
            painter.setContentScale(1.25)
            painter.begin()
            let commands = painter.commandBuffer.count
            let measured = painter.measureShapedPaintBounds(8.099998474, 0.25, ref shaped, font, placement)
            Swag.require(painter.commandBuffer.count == commands and painter.vertexBuffer.isEmpty())
            painter.setTransform(placement)
            painter.drawShapedRun(8.099998474, 0.25, ref shaped, font, Brush.createSolid(Color.fromArgb(Argb.Black)))
            painter.end()

            Swag.require(not painter.vertexBuffer.isEmpty())
            var low  = painter.vertexBuffer[0].pos
            var high = low
            for vertex in painter.vertexBuffer
            {
                low  = Math.Vector2.min(low, vertex.pos)
                high = Math.Vector2.max(high, vertex.pos)
            }

            Swag.require(measured == Math.Rectangle{low.x, low.y, high.x - low.x, high.y - low.y})
        }
    }
}
