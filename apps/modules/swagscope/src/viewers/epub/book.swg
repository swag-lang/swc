#global internal
#global namespace Viewers.Epub

using Core

enum RenditionLayout
{
    Reflowable
    PrePaginated
}

enum PageProgressionDirection
{
    Default
    LeftToRight
    RightToLeft
}

enum RenditionSpread
{
    Auto
    None
    Landscape
    Portrait
}

enum RenditionOrientation
{
    Auto
    Landscape
    Portrait
}

enum PageSpreadSide
{
    Auto
    Left
    Right
    Center
}

private func epubFootnoteSourceLimit()->u64 => Hardware.memoryShare(16 * 1024 * 1024_u64)
private func epubViewportSourceLimit()->u64 => Hardware.memoryShare(32 * 1024 * 1024_u64)

// One reading document named by the EPUB spine.
struct Chapter
{
    path:                 String
    id:                   String
    mediaOverlayPath:     String
    mediaOverlay:         MediaOverlay
    renditionLayout:      RenditionLayout = .Reflowable
    pageSpreadSide:       PageSpreadSide  = .Auto
    viewportWidth:        u32
    viewportHeight:       u32
    viewportWidthDevice:  bool
    viewportHeightDevice: bool
}

impl Chapter
{
    // Reads only the first viewport declaration in the XHTML head of a pre-paginated chapter.
    mtd readViewport(source: string)
    {
        if .renditionLayout != .PrePaginated
        {
            return
        }

        func dimension(value: string)->u32
        {
            let trimmed = Latin1.trim(value)
            var digits  = 0_u64
            while digits < trimmed.count and trimmed[digits] >= '0'_u8 and trimmed[digits] <= '9'_u8
            {
                digits += 1
            }

            if not digits
            {
                return 0
            }

            let suffix = Latin1.trim(trimmed[digits to])
            if suffix.count and Text.compareNames(suffix, "px") != 0
            {
                return 0
            }

            let parsed = catch StrConv.toU32(cast(string, trimmed[0 until digits])) orelse 0
            return parsed > 0 and parsed <= 100_000 ? parsed : 0
        }

        var scan          = Package.Scanner.create(source)
        var token: Package.Token
        var depth         = 0_u64
        var headDepth     = 0_u64
        var foundViewport = false
        var foundWidth    = false
        var foundHeight   = false
        while scan.next(ref token)
        {
            switch token.kind
            {
            case .Start:
                depth += 1
                if token.isElement("head") and not headDepth
                {
                    headDepth = depth
                }
                else if headDepth and
                        depth > headDepth and
                        not foundViewport and
                        token.isElement("meta") and
                        Text.compareNames(token.attribute("name") orelse "", "viewport") == 0
                {
                    foundViewport = true
                    let content   = token.attribute("content") orelse ""
                    var partStart = 0_u64
                    for index in 0 until content.count + 1
                    {
                        let atEnd = index == content.count
                        if not atEnd and
                           content[index] != ','_u8 and
                           content[index] != ';'_u8 and
                           content[index] != ' '_u8 and
                           content[index] != '\t'_u8 and
                           content[index] != '\n'_u8 and
                           content[index] != '\r'_u8
                        {
                            continue
                        }

                        if index > partStart
                        {
                            let part   = cast(string, content[partStart until index])
                            let equals = Utf8.indexOf(part, '='_rune)
                            if equals != Swag.U64.Max
                            {
                                let name  = Latin1.trim(part[0 until equals])
                                let value = Latin1.trim(part[equals + 1 to])
                                if Text.compareNames(name, "width") == 0 and not foundWidth
                                {
                                    foundWidth = true
                                    if Text.compareNames(value, "device-width") == 0
                                    {
                                        .viewportWidthDevice = true
                                    }
                                    else
                                    {
                                        .viewportWidth = dimension(value)
                                    }
                                }
                                else if Text.compareNames(name, "height") == 0 and not foundHeight
                                {
                                    foundHeight = true
                                    if Text.compareNames(value, "device-height") == 0
                                    {
                                        .viewportHeightDevice = true
                                    }
                                    else
                                    {
                                        .viewportHeight = dimension(value)
                                    }
                                }
                            }
                        }

                        partStart = index + 1
                    }

                    break
                }

                if token.empty
                {
                    if depth == headDepth
                    {
                        headDepth = 0
                        break
                    }

                    depth -= 1
                }

            case .End:
                if depth == headDepth
                {
                    headDepth = 0
                    break
                }

                if depth
                {
                    depth -= 1
                }

            case .Text:
                continue
            }
        }
    }
}

private struct ManifestItem
{
    id:           String
    path:         String
    mediaType:    String
    properties:   String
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

alias ReportOpenProgress = func||(Viewer.LoadingProgress)

private struct DeferredAudio
{
    member: Archive.ZipEntry
    output: String
}

// An EPUB package with bounded in-memory resources for the HTML reader.
struct Book
{
    chapters:                 Array!{Chapter}
    root:                     String
    resources:                File.MemoryFolder
    navigation:               Navigation
    footnotes:                FootnoteCatalog
    metadata:                 BookMetadata
    coverFallback:            CoverFallback
    calibreRasterCover:       bool
    renditionLayout:          RenditionLayout          = .Reflowable
    pageProgressionDirection: PageProgressionDirection = .Default
    renditionSpread:          RenditionSpread          = .Auto
    renditionOrientation:     RenditionOrientation     = .Auto

    private
    {
        deferredAudio: Array!{DeferredAudio}
        sourceVersion: File.Version
    }
}

impl Book
{
    // Audio entries retain the ordering imposed by the archive reader.
    private mtd const findAudio(path: string)->maybe *const DeferredAudio
    {
        var first = 0_u64
        var end   = .deferredAudio.count
        while first < end
        {
            let middle = first + (end - first) / 2
            if Text.compareNames(.deferredAudio[middle].member.path, path, {natural: false}) < 0
            {
                first = middle + 1
            }
            else
            {
                end = middle
            }
        }

        for index in first until .deferredAudio.count
        {
            let audio = ref .deferredAudio[index]
            if audio.member.path == path
            {
                return audio
            }

            if Text.compareNames(audio.member.path, path, {natural: false}) != 0
            {
                break
            }
        }

        return null
    }

    // Returns the local playback path. Deferred audio lives apart from authored resources.
    mtd const audioFile(path: string)->String
    {
        if let deferred = .findAudio(path)
        {
            return deferred.output
        }

        return Path.combine(.root, path)
    }

    mtd const needsAudio(path: string)->bool
    {
        let deferred = .findAudio(path)
        return deferred and not File.exists(deferred.output)
    }

    // Decodes one narration track from the opened revision. The worker publishes the file only
    // once the archive has validated it.
    mtd materializeAudio(fileName, path: string) fail
    {
        if let audio = .findAudio(path)
        {
            if not File.exists(audio.output)
            {
                var bytes = try Archive.Zip.loadEntry(fileName, ref audio.member, expectedVersion: .sourceVersion)
                try .resources.add(audio.output.toString()[.root.count + 1 to], #move bytes)
            }
        }
    }

    // Reads the package's declared document order and publishes its safe local resources in memory.
    // The opening task can stop between resources. An empty book indicates cancellation.
    func load(fileName: string, report: maybe ReportOpenProgress = null)->Book fail
    {
        var result: #returntype
        if Swag.isCancelled()
        {
            return {}
        }

        if report
        {
            report({phase: .IndexingDocument})
        }

        let archive = try Archive.Zip.load(fileName)
        if archive.uncompressedSize > 512 * 1024 * 1024_u64
        {
            fail Errors.OverflowError{texts().err_TooLarge}
        }

        var index      = try readBookPackage(fileName, ref archive)
        let protection = try Protection.load(fileName, ref archive, index.identity)
        for chapter in index.chapters where protection.isLocked(chapter.path.toString())
        {
            fail Errors.UnsupportedFormatError{texts().err_Protected}
        }

        result.chapters                 = #move index.chapters
        result.metadata                 = #move index.metadata
        result.renditionLayout          = index.renditionLayout
        result.pageProgressionDirection = index.pageProgressionDirection
        result.renditionSpread          = index.renditionSpread
        result.renditionOrientation     = index.renditionOrientation
        result.sourceVersion            = archive.sourceVersion
        var deferAudio = false
        for ref chapter in result.chapters where chapter.mediaOverlayPath.count
        {
            if Swag.isCancelled()
            {
                return {}
            }

            chapter.mediaOverlay = try readMediaOverlay(fileName, ref archive, chapter.mediaOverlayPath, chapter.path)
            if result.sourceVersion.sameFile(result.sourceVersion)
            {
                for ref cue in chapter.mediaOverlay.cues
                {
                    if let audio = index.audioPaths.tryFind(cue.audioPath)
                    {
                        if audio.value == .Declared
                        {
                            audio.value = .Deferred
                            deferAudio  = true
                        }
                    }
                }
            }
        }

        if report
        {
            report({phase: .ExtractingResources, percent: 0})
        }

        result.resources = try File.MemoryFolder.create()
        result.root      = result.resources.path()
        var eagerBytes = archive.uncompressedSize
        if deferAudio
        {
            let audioCache = Path.combine(result.root, Format.toString("narration-%", Guid64.random()))
            for entry in archive.entries where not entry.isDirectory and not entry.isLink()
            {
                let audio = index.audioPaths.tryFind(entry.path)
                if not audio or audio.value == .Eager or audio.value == .Declared
                {
                    continue
                }

                if audio.value == .Indexed
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                audio.value = .Indexed
                var name = Format.toString("%", result.deferredAudio.count)
                name += Path.extension(entry.path) orelse ""
                let path = Path.combine(audioCache, name)
                result.deferredAudio.add(DeferredAudio{deref entry, path})
                eagerBytes -= entry.uncompressedSize
            }
        }

        var completed = 0_u64
        var percent   = 0_s32
        for ref entry in archive.entries where not entry.isDirectory
        {
            if Swag.isCancelled()
            {
                return {}
            }

            let safe = try requiredPath("", entry.path)
            if safe != entry.path
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            if deferAudio and not entry.isLink()
            {
                let audio = index.audioPaths.tryFind(entry.path)
                if audio and audio.value == .Indexed
                {
                    continue
                }
            }

            var bytes = try Archive.Zip.loadEntry(fileName, entry, expectedVersion: result.sourceVersion)
            protection.restore(safe.toString(), bytes.toSlice())
            try result.resources.add(safe, #move bytes)
            completed += entry.uncompressedSize
            if report
            {
                // Every valid package contains a nonempty mimetype entry.
                let current = cast(s32, completed * 100 / eagerBytes)
                if current != percent and current < 100
                {
                    percent = current
                    report({phase: .ExtractingResources, percent})
                }
            }
        }

        let spine = result.chapters.toSlice()
        for chapter, sourceChapter in spine
        {
            if Swag.isCancelled()
            {
                return {}
            }

            let entry = archive.tryFindEntry(chapter.path)
            if not entry
            {
                continue
            }

            let sourceEntry = entry
            if sourceEntry.isDirectory
            {
                continue
            }

            let hasViewport = chapter.renditionLayout == .PrePaginated and
                              sourceEntry.uncompressedSize <= epubViewportSourceLimit()
            let hasFootnotes = sourceEntry.uncompressedSize <= epubFootnoteSourceLimit()
            if not hasViewport and not hasFootnotes
            {
                continue
            }

            // The chapter was already validated and expanded into this private directory.
            let bytes = try File.readAllBytes(Path.combine(result.root, sourceEntry.path),
                                              Math.max(epubViewportSourceLimit(), epubFootnoteSourceLimit()))
            let source = cast(string, bytes.toSlice())
            if sourceChapter == 0 and bytes.count <= coverDocumentLimit()
            {
                result.calibreRasterCover = chapter.renditionLayout == .Reflowable and isCalibreRasterCover(source)
                if not result.calibreRasterCover and isSvgCoverDocument(source)
                {
                    result.coverFallback = loadCoverFallback(fileName, index.coverPath, result.metadata.title, ref archive)
                }
            }

            if hasViewport
            {
                result.chapters[sourceChapter].readViewport(source)
            }

            // Attribute names are literal XML. The scanner still handles encoded values.
            if hasFootnotes and (Utf8.contains(source, "epub:type") or Utf8.contains(source, "role"))
            {
                var scanError: Swag.Error
                let scanned = catch FootnoteCatalog.parse(fileName, source, chapter.path.toString(), sourceChapter, spine, index.htmlPaths.toSlice(), ref archive) into scanError orelse {}
                if not scanError.value()
                {
                    result.footnotes.append(scanned.references.toSlice())
                }
            }
        }

        if Swag.isCancelled()
        {
            return {}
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

        if Swag.isCancelled()
        {
            return {}
        }

        if report
        {
            report({phase: .ExtractingResources, percent: 100})
        }

        return result
    }
}

// Reads the declared cover or the first spine document directly from the archive. A nonempty
// cover path identifies picture bytes. Allow a larger entry for existing cover image formats.
func loadThumbnailSource(fileName: string)->struct { bytes: Array!{u8}, coverPath: String } fail
{
    var result: #returntype
    let archive = try Archive.Zip.load(fileName)
    if Swag.isCancelled()
    {
        return result
    }

    let index = try readBookPackage(fileName, ref archive)
    if Swag.isCancelled()
    {
        return result
    }

    let cover = not index.coverPath.isEmpty()
    let path  = cover ? index.coverPath.toString() : index.chapters[0].path.toString()
    let limit = cover ? 32 * 1024 * 1024_u64 : 256 * 1024_u64
    let entry = try requiredEntry(ref archive, path)
    if entry.compressedSize > limit or entry.uncompressedSize > limit
    {
        return result
    }

    result.bytes     = try Archive.Zip.loadEntry(fileName, entry)
    result.coverPath = #move index.coverPath
    return result
}

private func readBookPackage(fileName: string, archive: *const Archive.Zip)->PackageIndex fail
{
    const EpubMimeType = "application/epub+zip"
    let mimetype = try requiredEntry(archive, "mimetype")
    if mimetype.isTar or
       mimetype.isGzip or
       mimetype.uncompressedSize != EpubMimeType.count or
       mimetype.compressedSize > 256
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    let kind = try Archive.Zip.loadEntry(fileName, mimetype)
    if cast(string, kind.toSlice()) != EpubMimeType
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    let container    = try requiredEntry(archive, "META-INF/container.xml")
    let packagePath  = try rootFile(fileName, container)
    let packageEntry = try requiredEntry(archive, packagePath)
    return try readPackage(fileName, packageEntry, archive)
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

private enum AudioExtraction
{
    Eager
    Declared
    Deferred
    Indexed
}

private struct PackageIndex
{
    chapters:                 Array!{Chapter}
    htmlPaths:                Array!{String}
    audioPaths:               HashTable!{String, AudioExtraction}
    navPath:                  String
    ncxPath:                  String
    coverPath:                String     // Picture the package names as its cover, or empty.
    metadata:                 BookMetadata
    identity:                 PublicationIdentity
    renditionLayout:          RenditionLayout          = .Reflowable
    pageProgressionDirection: PageProgressionDirection = .Default
    renditionSpread:          RenditionSpread          = .Auto
    renditionOrientation:     RenditionOrientation     = .Auto
}

private struct SpineItem
{
    idref:          String
    properties:     String
    pageSpreadSide: PageSpreadSide = .Auto
}

private func renditionLayout(value: string, fallback: RenditionLayout)->RenditionLayout
{
    switch Latin1.trim(value)
    {
    case "reflowable":    return .Reflowable
    case "pre-paginated": return .PrePaginated
    default: return fallback
    }
}

private func spineRenditionLayout(properties: string, fallback: RenditionLayout)->RenditionLayout
{
    func hasProperty(value: string, target: string)->bool
    {
        var tokenStart = 0_u64
        for index in value.count
        {
            if value[index] == ' '_u8 or
               value[index] == '\t'_u8 or
               value[index] == '\n'_u8 or
               value[index] == '\r'_u8
            {
                if index > tokenStart and value[tokenStart until index] == target
                {
                    return true
                }

                tokenStart = index + 1
            }
        }

        return tokenStart < value.count and value[tokenStart to ] == target
    }

    let reflowable   = hasProperty(properties, "rendition:layout-reflowable")
    let prePaginated = hasProperty(properties, "rendition:layout-pre-paginated")
    if reflowable == prePaginated
    {
        return fallback
    }

    return prePaginated ? .PrePaginated : .Reflowable
}

private func pageProgressionDirection(value: string)->PageProgressionDirection
{
    switch value
    {
    case "ltr": return .LeftToRight
    case "rtl": return .RightToLeft
    default:    return .Default
    }
}

private func renditionSpread(value: string, fallback: RenditionSpread)->RenditionSpread
{
    switch Latin1.trim(value)
    {
    case "auto":      return .Auto
    case "none":      return .None
    case "landscape": return .Landscape
    case "portrait":  return .Portrait
    default:          return fallback
    }
}

private func renditionOrientation(value: string, fallback: RenditionOrientation)->RenditionOrientation
{
    switch Latin1.trim(value)
    {
    case "auto":      return .Auto
    case "landscape": return .Landscape
    case "portrait":  return .Portrait
    default:          return fallback
    }
}

private func pageSpreadSide(properties: string)->PageSpreadSide
{
    var left       = false
    var right      = false
    var center     = false
    var tokenStart = 0_u64
    for index in 0 until properties.count + 1
    {
        let atEnd = index == properties.count
        if not atEnd and
           properties[index] != ' '_u8 and
           properties[index] != '\t'_u8 and
           properties[index] != '\n'_u8 and
           properties[index] != '\r'_u8
        {
            continue
        }

        if index > tokenStart
        {
            let property = properties[tokenStart until index]
            left   = left or property == "page-spread-left"
            right  = right or property == "page-spread-right"
            center = center or property == "page-spread-center"
        }

        tokenStart = index + 1
    }

    if cast(u32, left) + cast(u32, right) + cast(u32, center) != 1
    {
        return .Auto
    }

    return left ? .Left : (right ? .Right : .Center)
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
    var order:   Array!{SpineItem}
    var tocId:   String
    var coverId: String
    let base  = Package.parentPath(entry.path)

    // The Dublin Core element whose text is being read, and that text.
    var metadata:      BookMetadata
    var identity:      PublicationIdentity
    var electedId:     String
    var elected:       bool
    var field:         String
    var text:          String
    var renditionText: String
    var readingRenditionProperty: String
    var packageLayout      = RenditionLayout.Reflowable
    var packageSpread      = RenditionSpread.Auto
    var packageOrientation = RenditionOrientation.Auto
    var progression        = PageProgressionDirection.Default

    while scan.next(ref token)
    {
        if token.kind == .Text
        {
            if not readingRenditionProperty.isEmpty()
            {
                renditionText += token.text
            }

            if not field.isEmpty()
            {
                text += token.text
            }

            continue
        }

        if token.kind == .End
        {
            if not readingRenditionProperty.isEmpty() and token.isElement("meta")
            {
                switch readingRenditionProperty.toString()
                {
                case "rendition:layout":      packageLayout = renditionLayout(renditionText.toString(), packageLayout)
                case "rendition:spread":      packageSpread = renditionSpread(renditionText.toString(), packageSpread)
                case "rendition:orientation": packageOrientation = renditionOrientation(renditionText.toString(), packageOrientation)
                }

                readingRenditionProperty.clear()
                renditionText.clear()
            }

            if not field.isEmpty() and token.isElement(field.toString())
            {
                let value = Latin1.trim(text.toString())
                switch field.toString()
                {
                case "identifier":
                    identity.add(value, elected)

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

        if not token.empty and Utf8.startsWith(token.name, "dc:")
        {
            for name in ["title", "creator", "language", "publisher", "date", "identifier"] where token.isElement(name)
            {
                field   = name
                elected = not electedId.isEmpty() and (token.attribute("id") orelse "") == electedId
                text.clear()
            }
        }

        if token.isElement("package")
        {
            electedId = token.attribute("unique-identifier") orelse ""
        }
        else if token.isElement("item")
        {
            let id        = try requiredAttribute(ref token, "id")
            let href      = try requiredAttribute(ref token, "href")
            let mediaType = try requiredAttribute(ref token, "media-type")
            let path      = try requiredPath(base, href)
            items.add(ManifestItem{id, path, mediaType, token.attribute("properties") orelse "", token.attribute("media-overlay") orelse ""})
        }
        else if token.isElement("meta") and
                not token.attribute("refines") and
                ((token.attribute("property") orelse "") == "rendition:layout" or
                 (token.attribute("property") orelse "") == "rendition:spread" or
                 (token.attribute("property") orelse "") == "rendition:orientation")
        {
            let property = token.attribute("property") orelse ""
            let content  = token.attribute("content")
            if content
            {
                switch property
                {
                case "rendition:layout":      packageLayout = renditionLayout(content, packageLayout)
                case "rendition:spread":      packageSpread = renditionSpread(content, packageSpread)
                case "rendition:orientation": packageOrientation = renditionOrientation(content, packageOrientation)
                }
            }
            else if not token.empty
            {
                readingRenditionProperty = property
                renditionText.clear()
            }
        }
        else if token.isElement("meta") and (token.attribute("name") orelse "") == "cover"
        {
            // EPUB 2 names its cover picture by manifest identifier.
            coverId = token.attribute("content") orelse ""
        }
        else if token.isElement("spine")
        {
            tocId       = token.attribute("toc") orelse ""
            progression = pageProgressionDirection(token.attribute("page-progression-direction") orelse "default")
        }
        else if token.isElement("itemref")
        {
            let id         = try requiredAttribute(ref token, "idref")
            let properties = token.attribute("properties") orelse ""
            order.add(SpineItem{id, properties, pageSpreadSide(properties)})
        }
    }

    if scan.damaged
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    var result: #returntype
    result.metadata                 = #move metadata
    result.identity                 = #move identity
    result.renditionLayout          = packageLayout
    result.pageProgressionDirection = progression
    result.renditionSpread          = packageSpread
    result.renditionOrientation     = packageOrientation
    for item in items
    {
        if item.mediaType == "application/xhtml+xml" or item.mediaType == "text/html"
        {
            result.htmlPaths.add(item.path)
        }

        if Utf8.startsWith(item.mediaType, "audio/") and
           item.path != "mimetype" and
           item.path != entry.path and
           not Utf8.startsWith(item.path, "META-INF/")
        {
            result.audioPaths.add(item.path, .Declared, updateValue: false)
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

    // A conflicting manifest declaration keeps the resource on the ordinary extraction path.
    if not result.audioPaths.isEmpty()
    {
        for ref item in items where not Utf8.startsWith(item.mediaType, "audio/") or
                                    item.path == result.navPath or
                                    item.path == result.coverPath
        {
            if let audio = result.audioPaths.tryFind(item.path)
            {
                audio.value = .Eager
            }
        }
    }

    // The spine names manifest items by identifier; index them once rather than scanning the
    // manifest for every reference. The first item declaring an identifier is the one named.
    var itemById: HashTable!{string, u64}
    for item, index in items
    {
        itemById.add(item.id.toString(), index, updateValue: false)
    }

    for spineItem in order
    {
        let found = itemById.tryFind(spineItem.idref.toString())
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

        var chapter: Chapter
        chapter.path             = item.path
        chapter.id               = item.id
        chapter.mediaOverlayPath = mediaOverlayPath
        chapter.renditionLayout  = spineRenditionLayout(spineItem.properties.toString(), packageLayout)
        chapter.pageSpreadSide   = spineItem.pageSpreadSide
        result.chapters.add(#move chapter)
    }

    if result.chapters.isEmpty()
    {
        fail Errors.InvalidFormatError{texts().err_NoChapters}
    }

    return result
}
