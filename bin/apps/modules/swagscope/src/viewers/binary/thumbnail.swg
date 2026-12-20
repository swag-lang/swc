#global internal
#global namespace Viewers.Binary

using Core, Gui, Pixel

// Shows the opening entries from the same structured report as the binary reader.
func renderThumbnail(path: string, side: u32, colors: *const ThemeColors)->Image fail
{
    if not side or Swag.isCancelled() or (try File.info(path)).size > 4 * 1024 * 1024
    {
        return {}
    }

    var doc: Document
    if not doc.open(path)
    {
        return {}
    }

    const Width  = 480
    const Height = 360
    const Pitch  = 25.0
    var canvas   = try ImageCanvas.create(Width, Height)
    canvas.clear(colors.view_Bk)
    let painter = ref canvas.painter
    let face    = try embeddedTypeFace(true, .Regular)
    let font    = painter.renderer().fontCache().createFont(face, 14, .Bitmap)
    let labels  = texts()
    painter.fillRect({0, 0, Width, Pitch}, colors.edit_Bk)
    painter.drawString(12, 4, labels.ui_ColField, font, colors.text)
    painter.drawString(290, 4, labels.ui_ColValue, font, colors.text)
    for ref row, index in doc.report.rows.toSlice()[until Math.min(doc.report.rows.count, 13)]
    {
        let y = cast(f32, index + 1) * Pitch
        if index % 2 == 0
        {
            painter.fillRect({0, y, Width, Pitch}, colors.edit_Bk)
        }

        let left = 12 + cast(f32, Math.min(row.level, 8)) * 12
        painter.setClippingRect(left, y, 276 - left, Pitch)
        painter.drawString(left, y + 4, row.label, font, colors.text)
        painter.setClippingRect(290, y, Width - 298, Pitch)
        painter.drawString(290, y + 4, row.value, font, colors.softText)
        painter.resetClippingRect()
    }

    return try finishReaderThumbnail(ref canvas, side)
}
