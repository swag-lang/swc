#global internal

using Core, Pixel

const ThumbnailSourceSize = 16 * 1024_u64

func richThumbnailPackageLimit()->u64 => Hardware.memoryShare(16 * 1024 * 1024_u64)
func richThumbnailXmlLimit()->u64 => Hardware.memoryShare(1024 * 1024_u64)
func richThumbnailHtmlLimit()->u64 => Hardware.memoryShare(64 * 1024_u64)
func richThumbnailParagraphLimit()->u64 => Hardware.itemShare(24, 256)

// Rasterizes the reader's opening viewport in its own colors and proportions.
func renderRichDocumentThumbnail(html: string, maxSide: u32, viewport = Math.Point{680, 850}, colors: maybe *const Gui.ThemeColors = null)->Image fail
{
    if not maxSide or not Latin1.trim(html).count or html.count > 32 * 1024 * 1024 or Swag.isCancelled()
    {
        return {}
    }

    let side  = cast(s32, Math.min(maxSide, 320))
    let scale = cast(f32, side) / Math.max(viewport.x, viewport.y)
    var image = try Gui.HtmlView.renderFixedImage(html, viewport, {0, 0, viewport.x, viewport.y}, scale, colors: colors)
    if image.width > side or image.height > side
    {
        image.resize(Math.min(image.width, side), Math.min(image.height, side), .Bilinear)
    }

    return Swag.isCancelled() ? Image{} : #move image
}
