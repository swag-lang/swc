#global internal
#global namespace Viewers.Odf

using Core

// Reports whether `type` names a document of `mediaType` or a template of that family.
private func isPackageType(type, mediaType: string)->bool
{
    const Template = "-template"
    return type == mediaType or
           (type.count == mediaType.count + Template.count and
            Utf8.startsWith(type, mediaType) and
            Utf8.endsWith(type, Template))
}

// Shared bounded ODF package identity and encryption check before any content is read.
func openPackage(fileName, mediaType, invalid, tooLarge, encrypted: string)->Archive.Zip fail
{
    // The directory reader bounds the member count, and each part reader bounds what it expands.
    let archive = try Archive.Zip.load(fileName)

    let mime = archive.tryFindEntry("mimetype")
    var declared: String
    if mime
    {
        if mime.uncompressedSize > 256
        {
            fail Errors.InvalidFormatError{invalid}
        }

        let mimeBytes = try Archive.Zip.loadEntry(fileName, mime)
        declared = String.from(cast(string, mimeBytes.toSlice()))
        if not isPackageType(declared, mediaType)
        {
            fail Errors.InvalidFormatError{invalid}
        }
    }

    let parts    = Package.PartReader{fileName, ref archive, invalid, tooLarge}
    let manifest = try parts.text("META-INF/manifest.xml", required: mime == null, limit: 1024 * 1024, allowDocumentType: true)
    var scan     = Package.Scanner.create(manifest)
    scan.allowDocumentType = true
    var rootType: String
    var rootEntry = false
    var depth     = 0_u32
    var token:    Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if not depth and not token.isElement("manifest")
            {
                fail Errors.InvalidFormatError{invalid}
            }

            if token.isElement("encryption-data")
            {
                fail Errors.UnsupportedFormatError{encrypted}
            }

            if depth == 1 and
               token.isElement("file-entry") and
               (token.attribute("full-path") orelse "") == "/"
            {
                if rootEntry
                {
                    fail Errors.InvalidFormatError{invalid}
                }

                rootEntry = true
                rootType  = token.attribute("media-type") orelse ""
            }

            if not token.empty
            {
                depth += 1
            }
        }
        else if token.kind == .End
        {
            depth -= 1
        }
    }

    // Some producers leave the package type only in the manifest's root entry.
    // Both declarations of the type, when present, have to agree.
    if (rootEntry and not isPackageType(rootType, mediaType)) or
       (rootEntry and mime and rootType != declared) or
       (not mime and not rootEntry)
    {
        fail Errors.InvalidFormatError{invalid}
    }

    return archive
}

// Safe embedded raster resolution shared by document readers; decoded URLs remain ZIP-local.
func imageHtml(fileName: string, archive: *const Archive.Zip, path: string, width, height: u32, description: string, encodedBytes: *u64, backdrop: maybe *Package.ImageBackdrop = null)->String
{
    // ODF image URLs may be escaped, but every decoded component still stays inside the ZIP.
    let bytesPath = catch Net.Url.decodeComponent(path) { return {} }
    let decoded   = cast(string, bytesPath.toSlice())
    if Utf8.contains(decoded, ":")
    {
        return {}
    }

    let resolved = Package.resolvePath("", decoded)
    if resolved.isEmpty()
    {
        return {}
    }

    let extension     = Path.lowercaseExtension(resolved)
    var media: string = ""
    switch extension.toString()
    {
    case ".jpg", ".jpeg": media = "image/jpeg"
    case ".png":          media = "image/png"
    case ".gif":          media = "image/gif"
    case ".webp":         media = "image/webp"
    case ".wmf", ".emf":  media = Package.MetafileType
    default:              return {}
    }

    let entry = archive.tryFindEntry(resolved)
    if not entry or
       entry.uncompressedSize > 2 * 1024 * 1024 or
       deref encodedBytes + entry.uncompressedSize > 8 * 1024 * 1024
    {
        return {}
    }

    let bytes = catch Archive.Zip.loadEntry(fileName, entry) { return {} }
    let html  = Package.embeddedImageHtml(bytes.toSlice(), media, width, height, description, backdrop)
    if not html.isEmpty()
    {
        deref encodedBytes += bytes.count
    }

    return html
}
