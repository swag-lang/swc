#global internal
#global namespace Viewers.Epub

using Core

// One reading document named by the EPUB spine.
struct Chapter
{
    path:              String
    id:                String
    mediaOverlayPath:  String
    mediaOverlay:      MediaOverlay
}

private struct ManifestItem
{
    id:         String
    path:       String
    mediaType:  String
    properties: String
    mediaOverlay: String
}

private func requiredEntry(archive: *const Archive.Zip, path: string)->*const Archive.ZipEntry fail
{
    let entry = archive.tryFindEntry(path)
    if not entry
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    return entry
}

private func requiredPath(base: string, path: string)->String fail
{
    let result = Package.resolvePath(base, path)
    if result.isEmpty()
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    return result
}

private func requiredAttribute(token: *const Package.Token, name: string)->string fail
{
    let value = token.attribute(name)
    if not value
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    return value
}

// What the package says of the book in its Dublin Core metadata, as written.
struct BookMetadata
{
    title:     String     // The first title.
    creators:  String     // Every creator, in order, joined by a middle dot.
    language:  String     // The first language code.
    publisher: String
    date:      String     // The first date, as the package writes it.
}

// An EPUB package extracted to a bounded disposable folder for the HTML reader.
struct Book
{
    chapters:   Array!{Chapter}
    root:       String
    navigation: Navigation
    footnotes:  FootnoteCatalog
    metadata:   BookMetadata
}

impl Book
{
    mtd opDrop()
    {
        if not .root.isEmpty()
        {
            discard catch Directory.delete(.root, recurse: true)
        }
    }

    // Reads the package's declared document order, then extracts its safe local resources.
    func load(fileName: string)->Book fail
    {
        var result: #returntype
        let archive = try Archive.Zip.load(fileName)
        if archive.uncompressedSize > 512 * 1024 * 1024_u64
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        let mimetype = try requiredEntry(ref archive, "mimetype")
        let kind     = try Archive.Zip.loadEntry(fileName, mimetype)
        if cast(string, kind.toSlice()) != "application/epub+zip"
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        let container    = try requiredEntry(ref archive, "META-INF/container.xml")
        let packagePath  = try rootFile(fileName, container)
        let packageEntry = try requiredEntry(ref archive, packagePath)
        var index        = try readPackage(fileName, packageEntry, ref archive)
        result.chapters = #move index.chapters
        result.metadata = #move index.metadata
        let spine = result.chapters.toSlice()
        for chapter, sourceChapter in spine
        {
            let entry = archive.tryFindEntry(chapter.path)
            if not entry
            {
                continue
            }

            let sourceEntry = entry
            if sourceEntry.isDirectory or sourceEntry.uncompressedSize > 16 * 1024 * 1024_u64
            {
                continue
            }

            let bytes       = try Archive.Zip.loadEntry(fileName, sourceEntry)
            var scanError: Swag.Error
            let scanned = catch FootnoteCatalog.parse(fileName, cast(string, bytes.toSlice()),
                                                       chapter.path.toString(), sourceChapter,
                                                       spine, index.htmlPaths.toSlice(),
                                                       ref archive) into scanError orelse {}
            if not scanError.value()
            {
                result.footnotes.append(scanned.references.toSlice())
            }
        }

        for ref chapter in result.chapters where chapter.mediaOverlayPath.count
        {
            chapter.mediaOverlay = try readMediaOverlay(fileName, ref archive, chapter.mediaOverlayPath.toString(), chapter.path.toString())
        }

        let navigationPath = index.navPath.isEmpty() ? index.ncxPath.toString() : index.navPath.toString()
        if navigationPath.count
        {
            var navigationError: Swag.Error
            result.navigation = catch readNavigation(fileName, ref archive, navigationPath, index.navPath.isEmpty()) into navigationError orelse {}
            if navigationError.value()
            {
                result.navigation.failure = Viewer.failureText(navigationError.value())
            }

            result.navigation.bind(result.chapters.toSlice())
        }

        result.root = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swagscope-epub-%", Guid64.random()))
        try Directory.create(result.root)
        for ref entry in archive.entries where not entry.isDirectory
        {
            let safe = try requiredPath("", entry.path)
            if safe != entry.path
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            let output = Path.combine(result.root, safe)
            let parent = unwrap Path.directoryName(output)
            try Directory.create(parent, recurse: true)
            try Archive.Zip.extractEntry(fileName, entry, output)
        }

        return result
    }
}

// Returns the encoded bytes and the package path of the picture an EPUB names as its cover, read
// from the archive without extracting the rest of the book; both are empty when the package names
// none.
func loadCover(fileName: string)->{ bytes: Array!{u8}, path: String } fail
{
    let archive      = try Archive.Zip.load(fileName)
    let container    = try requiredEntry(ref archive, "META-INF/container.xml")
    let packagePath  = try rootFile(fileName, container)
    let packageEntry = try requiredEntry(ref archive, packagePath)
    let index        = try readPackage(fileName, packageEntry, ref archive)
    var result: #returntype
    if index.coverPath.isEmpty()
    {
        return result
    }

    let entry = try requiredEntry(ref archive, index.coverPath)
    if entry.uncompressedSize > 32 * 1024 * 1024_u64
    {
        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
    }

    result.bytes = try Archive.Zip.loadEntry(fileName, entry)
    result.path  = index.coverPath
    return result
}

// Reads the unique root package path from the EPUB container.
private func rootFile(fileName: string, entry: *const Archive.ZipEntry)->String fail
{
    if entry.uncompressedSize > 1024 * 1024
    {
        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
    }

    let bytes = try Archive.Zip.loadEntry(fileName, entry)
    var scan  = Package.Scanner.create(cast(string, bytes.toSlice()))
    var token:  Package.Token
    var result: String
    while scan.next(ref token)
    {
        if token.kind != .Start or not token.isElement("rootfile")
        {
            continue
        }

        let path = token.attribute("full-path")
        if not path
        {
            continue
        }

        let safe = try requiredPath("", path)
        if result.isEmpty()
        {
            result = safe
        }
        else
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }
    }

    if scan.damaged or result.isEmpty()
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    return result
}

private struct PackageIndex
{
    chapters:  Array!{Chapter}
    htmlPaths: Array!{String}
    navPath:   String
    ncxPath:   String
    coverPath: String     // Picture the package names as its cover, or empty.
    metadata:  BookMetadata
}

private func readNavigation(fileName: string, archive: *const Archive.Zip, path: string, ncx: bool)->Navigation fail
{
    let entry = try requiredEntry(archive, path)
    if entry.uncompressedSize > 4 * 1024 * 1024
    {
        fail Errors.UnsupportedFormatError{texts().err_ContentsTooLarge}
    }

    let bytes = try Archive.Zip.loadEntry(fileName, entry)
    return try Navigation.parse(cast(string, bytes.toSlice()), path, ncx)
}

private func readMediaOverlay(fileName: string, archive: *const Archive.Zip, path, chapterPath: string)->MediaOverlay fail
{
    let entry = try requiredEntry(archive, path)
    if entry.uncompressedSize > 4 * 1024 * 1024
    {
        fail Errors.UnsupportedFormatError{texts().err_ContentsTooLarge}
    }

    let bytes = try Archive.Zip.loadEntry(fileName, entry)
    return try MediaOverlay.parse(cast(string, bytes.toSlice()), path, chapterPath)
}

// Resolves manifest entries and follows the spine instead of ZIP or alphabetical order.
private func readPackage(fileName: string, entry: *const Archive.ZipEntry, archive: *const Archive.Zip)->PackageIndex fail
{
    if entry.uncompressedSize > 16 * 1024 * 1024
    {
        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
    }

    let bytes = try Archive.Zip.loadEntry(fileName, entry)
    var scan  = Package.Scanner.create(cast(string, bytes.toSlice()))
    var token:   Package.Token
    var items:   Array!{ManifestItem}
    var order:   Array!{String}
    var tocId:   String
    var coverId: String
    let base  = Package.parentPath(entry.path)

    // The Dublin Core element whose text is being read, and that text.
    var metadata: BookMetadata
    var field:    String
    var text:     String

    while scan.next(ref token)
    {
        if token.kind == .Text
        {
            if not field.isEmpty()
            {
                text += token.text
            }

            continue
        }

        if token.kind == .End
        {
            if not field.isEmpty() and token.isElement(field.toString())
            {
                let value = Latin1.trim(text.toString())
                switch field.toString()
                {
                case "title":
                    if metadata.title.isEmpty()
                    {
                        metadata.title = value
                    }

                case "language":
                    if metadata.language.isEmpty()
                    {
                        metadata.language = value
                    }

                case "publisher":
                    if metadata.publisher.isEmpty()
                    {
                        metadata.publisher = value
                    }

                case "date":
                    if metadata.date.isEmpty()
                    {
                        metadata.date = value
                    }

                case "creator":
                    if value.count
                    {
                        if not metadata.creators.isEmpty()
                        {
                            metadata.creators += " · "
                        }

                        metadata.creators += value
                    }
                }

                field.clear()
                text.clear()
            }

            continue
        }

        if token.kind != .Start
        {
            continue
        }

        if not token.empty and Utf8.startsWith(token.name.toString(), "dc:")
        {
            for name in ["title", "creator", "language", "publisher", "date"] where token.isElement(name)
            {
                field = name
                text.clear()
            }
        }

        if token.isElement("item")
        {
            let id        = try requiredAttribute(ref token, "id")
            let href      = try requiredAttribute(ref token, "href")
            let mediaType = try requiredAttribute(ref token, "media-type")
            let path      = try requiredPath(base, href)
            items.add(ManifestItem{id, path, mediaType, token.attribute("properties") orelse "", token.attribute("media-overlay") orelse ""})
        }
        else if token.isElement("meta") and (token.attribute("name") orelse "") == "cover"
        {
            // EPUB 2 names its cover picture by manifest identifier.
            coverId = token.attribute("content") orelse ""
        }
        else if token.isElement("spine")
        {
            tocId = token.attribute("toc") orelse ""
        }
        else if token.isElement("itemref")
        {
            let id = try requiredAttribute(ref token, "idref")
            order.add(id)
        }
    }

    if scan.damaged
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    var result: #returntype
    result.metadata = #move metadata
    for item in items
    {
        if item.mediaType == "application/xhtml+xml" or item.mediaType == "text/html"
        {
            result.htmlPaths.add(item.path)
        }

        for property in Tokenize.split(item.properties, ' '_u8)
        {
            if property == "nav"
            {
                result.navPath = item.path
            }
            else if property == "cover-image"
            {
                result.coverPath = item.path
            }
        }

        if result.coverPath.isEmpty() and
           not coverId.isEmpty() and
           item.id == coverId and
           Utf8.startsWith(item.mediaType, "image/")
        {
            result.coverPath = item.path
        }

        if (not tocId.isEmpty() and item.id == tocId) or
           (tocId.isEmpty() and item.mediaType == "application/x-dtbncx+xml")
        {
            result.ncxPath = item.path
        }
    }

    // The spine names manifest items by identifier; index them once rather than scanning the
    // manifest for every reference. The first item declaring an identifier is the one named.
    var itemById: HashTable!{string, u64}
    for item, index in items
    {
        itemById.add(item.id.toString(), index, updateValue: false)
    }

    for id in order
    {
        let found = itemById.tryFind(id.toString())
        if not found
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        let item = ref items[found.value]
        if item.mediaType != "application/xhtml+xml" and item.mediaType != "text/html"
        {
            fail Errors.UnsupportedFormatError{texts().err_UnsupportedChapter}
        }

        if archive.tryFindEntry(item.path) == null
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        var mediaOverlayPath: String
        if item.mediaOverlay.count
        {
            let overlay = itemById.tryFind(item.mediaOverlay.toString())
            if not overlay
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            let overlayItem = ref items[overlay.value]
            if overlayItem.mediaType != "application/smil+xml"
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            mediaOverlayPath = overlayItem.path
        }

        result.chapters.add(Chapter{item.path, item.id, mediaOverlayPath, {}})
    }

    if result.chapters.isEmpty()
    {
        fail Errors.InvalidFormatError{texts().err_NoChapters}
    }

    return result
}
