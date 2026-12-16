#global internal
#global namespace Viewers.Package

using Core, Pixel

private struct ImageLink
{
    id:   String
    path: String
}

// Embedded images are resolved through document relationships, never through network URLs.
struct ImageCatalog
{
    links:        Array!{ImageLink}
    fileName:     string = ""
    archive:      maybe *const Archive.Zip
    encodedBytes: u64
}

impl ImageCatalog
{
    func load(fileName: string, archive: *const Archive.Zip, baseDirectory, relationsPath, invalidMessage, tooLargeMessage: string)->ImageCatalog fail
    {
        var result = ImageCatalog{fileName: fileName, archive: archive}
        let entry  = archive.tryFindEntry(relationsPath)
        if not entry
        {
            return result
        }

        if entry.uncompressedSize > 1024 * 1024
        {
            fail Errors.UnsupportedFormatError{tooLargeMessage}
        }

        let bytes = try Archive.Zip.loadEntry(fileName, entry)
        var scan  = Package.Scanner.create(cast(string, bytes.toSlice()))
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind != .Start or not token.isElement("Relationship")
            {
                continue
            }

            let kind = token.attribute("Type") orelse ""
            if not Utf8.contains(kind, "/image") or token.attribute("TargetMode") == "External"
            {
                continue
            }

            let id     = token.attribute("Id") orelse ""
            let target = token.attribute("Target") orelse ""
            let path   = resolveRelationshipTarget(baseDirectory, target)
            if id.count and not path.isEmpty()
            {
                result.links.add(ImageLink{String.from(id), path})
            }

            if result.links.count > 1024
            {
                fail Errors.UnsupportedFormatError{tooLargeMessage}
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{invalidMessage}
        }

        return result
    }

    // The encoded bytes of a bitmap or vector picture and its media type, within the catalog's bounds.
    internal mtd encoded(id: string, mediaType: *string)->Array!{u8}
    {
        var result: #returntype
        if not id.count or .archive == null
        {
            return result
        }

        for ref link in .links where link.id == id
        {
            let path      = link.path.toString()
            let extension = Path.lowercaseExtension(path)
            if extension == ".png"
            {
                deref mediaType = "image/png"
            }
            else if extension == ".jpg" or extension == ".jpeg"
            {
                deref mediaType = "image/jpeg"
            }
            else if extension == ".gif"
            {
                deref mediaType = "image/gif"
            }
            else if extension == ".webp"
            {
                deref mediaType = "image/webp"
            }
            else if extension == ".svg"
            {
                deref mediaType = "image/svg+xml"
            }
            else
            {
                return result
            }

            let entry = .archive.tryFindEntry(path)
            if not entry or
               entry.uncompressedSize > 2 * 1024 * 1024 or
               .encodedBytes + entry.uncompressedSize > 8 * 1024 * 1024
            {
                return result
            }

            let bytes = catch Archive.Zip.loadEntry(.fileName, entry) { return result; }
            .encodedBytes += bytes.count
            return bytes
        }

        return result
    }

    // Produces a self-contained image only after a bounded metadata decode succeeds.
    internal mtd html(id: string, width, height: u32, description: string)->String
    {
        if not id.count or .archive == null
        {
            return {}
        }

        for ref link in .links where link.id == id
        {
            let path      = link.path.toString()
            let extension = Path.lowercaseExtension(path)
            var mediaType: string
            if extension == ".png"
            {
                mediaType = "image/png"
            }
            else if extension == ".jpg" or extension == ".jpeg"
            {
                mediaType = "image/jpeg"
            }
            else if extension == ".gif"
            {
                mediaType = "image/gif"
            }
            else if extension == ".webp"
            {
                mediaType = "image/webp"
            }
            else
            {
                return {}
            }

            let entry = .archive.tryFindEntry(path)
            if not entry or
               entry.uncompressedSize > 2 * 1024 * 1024 or
               .encodedBytes + entry.uncompressedSize > 8 * 1024 * 1024
            {
                return {}
            }

            let bytes  = catch Archive.Zip.loadEntry(.fileName, entry) { return {} }
            let result = embeddedImageHtml(bytes.toSlice(), mediaType, width, height, description)
            if not result.isEmpty()
            {
                .encodedBytes += bytes.count
            }

            return result
        }

        return {}
    }
}

struct ImageBackdrop
{
    intrinsicSize: Math.Vector2
    jpegPreview:   Image
}

// Encodes a supported raster only after bounded metadata validation; no external resource is read.
// A backdrop also gets intrinsic lengths in 96-dpi layout pixels and a small JPEG color preview.
func embeddedImageHtml(bytes: [..] const u8, mediaType: string, width, height: u32, description: string, backdrop: maybe *ImageBackdrop = null)->String
{
    var decoder: ImageFileDecoder
    switch mediaType
    {
    case "image/png":  decoder = ImageCodecs.pngDecoder()
    case "image/jpeg": decoder = ImageCodecs.jpgDecoder()
    case "image/gif":  decoder = ImageCodecs.gifDecoder()
    case "image/webp": decoder = ImageCodecs.webpDecoder()
    default: return {}
    }

    var options = DecodeOptions{decodePixels: false}
    options.maxInputBytes   = 2 * 1024 * 1024
    options.maxPixels       = 16 * 1024 * 1024
    options.maxDecodedBytes = 64 * 1024 * 1024
    let image = catch decoder.decode(bytes, options) { return {} }
    if let info = backdrop
    {
        info.intrinsicSize = {cast(f32, image.width), cast(f32, image.height)}
        if mediaType == "image/jpeg"
        {
            for ref metadata in image.metadata where metadata.signature == 0 and metadata.isTag(cast([..] const u8, "JFIF"))
            {
                let value = metadata.toSlice()
                if value.count < 7 or (value[2] != 1 and value[2] != 2)
                {
                    continue
                }

                let x = cast(f32, cast(u32, value[3]) * 256 + value[4])
                let y = cast(f32, cast(u32, value[5]) * 256 + value[6])
                if x > 0 and y > 0
                {
                    let unitsPerInch = value[2] == 1 ? 1.0_f32 : 2.54_f32
                    info.intrinsicSize.x *= 96 / (x * unitsPerInch)
                    info.intrinsicSize.y *= 96 / (y * unitsPerInch)
                    break
                }
            }

            options.decodePixels   = true
            options.decodeMetadata = false
            var preview = catch Jpg.decodePreview(bytes, 8, options) orelse Image{}
            if not preview.isValid()
            {
                // The reduced decoder cannot preview progressive input. Bound the full fallback more tightly.
                options.maxPixels       = 4 * 1024 * 1024
                options.maxDecodedBytes = 16 * 1024 * 1024
                preview = catch decoder.decode(bytes, options) orelse Image{}
                if preview.isValid()
                {
                    preview.resize((preview.width + 7) / 8, (preview.height + 7) / 8, .Bilinear)
                }
            }

            info.jpegPreview = #move preview
        }
    }

    var result: String = "<img style=\"max-width:100%;height:auto\""
    if width and height
    {
        result = Format.toString("<img width=\"%\" height=\"%\" style=\"max-width:100%%;height:auto\"", width, height)
    }

    result += " alt=\""
    appendHtmlEscaped(ref result, description)
    result += "\" src=\"data:"
    result += mediaType
    result += ";base64,"
    result += Base64.encode(bytes)
    result += "\">"
    return result
}
