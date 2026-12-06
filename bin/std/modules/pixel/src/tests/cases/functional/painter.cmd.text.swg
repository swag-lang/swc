#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// The shaped run retains this descriptor, so it needs addressable static storage. This test only reads it.
private var g_CapturedHeadingGlyph: GlyphDesc = {uv: Math.Rectangle{0, 0, 0.1640625, 0.1796875}, atlasIndex: 0, shiftX: -6, shiftY: 38, width: 42, height: 46}

private func richTextColor(font: *Font, colorIdx: s32)->u32
{
    var text: RichString = "A"
    text.compute()
    text.chunks[0].colorIdx = colorIdx

    var format: RichStringFormat
    format.font.regular = font
    format.palette[0]   = Color.fromRgb(28, 82, 146)

    var painter: Painter
    painter.begin()
    painter.drawRichString({0, 0, 80, 32}, ref text, format)
    painter.end()
    return painter.vertexBuffer[0].color
}

// Pin scaled quad emission independently of glyph generation. The captured 36-pixel heading's
// right edge moved by one f32 step under contraction.

#test
{
    var cache: FontCache
    let font = makeTextTestFont(ref cache, 36, .Msdf)
    var run  = Painter.shapeRun("H", font)
    run.glyphs[0].desc = ref g_CapturedHeadingGlyph
    var painter: Painter
    painter.begin()
    painter.drawShapedRun(0, 0, ref run, font, {})
    painter.end()

    Swag.require(painter.vertexBuffer.count == 6)
    Swag.require(cast #bit (u32, painter.vertexBuffer[0].pos.x) == 0xC0ACCCCC)
    Swag.require(cast #bit (u32, painter.vertexBuffer[1].pos.x) == 0x4201999A)
    Swag.require(cast #bit (u32, painter.vertexBuffer[5].pos.x) == 0x4201999A)
}

// Each shaped run records one triangle batch with the original vertex order.
#[Swag.TestTag("stress")]
#test
{
    var cache: FontCache
    let font = makeTextTestFont(ref cache, 36, .Msdf)
    var run  = Painter.shapeRun("H", font)
    run.glyphs[0].desc = ref g_CapturedHeadingGlyph
    let glyph = run.glyphs[0]
    for i in 1 until 512
    {
        discard i
        run.glyphs.add(glyph)
    }

    var painter: Painter
    painter.begin()
    for i in 0 until 64
    {
        discard i
        painter.drawShapedRun(0, 0, ref run, font, {})
    }

    painter.end()
    Swag.require(painter.vertexBuffer.count == 512 * 64 * 6)
    var drawCommands: u64
    var drawVertices: u64
    for command in painter.commandBuffer
    {
        if command.op is .DrawTriangles
        {
            drawCommands += 1
            Swag.require(command.drawTriangles.count == 512 * 6)
            Swag.require(command.drawTriangles.start == drawVertices)
            drawVertices += command.drawTriangles.count
        }
    }

    Swag.require(drawCommands == 64 and drawVertices == painter.vertexBuffer.count)
    Swag.require(cast #bit (u32, painter.vertexBuffer[0].pos.x) == 0xC0ACCCCC)
    Swag.require(cast #bit (u32, painter.vertexBuffer[1].pos.x) == 0x4201999A)
    Swag.require(painter.vertexBuffer[3].pos == painter.vertexBuffer[2].pos)
    Swag.require(painter.vertexBuffer[4].pos == painter.vertexBuffer[1].pos)
    Swag.require(painter.vertexBuffer[5].pos.x == painter.vertexBuffer[1].pos.x)
    Swag.require(painter.vertexBuffer[5].pos.y == painter.vertexBuffer[2].pos.y)
}

// A chunk's public palette index may be edited after it is produced; invalid values use slot zero.
#test
{
    var cache: FontCache
    let font     = makeTextTestFont(ref cache, 16, .Bitmap)
    let expected = richTextColor(font, 0)
    Swag.require(richTextColor(font, -1) == expected)
    Swag.require(richTextColor(font, 4) == expected)
}
