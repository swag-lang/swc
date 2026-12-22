#global internal
#global namespace Viewers.MarkdownText

using Core, Pixel

func loadThumbnail(fileName: string, maxSide: u32)->Image fail => try renderThumbnail(fileName, maxSide)

func renderThumbnail(fileName: string, maxSide: u32, colors: maybe *const Gui.ThemeColors = null)->Image fail
{
    if not maxSide or Swag.isCancelled()
    {
        return {}
    }

    let source = catch Viewer.readTextPrefix(fileName, ThumbnailSourceSize) { return {} }
    return try renderMarkdownThumbnail(source, maxSide, colors)
}

func renderMarkdownThumbnail(source: string, maxSide: u32, colors: maybe *const Gui.ThemeColors = null)->Image fail
{
    if not Gui.Markdown.extractText(source).count or Swag.isCancelled()
    {
        return {}
    }

    var html = try Gui.Markdown.projectForPrint(source)
    html += "<style>body{margin:24px}</style>"
    if colors
    {
        html += Format.toString("<style>pre,.source,code,th,tr:nth-child(even){background:#%{X06}}td,th,blockquote{border-color:#%{X06}}blockquote,.label,.caption{color:#%{X06}}</style>",
                                colors.edit_Bk.argb & 0xFFFFFF,
                                colors.edit_Border.argb & 0xFFFFFF,
                                colors.label_TextFaint.argb & 0xFFFFFF)
    }

    return try renderRichDocumentThumbnail(html, maxSide, {560, 700}, colors)
}
