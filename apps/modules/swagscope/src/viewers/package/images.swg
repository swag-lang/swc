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
    simplified:   bool     // A metafile given to a page leaves something out.
}

impl ImageCatalog
{
    func load(fileName: string, archive: *const Archive.Zip, baseDirectory, relationsPath, invalidMessage, tooLargeMessage: string)->ImageCatalog fail
        where result from fileName or archive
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

    // The encoded bytes of a bitmap or vector picture and its media type, within the catalog's bounds. A bitmap that
    // is too large, or in a format that a page cannot hold, comes back smaller or converted; `natural` then receives
    // its original size in pixels.
    //
    // A metafile comes back as pixels, unless `keepsMetafiles` asks for the file itself.
    internal mtd encoded(id: string, mediaType: *string, natural: maybe *Math.Vector2 = null, keepsMetafiles = false)->Array!{u8}
    {
        var result: #returntype
        if not id.count or .archive == null
        {
            return result
        }

        for ref link in .links where link.id == id
        {
            let path  = link.path.toString()
            let kind  = pictureKind(path)
            let entry = .archive.tryFindEntry(path)
            if not kind.mediaType.count or
               not entry or
               entry.uncompressedSize > largePictureBytes() or
               .encodedBytes >= catalogBytes()
            {
                return result
            }

            var bytes = catch Archive.Zip.loadEntry(.fileName, entry) orelse Array!{u8}{}
            if bytes.isEmpty()
            {
                return result
            }

            deref mediaType = kind.mediaType
            if keepsMetafiles and kind.mediaType == MetafileType
            {
                .encodedBytes += bytes.count
                return bytes
            }

            if kind.converted or (bytes.count > embeddedPictureBytes() and kind.mediaType != "image/svg+xml")
            {
                bytes = reducedPicture(bytes.toSlice(), kind.mediaType, mediaType, natural, ref .simplified)
            }

            if bytes.count > embeddedPictureBytes() or .encodedBytes + bytes.count > catalogBytes()
            {
                return result
            }

            .encodedBytes += bytes.count
            return bytes
        }

        return result
    }

    // Produces a self-contained image only after a bounded metadata decode succeeds.
    internal mtd html(id: string, width, height: u32, description: string)->String
    {
        var mediaType: string = ""
        let bytes = .encoded(id, ref mediaType, keepsMetafiles: true)
        if bytes.isEmpty() or mediaType == "image/svg+xml"
        {
            return {}
        }

        return embeddedImageHtml(bytes.toSlice(), mediaType, width, height, description, simplified: ref .simplified)
    }
}

// A page holds pictures up to its shared byte budget; larger files are read and drawn smaller.
private func embeddedPictureBytes()->u64 => Hardware.memoryShare(2 * 1024 * 1024_u64)
private func largePictureBytes()->u64 => Hardware.memoryShare(64 * 1024 * 1024_u64)
private func catalogBytes()->u64 => Hardware.memoryShare(8 * 1024 * 1024_u64)
private func largePicturePixelLimit()->u64 => Hardware.memoryShare(48 * 1024 * 1024_u64) / 4
private const ReducedLongestSide   = 1920

private struct PictureKind
{
    mediaType: string = ""
    converted: bool     // A page cannot hold the format, so the picture is encoded again.
}

private func pictureKind(path: string)->PictureKind
{
    let extension = Path.lowercaseExtension(path)
    switch extension.toString()
    {
    case ".png":          return {"image/png", false}
    case ".jpg", ".jpeg", ".jpe", ".jfif": return {"image/jpeg", false}
    case ".gif":          return {"image/gif", false}
    case ".webp":         return {"image/webp", false}
    case ".svg":          return {"image/svg+xml", false}
    case ".bmp", ".dib":  return {"image/bmp", true}
    case ".tif", ".tiff": return {"image/tiff", true}
    case ".wmf", ".emf":  return {MetafileType, true}
    default:              return {}
    }
}

// Decodes a picture within bounds, limits its longest side and encodes it for a page.
private func reducedPicture(bytes: [..] const u8, sourceType: string, mediaType: *string, natural: maybe *Math.Vector2, simplified: *bool)->Array!{u8}
{
    if sourceType == MetafileType
    {
        let picture = convertMetafile(bytes)
        var image   = paintMetafile(ref picture)
        if not image.isValid()
        {
            return {}
        }

        if let size = natural
        {
            deref size = picture.size
        }

        deref simplified = deref simplified or cast(bool, picture.omitted)
        return encodedPicture(ref image, true, mediaType)
    }

    var decoder: ImageFileDecoder
    switch sourceType
    {
    case "image/png":  decoder = ImageCodecs.pngDecoder()
    case "image/jpeg": decoder = ImageCodecs.jpgDecoder()
    case "image/gif":  decoder = ImageCodecs.gifDecoder()
    case "image/webp": decoder = ImageCodecs.webpDecoder()
    case "image/bmp":  decoder = ImageCodecs.bmpDecoder()
    case "image/tiff": decoder = ImageCodecs.tiffDecoder()
    default: return {}
    }

    var options = DecodeOptions{decodeMetadata: false, useDisplayColors: true}
    options.maxInputBytes   = largePictureBytes()
    options.maxPixels       = largePicturePixelLimit()
    options.maxDecodedBytes = largePicturePixelLimit() * 4
    var image = catch decoder.decode(bytes, options) { return {} }
    if not image.isValid()
    {
        return {}
    }

    if let size = natural
    {
        deref size = {cast(f32, image.width), cast(f32, image.height)}
    }

    let longest = Math.max(image.width, image.height)
    if longest > ReducedLongestSide
    {
        let scale = cast(f64, ReducedLongestSide) / longest
        image.resize(Math.max(cast(s32, Math.round(image.width * scale)), 1), Math.max(cast(s32, Math.round(image.height * scale)), 1), .Bilinear)
    }

    return encodedPicture(ref image, sourceType != "image/jpeg", mediaType)
}

// Encodes the pixels of a picture for a page, exactly when `exact` asks for it and the result is not too large.
private func encodedPicture(image: *Image, exact: bool, mediaType: *string)->Array!{u8}
{
    if exact
    {
        // Keep exact pixels when they fit. Transparency has no other format, so such a picture shrinks until it fits.
        let opaque = isOpaquePicture(image)
        for
        {
            let bytes = catch Png.encodeToBytes(deref image) orelse Array!{u8}{}
            if bytes.isEmpty()
            {
                return {}
            }

            if bytes.count <= embeddedPictureBytes()
            {
                deref mediaType = "image/png"
                return bytes
            }

            if opaque or image.width < 64 or image.height < 64
            {
                break
            }

            image.resize(image.width / 2, image.height / 2, .Bilinear)
        }
    }

    deref mediaType = "image/jpeg"
    return catch image.encodeToBytes(".jpg", Jpg.EncodeOptions{quality: 88}) orelse {}
}

private func isOpaquePicture(image: *Image)->bool
{
    if not image.pixelFormat.hasAlpha()
    {
        return true
    }

    image.convertTo(.RGBA8)
    let pixels = image.pixels.toSlice()
    for index in image.byteCount / 4 where pixels[index * 4 + 3] != 255
    {
        return false
    }

    return true
}

struct ImageBackdrop
{
    intrinsicSize: Math.Vector2
    jpegPreview:   Image
}

// The markup of an embedded picture, up to its description and its data.
private func imageMarkup(bytes: [..] const u8, mediaType: string, width, height: u32, description: string)->String
{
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

// Embeds a metafile as a vector picture, or as pixels when its drawing is too long for a page.
private func metafileHtml(bytes: [..] const u8, width, height: u32, description: string, backdrop: maybe *ImageBackdrop, simplified: maybe *bool)->String
{
    let picture = convertMetafile(bytes)
    if picture.empty
    {
        return {}
    }

    if let info = backdrop
    {
        info.intrinsicSize = picture.size
    }

    if let notice = simplified
    {
        deref notice = deref notice or cast(bool, picture.omitted)
    }

    let markup = cast([..] const u8, picture.svg.toString())
    if markup.count <= embeddedPictureBytes()
    {
        return imageMarkup(markup, "image/svg+xml", width, height, description)
    }

    var image = paintMetafile(ref picture)
    if not image.isValid()
    {
        return {}
    }

    var mediaType: string = ""
    let pixels = encodedPicture(ref image, true, ref mediaType)
    return pixels.isEmpty() ? String{} : imageMarkup(pixels.toSlice(), mediaType, width, height, description)
}

// Encodes a supported raster only after bounded metadata validation; no external resource is read. A metafile becomes a
// vector picture, and sets `simplified` when it leaves something out.
// A backdrop also gets intrinsic lengths in 96-dpi layout pixels and a small JPEG color preview.
func embeddedImageHtml(bytes: [..] const u8, mediaType: string, width, height: u32, description: string, backdrop: maybe *ImageBackdrop = null, simplified: maybe *bool = null)->String
{
    if mediaType == MetafileType
    {
        return metafileHtml(bytes, width, height, description, backdrop, simplified)
    }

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

            options.decodePixels     = true
            options.decodeMetadata   = false
            options.useDisplayColors = true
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

    return imageMarkup(bytes, mediaType, width, height, description)
}
