#global internal

using Core, Pixel

private const ThumbnailWidth     = 256
private const ThumbnailHeight    = 320
const ThumbnailSourceSize        = 16 * 1024_u64
private const ThumbnailTextLines = 18

const RichThumbnailPackageLimit   = 16 * 1024 * 1024_u64
const RichThumbnailXmlLimit       = 1024 * 1024_u64
const RichThumbnailHtmlLimit      = 64 * 1024_u64
const RichThumbnailParagraphLimit = 24_u64

// Projects checked, bounded reader markup to the same worker-owned canvas as a text sample.
func renderRichDocumentThumbnail(viewerName, html: string, maxSide: u32)->Image fail
{
    if not maxSide or not html.count or html.count > RichThumbnailHtmlLimit or Swag.isCancelled()
    {
        return {}
    }

    var content = Gui.HtmlView.extractText(html)
    content.trim()
    if content.isEmpty() or Swag.isCancelled()
    {
        return {}
    }

    var renderer = try ThumbnailRenderer.create()
    var image    = try renderer.renderContent(viewerName, content)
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

// Produces a compact source preview without constructing a viewer or a window.
struct ThumbnailRenderer
{
    canvas:    ImageCanvas
    bodyFont:  maybe *Font
    titleFont: maybe *Font
}

impl ThumbnailRenderer
{
    func create()->ThumbnailRenderer fail
    {
        // The interface face compiled into the toolkit: a preview reads the same on every
        // machine, and never fails for want of an installed font.
        let face = try Gui.embeddedTypeFace(false, .Regular)

        // The renderer owns the font cache, so the fonts outlive the canvas moving in.
        var canvas = try ImageCanvas.create(ThumbnailWidth, ThumbnailHeight)
        let fonts  = canvas.painter.renderer().fontCache()
        let body   = fonts.createFont(face, 12, .Bitmap, false)
        let title  = fonts.createFont(face, 13, .Bitmap, true)
        return {canvas: #move canvas, bodyFont: body, titleFont: title}
    }

    // Renders a bounded text sample or neutral file facts into the same portrait page.
    mtd render(path, viewerName: string, textual: bool)->Image fail
    {
        .prepareCard(viewerName)

        if textual
        {
            let source = catch .readText(path) orelse {}
            .drawText(source.toString())
        }
        else
        {
            let painter = ref .canvas.painter
            let info    = try File.info(path)
            var name    = String.from(Path.fileName(path) orelse path)
            name.replace('<', "‹")
            name.replace('>', "›")
            var content: RichString = Format.toString("%\n%", name, StrConv.toDisplaySize(info.size))
            var format:  RichStringFormat
            format.font.regular  = unwrap .bodyFont
            format.palette       = [Color.fromRgb(52, 57, 62), Color.fromRgb(52, 57, 62), Color.fromRgb(52, 57, 62), Color.fromRgb(52, 57, 62)]
            format.minLineHeight = .bodyFont.height + 3
            format.maxLines      = 5
            format.flags         = .WordWrap | .Clip
            painter.drawRichString({18, 50, 220, 120}, ref content, format)
        }

        return try .canvas.toImage()
    }

    // Draws decoded document text through the same bounded card used by source previews.
    mtd renderContent(viewerName, source: string, maxSide = Swag.U32.Max)->Image fail
    {
        if not maxSide
        {
            return {}
        }

        .prepareCard(viewerName)
        .drawText(source)
        var image   = try .canvas.toImage()
        let largest = Math.max(image.width, image.height)
        if largest > maxSide
        {
            let scale = cast(f32, maxSide) / cast(f32, largest)
            image.resize(Math.max(1, cast(s32, cast(f32, image.width) * scale)),
                         Math.max(1, cast(s32, cast(f32, image.height) * scale)),
                         .Bilinear)
        }

        return image
    }

    private mtd prepareCard(viewerName: string)
    {
        let painter = ref .canvas.painter
        .canvas.clear(Color.fromRgb(238, 239, 240))
        painter.fillRect({8, 8, 240, 304}, Color.fromRgb(255, 255, 255))
        painter.fillRect({8, 8, 240, 3}, Color.fromRgb(53, 122, 186))
        painter.drawString(18, 20, viewerName, unwrap .titleFont, Color.fromRgb(66, 72, 78))
        painter.fillRect({18, 38, 220, 1}, Color.fromRgb(224, 226, 228))
    }

    private mtd drawText(source: string)
    {
        if not source.count
        {
            return
        }

        var content: RichString = String.from(source)
        var format:  RichStringFormat
        format.font.regular  = unwrap .bodyFont
        format.palette       = [Color.fromRgb(52, 57, 62), Color.fromRgb(52, 57, 62), Color.fromRgb(52, 57, 62), Color.fromRgb(52, 57, 62)]
        format.colorUrl      = Color.fromRgb(36, 112, 176)
        format.colorHotUrl   = format.colorUrl
        format.lineGap       = 3
        format.minLineHeight = .bodyFont.height + 3
        format.maxLines      = ThumbnailTextLines
        format.flags         = .WordWrap | .Clip
        .canvas.painter.drawRichString({18, 48, 220, 250}, ref content, format)
    }

    mtd readText(path: string)->String fail
    {
        return try Viewer.readTextPrefix(path, ThumbnailSourceSize)
    }
}
