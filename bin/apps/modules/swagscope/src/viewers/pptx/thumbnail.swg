#global internal
#global namespace Viewers.Pptx

using Core, Gui, Pixel

const ThumbnailPackageLimit   = 16 * 1024 * 1024_u64
const ThumbnailXmlLimit       = 1024 * 1024_u64
private const TextByteLimit   = 4096_u64
private const CanvasSideLimit = 320_u32

func loadThumbnail(fileName: string, maxSide: u32)->Image fail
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

    var viewport: Math.Point
    let page = catch loadPreviewSlide(fileName, ref viewport) { return {} }
    return try renderSlideThumbnail(ref page, viewport, "PPTX", maxSide)
}

// Draws a bounded page using its authored layout when the preview model contains it.
func renderSlideThumbnail(page: *const SlidePage, viewport: Math.Point, format: string, maxSide: u32)->Image fail
{
    var image = catch renderAuthoredPreview(page, viewport, maxSide) orelse {}
    if image.isValid()
    {
        return #move image
    }

    return try renderPreviewSlide(page, format, maxSide)
}

// The fixed HTML renderer uses the same authored slide geometry as the document view, with a
// worker-owned CPU target. Missing layouts, images and unsupported objects leave the text sample.
private func renderAuthoredPreview(page: *const SlidePage, viewport: Math.Point, maxSide: u32)->Image fail
{
    if viewport.x <= 0 or viewport.y <= 0 or page.simplified or page.omittedImages or Swag.isCancelled()
    {
        return {}
    }

    var drawable = false
    for ref shape in page.shapes
    {
        let hasContent = not shape.html.isEmpty() or not shape.fill.isEmpty() or not shape.line.isEmpty()
        if (hasContent and not shape.positioned) or (shape.picture and shape.html.isEmpty())
        {
            return {}
        }

        drawable = drawable or hasContent
    }

    if not drawable
    {
        return {}
    }

    let html = page.canvasHtml(viewport.x, viewport.y)
    if html.count > RichThumbnailHtmlLimit or Swag.isCancelled()
    {
        return {}
    }

    let side  = cast(s32, Math.min(maxSide, CanvasSideLimit))
    let scale = cast(f32, side) / Math.max(viewport.x, viewport.y)
    var image = try HtmlView.renderFixedImage(html, viewport, {0, 0, viewport.x, viewport.y}, scale)
    if image.width > side or image.height > side
    {
        image.resize(Math.min(image.width, side), Math.min(image.height, side), .Bilinear)
    }

    return Swag.isCancelled() ? Image{} : #move image
}

// Projects the slide reader's text in shape order when a bounded canvas is not available.
private func renderPreviewSlide(page: *const SlidePage, format: string, maxSide: u32)->Image fail
{
    if not maxSide or Swag.isCancelled()
    {
        return {}
    }

    var content: String
    for ref shape in page.shapes
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let text = Latin1.trim(shape.plainText)
        if not text.count
        {
            continue
        }

        if content.count
        {
            content += '\n'_u8
        }

        var count = Math.min(text.count, TextByteLimit - content.count)
        while count and count < text.count and (text[count] & 0xC0) == 0x80
        {
            count -= 1
        }

        content += text[until count]
        if count < text.count or content.count >= TextByteLimit - 1
        {
            break
        }
    }

    if content.isEmpty() or Swag.isCancelled()
    {
        return {}
    }

    var renderer = try ThumbnailRenderer.create()
    var image    = try renderer.renderContent(format, content)
    let largest  = Math.max(image.width, image.height)
    if largest > maxSide
    {
        let scale = cast(f32, maxSide) / cast(f32, largest)
        image.resize(Math.max(1, cast(s32, cast(f32, image.width) * scale)),
                     Math.max(1, cast(s32, cast(f32, image.height) * scale)),
                     .Bilinear)
    }

    return Swag.isCancelled() ? Image{} : #move image
}
