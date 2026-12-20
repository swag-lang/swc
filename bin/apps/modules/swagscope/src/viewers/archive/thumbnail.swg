#global internal
#global namespace Viewers.Archive

using Core, Gui, Pixel

func renderThumbnail(path: string, side: u32, colors: *const ThemeColors)->Image fail
{
    if not side or Swag.isCancelled() or (try File.info(path)).size > 8 * 1024 * 1024
    {
        return {}
    }

    var archive = try Zip.load(path)
    if archive.entries.isEmpty() or Swag.isCancelled()
    {
        return {}
    }

    var listing = ExplorerListing{archive: #move archive, isArchive: true}
    var entries = listing.children("")
    entries.sort(func(a, b)->s32 => a.compareForSort(ref b, cast(u32, ExplorerColumn.Name), false))

    const Width  = 480
    const Height = 360
    const Pitch  = 26.0
    var canvas   = try ImageCanvas.create(Width, Height)
    canvas.clear(colors.view_Bk)
    let painter  = ref canvas.painter
    let face     = try embeddedTypeFace(true, .Regular)
    let font     = painter.renderer().fontCache().createFont(face, 15, .Bitmap)
    for ref entry, shown in entries.toSlice()[until Math.min(entries.count, 12)]
    {
        if Swag.isCancelled()
        {
            break
        }

        let label = safeMediaText(entry.name)
        let size  = entry.directory ? String{} : displaySize(entry.size)
        let y     = 12 + cast(f32, shown) * Pitch
        let sizeW = Painter.measureStringSnapped(size, font)
        let text  = Painter.elideString(label, font, Width - 40 - sizeW, 1)
        painter.drawString(12, y, text, font, entry.directory ? colors.fileKind_Folder : colors.text)
        if not size.isEmpty()
        {
            painter.drawString(Width - 12 - sizeW, y, size, font, colors.faintText)
        }

        painter.fillRect({12, y + Pitch - 5, Width - 24, 1}, colors.line)
    }

    return try finishReaderThumbnail(ref canvas, side)
}
