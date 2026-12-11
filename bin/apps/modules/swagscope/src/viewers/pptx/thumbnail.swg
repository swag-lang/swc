#global internal
#global namespace Viewers.Pptx

using Core, Pixel

const ThumbnailPackageLimit = 16 * 1024 * 1024_u64
const ThumbnailXmlLimit     = 1024 * 1024_u64
private const TextByteLimit = 4096_u64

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

    let page = catch loadPreviewSlide(fileName) { return {} }
    return try renderPreviewSlide(ref page, "PPTX", maxSide)
}

// The Explorer worker has no GUI canvas. Use the slide reader's own text, in shape order,
// until the authored canvas can be rasterized independently of a window.
func renderPreviewSlide(page: *const SlidePage, format: string, maxSide: u32)->Image fail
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
