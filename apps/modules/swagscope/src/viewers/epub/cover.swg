#global internal
#global namespace Viewers.Epub

using Core, Pixel

func coverDocumentLimit()->u64 => Hardware.memoryShare(256 * 1024_u64)
private func coverRasterLimit()->u64 => Hardware.memoryShare(2 * 1024 * 1024_u64)

enum CoverStatus
{
    None
    Ready
    Undeclared
    Missing
    Unsupported
    Unreadable
    TooLarge
}

struct CoverFallback
{
    status: CoverStatus
    image:  String
    width:  s32
    height: s32
}

// Substitution applies only to a declared cover body whose sole visible child is an SVG.
// The SVG's own links and children are never imported or followed.
func isSvgCoverDocument(source: string)->bool
{
    var scanner = Package.Scanner.create(source)
    scanner.allowDocumentType = true
    var token: Package.Token
    var depth     = 0_u64
    var bodyDepth = 0_u64
    var hasHtml   = false
    var hasBody   = false
    var hasSvg    = false
    while scanner.next(ref token)
    {
        switch token.kind
        {
        case .Start:
            if hasBody
            {
                return false
            }

            if not depth
            {
                if hasHtml or not token.isElement("html") or token.empty
                {
                    return false
                }

                hasHtml = true
            }
            else if token.isElement("body")
            {
                if depth != 1 or bodyDepth or token.empty
                {
                    return false
                }

                var cover = token.attribute("role") == "doc-cover"
                for role in Tokenize.split(token.attribute("epub:type") orelse "", ' '_u8) where role == "cover"
                {
                    cover = true
                }

                if not cover
                {
                    return false
                }

                bodyDepth = depth + 1
            }
            else if bodyDepth and depth == bodyDepth
            {
                if hasSvg or not token.isElement("svg")
                {
                    return false
                }

                hasSvg = true
            }
            else if depth == 1 and not token.isElement("head")
            {
                return false
            }

            if not token.empty
            {
                depth += 1
            }

        case .End:
            if not depth
            {
                return false
            }

            if bodyDepth == depth
            {
                if not token.isElement("body")
                {
                    return false
                }

                bodyDepth = 0
                hasBody   = true
            }

            depth -= 1

        case .Text:
            if (depth <= 1 or bodyDepth == depth) and Latin1.trim(token.text).count
            {
                return false
            }
        }
    }

    return not scanner.damaged and not depth and hasBody and hasSvg
}

// Calibre marks the head of its cover XHTML and may wrap the SVG in a div. Only the
// one-image layout gets a screen-sized cover viewport. Other authored content stays in flow.
func isCalibreRasterCover(source: string)->bool
{
    var scanner = Package.Scanner.create(source)
    scanner.allowDocumentType = true
    var token: Package.Token
    var depth    = 0_u64
    var marked   = false
    var inHead   = false
    var inBody   = false
    var wrapped  = false
    var hasSvg   = false
    var hasImage = false
    while scanner.next(ref token)
    {
        switch token.kind
        {
        case .Start:
            if not depth and not token.isElement("html")
            {
                return false
            }

            if depth == 1
            {
                inHead = token.isElement("head")
                inBody = token.isElement("body")
                if not inHead and not inBody
                {
                    return false
                }
            }
            else if depth == 2 and
                    inHead and
                    token.isElement("meta") and
                    token.attribute("name") == "calibre:cover" and
                    token.attribute("content") == "true"
            {
                marked = true
            }
            else if inBody
            {
                let svgDepth = wrapped ? 3_u64 : 2_u64
                if depth == 2 and
                   not wrapped and
                   not hasSvg and
                   token.isElement("div") and
                   not token.empty
                {
                    wrapped = true
                }
                else if depth == svgDepth and
                        not hasSvg and
                        token.isElement("svg") and
                        not token.empty and
                        token.attribute("width") == "100%" and
                        token.attribute("height") == "100%" and
                        (token.attribute("viewBox") orelse "").count
                {
                    hasSvg = true
                }
                else if depth == svgDepth + 1 and hasSvg and not hasImage and token.isElement("image")
                {
                    hasImage = (token.attribute("href") orelse token.attribute("xlink:href") orelse "").count != 0
                }
                else
                {
                    return false
                }
            }

            if not token.empty
            {
                depth += 1
            }

        case .End:
            if not depth
            {
                return false
            }

            depth -= 1
            if depth == 1
            {
                inHead = false
                inBody = false
            }

        case .Text:
            if inBody and Latin1.trim(token.text).count
            {
                return false
            }
        }
    }

    return not scanner.damaged and not depth and marked and hasSvg and hasImage
}

// The manifest path was resolved by the package reader. The alternative must be a readable
// bounded raster entry from this archive. Rendering uses only its checked inline bytes.
func loadCoverFallback(fileName, coverPath, title: string, archive: *const Archive.Zip)->CoverFallback
{
    if not coverPath.count
    {
        return {status: .Undeclared}
    }

    let entry = archive.tryFindEntry(coverPath)
    if not entry or entry.isDirectory
    {
        return {status: .Missing}
    }

    if entry.compressedSize > coverRasterLimit() or entry.uncompressedSize > coverRasterLimit()
    {
        return {status: .TooLarge}
    }

    var mediaType: string
    switch Path.lowercaseExtension(coverPath).toString()
    {
    case ".png":          mediaType = "image/png"
    case ".jpg", ".jpeg": mediaType = "image/jpeg"
    case ".gif":          mediaType = "image/gif"
    case ".webp":         mediaType = "image/webp"
    default:              return {status: .Unsupported}
    }

    var bytes = catch Archive.Zip.loadEntry(fileName, entry) { return {status: .Unreadable} }
    var options: DecodeOptions
    options.maxInputBytes   = coverRasterLimit()
    options.maxPixels       = 16 * 1024 * 1024
    options.maxDecodedBytes = 64 * 1024 * 1024
    var raster = catch Image.decode(coverPath, bytes.toSlice(), options) { return {status: .Unreadable} }

    // The page draws the stored pixels, so a turned cover is written upright again.
    let orientation = Exif.orientationOf(raster.metadata.toSlice())
    if orientation != 1
    {
        raster.orient(orientation)
        bytes     = catch raster.encodeToBytes("cover.jpg") { return {status: .Unreadable} }
        mediaType = "image/jpeg"
    }

    let image = Package.embeddedImageHtml(bytes.toSlice(), mediaType, 0, 0, title)
    if image.isEmpty() or not raster.isValid()
    {
        return {status: .Unreadable}
    }

    return {status: .Ready, image: image, width: raster.width, height: raster.height}
}

impl CoverFallback
{
    // The note stays with this chapter in flow or paged presentation. The constrained figure
    // lets the image shrink with the viewport while keeping its intrinsic aspect ratio.
    mtd const html()->String
    {
        let localized = texts()
        var message: string
        switch .status
        {
        case .Ready:       message = localized.ui_CoverSubstitute
        case .Undeclared:  message = localized.ui_CoverUndeclared
        case .Missing:     message = localized.ui_CoverMissing
        case .Unsupported: message = localized.ui_CoverUnsupported
        case .Unreadable:  message = localized.ui_CoverUnreadable
        case .TooLarge:    message = localized.ui_CoverTooLarge
        default:           return {}
        }

        var result: String = "<style>body{text-align:center;margin-block:0}p{margin:0 0 12px}</style><p>"
        Package.appendHtmlEscaped(ref result, message)
        result += "</p>"
        if .status == .Ready
        {
            result += Format.toString("<figure style=\"display:block;margin:0 auto;width:max(1px,min(100%%,calc((100vh - 56px) * % / %)))\">", .width, .height)
            result += .image
            result += "</figure>"
        }

        return result
    }
}
