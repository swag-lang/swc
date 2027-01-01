#global internal
#global namespace Viewers.Pptx

using Core, Gui, Pixel

func thumbnailPackageLimit()->u64 => Hardware.memoryShare(16 * 1024 * 1024_u64)
func thumbnailXmlLimit()->u64 => Hardware.memoryShare(1024 * 1024_u64)

func loadThumbnail(fileName: string, maxSide: u32)->Image fail => try renderThumbnail(fileName, maxSide)

func renderThumbnail(fileName: string, maxSide: u32, colors: maybe *const Gui.ThemeColors = null)->Image fail
{
    if not maxSide or Swag.isCancelled()
    {
        return {}
    }

    let extension = Path.lowercaseExtension(fileName)
    if extension != ".pptx" and extension != ".ppsx" and extension != ".pptm"
    {
        return {}
    }

    if (try File.info(fileName)).size > thumbnailPackageLimit()
    {
        return {}
    }

    let doc = catch Presentation.load(fileName, preview: true) { return {} }
    return doc.slides.isEmpty() ? Image{} :
           try renderSlideThumbnail(ref doc.slides[0], {doc.width, doc.height}, maxSide, colors)
}

// Render the opening slide as a canvas, or use the reader's reflowed view if layout was not retained.
func renderSlideThumbnail(page: *const SlidePage, viewport: Math.Point, maxSide: u32, colors: maybe *const Gui.ThemeColors = null)->Image fail
{
    if page.usesFittedCanvas() and viewport.x > 0 and viewport.y > 0
    {
        let html = page.canvasHtml(viewport.x, viewport.y)
        return try renderRichDocumentThumbnail(html, maxSide, viewport)
    }

    var source: String = "<style>body{margin:16px;font-size:18px}</style>"
    source += page.readingHtml()
    return try renderRichDocumentThumbnail(source, maxSide, colors: colors)
}
