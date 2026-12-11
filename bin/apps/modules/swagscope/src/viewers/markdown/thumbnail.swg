#global internal
#global namespace Viewers.MarkdownText

using Core, Pixel

func loadPreviewText(fileName: string)->String fail
{
    if Swag.isCancelled()
    {
        return {}
    }

    let source = try Viewer.readTextPrefix(fileName, ThumbnailSourceSize)
    if source.isEmpty() or Swag.isCancelled()
    {
        return {}
    }

    return Gui.Markdown.extractText(source.toString())
}

func loadThumbnail(fileName: string, maxSide: u32)->Image fail
{
    if not maxSide
    {
        return {}
    }

    let text = catch loadPreviewText(fileName) { return {} }
    if text.isEmpty() or Swag.isCancelled()
    {
        return {}
    }

    var renderer = try ThumbnailRenderer.create()
    var image    = try renderer.renderContent("Markdown", text, maxSide)
    return Swag.isCancelled() ? Image{} : #move image
}
