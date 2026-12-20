#global internal
#global namespace Viewers.Hex

using Core, Gui, Pixel

// A small opening viewport of the hex grid, including its offset and character lanes.
func renderThumbnail(path: string, side: u32, colors: *const ThemeColors)->Image fail
{
    const Rows = 15
    const BytesPerRow = 16_u64
    var doc: Document
    if not side or not doc.open(path)
    {
        return {}
    }

    let data = doc.read(0, Math.min(doc.fileSize, Rows * BytesPerRow))
    if data.isEmpty()
    {
        return {}
    }

    var canvas   = try ImageCanvas.create(720, 540)
    canvas.clear(colors.view_Bk)
    let painter  = ref canvas.painter
    let face     = try embeddedTypeFace(true, .Regular)
    let font     = painter.renderer().fontCache().createFont(face, 16, .Bitmap)
    let advance  = Painter.measureStringSnapped("0", font)
    let cell     = 2 * advance + CellGap * 0.6
    let hexLeft  = ViewInset + advance * 8 + OffsetGap / 2
    let textLeft = hexLeft + cell * BytesPerRow + GroupGap + TextGap / 2
    let pitch    = font.height + RowAir
    let faint    = Color.lerp(colors.view_Bk, colors.label_Text, 0.34)
    for row in (data.count + BytesPerRow - 1) / BytesPerRow
    {
        let base = row * BytesPerRow
        let y    = TopAir + cast(f32, row) * pitch
        painter.drawString(ViewInset, y, formatDigits(base, 8), font, colors.faintText)
        let count = Math.min(BytesPerRow, data.count - base)
        for column in count
        {
            let value = data[base + column]
            let x = hexLeft + cast(f32, column) * cell + (column >= DefaultGroupSize ? GroupGap : 0)
            painter.drawString(x, y, formatDigits(value, 2), font, value ? colors.text : faint)
            let printable = isPrintable(value)
            var glyph: String
            glyph += printable ? cast(rune, value) : '·'_rune
            painter.drawString(textLeft + cast(f32, column) * advance, y, glyph, font,
                               printable ? colors.softText : colors.faintText)
        }
    }

    return try finishReaderThumbnail(ref canvas, side)
}
