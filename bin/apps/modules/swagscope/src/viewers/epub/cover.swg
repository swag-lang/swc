#global internal
#global namespace Viewers.Epub

using Core, Pixel

const CoverDocumentLimit       = 256 * 1024_u64
private const CoverRasterLimit = 2 * 1024 * 1024_u64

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

    if entry.compressedSize > CoverRasterLimit or entry.uncompressedSize > CoverRasterLimit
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

    let bytes = catch Archive.Zip.loadEntry(fileName, entry) { return {status: .Unreadable} }
    var options: DecodeOptions
    options.maxInputBytes   = CoverRasterLimit
    options.maxPixels       = 16 * 1024 * 1024
    options.maxDecodedBytes = 64 * 1024 * 1024
    let raster = catch Image.decode(coverPath, bytes.toSlice(), options) { return {status: .Unreadable} }
    let image  = Package.embeddedImageHtml(bytes.toSlice(), mediaType, 0, 0, title)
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
