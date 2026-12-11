#global internal
#global namespace Viewers.Xlsx

using Core, Pixel

const ThumbnailColumns      = 5_u32
const ThumbnailRows         = 6_u32
const ThumbnailPackageLimit = 16 * 1024 * 1024_u64
const ThumbnailXmlLimit     = 1024 * 1024_u64
const ThumbnailLabelRunes   = 80_u32

// Keep worksheet labels on one line and bound the work handed to the font renderer.
func thumbnailLabel(source: string)->String
{
    var result: String
    var offset = 0_u64
    for ThumbnailLabelRunes
    {
        if offset == source.count
        {
            break
        }

        let {c, eat} = Utf8.decodeRune(cast([..] const u8, source[offset to]))
        if not eat
        {
            break
        }

        result += c >= 32 and c != 127 ? c : ' '_rune
        offset += eat
    }

    result.trim()
    return result
}

// Renders the workbook's reading cells as a small grid on a worker-owned canvas.
func renderThumbnail(sheet: *const Sheet, maxSide: u32)->Image fail
{
    if not maxSide or not sheet.name.count or Swag.isCancelled()
    {
        return {}
    }

    let columns   = Math.min(sheet.columns.count, cast(u64, ThumbnailColumns))
    let rows      = Math.min(sheet.rowCount, ThumbnailRows)
    var hasValues = false
    for ref row in sheet.rows where not row.hidden
    {
        for cell in row.cells where cell.column < columns and not sheet.columns[cell.column].hidden
        {
            if cell.text.count
            {
                hasValues = true
                break
            }
        }
    }

    if not hasValues
    {
        return {}
    }

    const Width     = 256
    const Height    = 176
    const Left      = 8.0
    const Top       = 34.0
    const RowHeight = 22.0
    let columnWidth = (Width - 2 * Left) / cast(f32, columns)
    var canvas      = try ImageCanvas.create(Width, Height)
    canvas.clear(Color.fromRgb(248, 249, 250))
    let painter = ref canvas.painter
    let face    = try Gui.embeddedTypeFace(false, .Regular)
    let fonts   = painter.renderer().fontCache()
    let label   = fonts.createFont(face, 12, .Bitmap, true)
    let font    = fonts.createFont(face, 11, .Bitmap)
    let ink     = Color.fromRgb(45, 52, 59)
    let grid    = Color.fromRgb(224, 227, 230)
    painter.setClippingRect(Left, 8, Width - 2 * Left, 22)
    painter.drawString(Left + 3, 10, thumbnailLabel(sheet.name), label, ink)
    painter.resetClippingRect()
    painter.fillRect({Left, Top, Width - 2 * Left, RowHeight * cast(f32, rows)}, Color.fromRgb(255, 255, 255))
    for rowIndex in rows
    {
        let y = Top + cast(f32, rowIndex) * RowHeight
        painter.fillRect({Left, y, Width - 2 * Left, 1}, grid)
        let stored = sheet.findRow(cast(u32, rowIndex))
        if stored >= sheet.rows.count or
           sheet.rows[stored].index != rowIndex or
           sheet.rows[stored].hidden
        {
            continue
        }

        for cell in sheet.rows[stored].cells where cell.column < columns and not sheet.columns[cell.column].hidden and cell.text.count
        {
            let x = Left + cast(f32, cell.column) * columnWidth
            painter.setClippingRect(x + 2, y + 1, columnWidth - 4, RowHeight - 2)
            painter.drawString(x + 3, y + 4, cell.text, font, ink)
            painter.resetClippingRect()
        }
    }

    for column in 0 to columns
    {
        painter.fillRect({Left + cast(f32, column) * columnWidth, Top, 1, RowHeight * cast(f32, rows)}, grid)
    }

    painter.fillRect({Left, Top + RowHeight * cast(f32, rows), Width - 2 * Left + 1, 1}, grid)
    var image = try canvas.toImage()
    if maxSide < Width
    {
        image.resize(cast(s32, maxSide), Math.max(1, cast(s32, maxSide) * Height / Width), .Bilinear)
    }

    return Swag.isCancelled() ? Image{} : #move image
}
