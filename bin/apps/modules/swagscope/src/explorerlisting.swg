#global internal

using Core, Pixel, Gui, Audio

// Swag writes these temporary peers before atomically publishing a finished file.
func explorerTemporaryPeer(path: string)->bool
{
    let name = Path.fileName(path) orelse ""
    return (Utf8.startsWith(name, ".swag-export-") or Utf8.startsWith(name, ".swag-trim-")) and Path.hasExtension(name, ".tmp") or Utf8.startsWith(name, ".swag-clipboard-")
}

// One immediate child of a filesystem or archive location.
struct ExplorerEntry
{
    name:           String
    path:           String
    size:           u64
    creationStamp:  u64
    modifiedStamp:  u64
    modified:       String
    when:           Time.DateTime     // When it was modified, in local time; zero when unknown.
    created:        String            // When it was created and last read, as `modified` writes its date; empty when unknown.
    accessed:       String
    createdWhen:    Time.DateTime     // The same moments in local time; zero when unknown.
    accessedWhen:   Time.DateTime
    attributes:     u64     // The `File.FileAttributes` the file system reports, as bits.
    directory:      bool
    archiveLink:    bool
    albumTrack:     String     // First direct audio file when this folder is an album.
    archiveIndex:   u64 = Swag.U64.Max
    texture:        Texture
    framing:        ThumbnailFraming
    previewFailure: ThumbnailFailure
    duration:       u64                    // Seconds of a time-based medium, from its thumbnail; zero for anything else.
    children:       u64 = Swag.U64.Max     // Items a folder holds, when they were counted.
    mosaic:         FolderMosaic           // What the picture of a folder shows of its first items.
    fileStoreId:    Guid128                // GUID of an indexed File Store item, or null for a native item.
    fileStoreText:  String                 // Searchable metadata copied from the File Store index.

    // What a cell of the mixed board shows of a file it has no picture of, and the facts it
    // writes under it, read beside the listing: a picture's size, a document's pages, the lines
    // of code, the sections of Markdown, a font's family and style, and the first lines of a
    // text.
    width:    u32
    height:   u32
    pages:    u64
    lines:    u64
    sections: u64
    members:  u64
    face:     String
    excerpt:  String

    // What the specimen of a file without a picture is filled with, read the same way: the title
    // and author a document, book or page gives itself, a presentation's slides, a notebook's
    // cells, a score's tracks and first notes, and the first bytes of a file nothing else reads.
    // `excerpt` carries the lines a specimen quotes: rows of a table split by tabs, the names an
    // archive holds, the sheets of a workbook, a first caption.
    title:         String
    byline:        String
    slides:        u64
    cells:         u64
    tracks:        u64
    notes:         Array!{FileTile.SpecimenNote}
    head:          Array!{u8}
    movie:         MovieSummary
    music:         MusicSummary
    technical:     MediaInfoData     // Readings carried by a decoded thumbnail, when available.
    attempted:     bool
    onlinePending: bool
}

struct ExplorerFileStoreBreadcrumb
{
    id:   Guid128
    name: String
}

impl ExplorerEntry
{
    mtd const sameListingState(other: *const ExplorerEntry)->bool =>
        .path == other.path and
        .size == other.size and
        .modifiedStamp == other.modifiedStamp and
        .creationStamp == other.creationStamp and
        .attributes == other.attributes and
        .children == other.children and
        .albumTrack == other.albumTrack

    // Writes the read-only, hidden, system, archive, compressed, encrypted, link and availability
    // attributes the file system reports.
    mtd const attributesText()->String
    {
        var result: String
        let flags = cast(File.FileAttributes, .attributes)
        if flags.has(.ReadOnly)
        {
            result += "R"
        }

        if flags.has(.Hidden)
        {
            result += "H"
        }

        if flags.has(.System)
        {
            result += "S"
        }

        if flags.has(.Archive)
        {
            result += "A"
        }

        if flags.has(.Compressed)
        {
            result += "C"
        }

        if flags.has(.Encrypted)
        {
            result += "E"
        }

        if flags.has(.ReparsePoint)
        {
            result += "L"
        }

        if flags.has(.Offline) or flags.has(.RecallOnOpen) or flags.has(.RecallOnDataAccess)
        {
            result += "O"
        }

        if flags.has(.Pinned)
        {
            result += "P"
        }

        if flags.has(.Unpinned)
        {
            result += "U"
        }

        return result
    }

    // Keeps folders first, then orders by the current field with a natural-name tiebreaker.
    mtd const compareForSort(other: *const ExplorerEntry, column: u32, descending: bool)->s32
    {
        if .directory != other.directory
        {
            return .directory ? -1 : 1
        }

        var order: s32
        switch column
        {
        case 1:
            order = Text.compareNames(Path.extension(.name) orelse "", Path.extension(other.name) orelse "")

        case 2:
            order = .size == other.size ? 0 : (.size < other.size ? -1 : 1)

        case 3:
            order = Latin1.compareNatural(.modified, other.modified)

        case 5:
            order = Latin1.compareNatural(.created, other.created)

        case 6:
            order = Latin1.compareNatural(.accessed, other.accessed)

        case 7:
            order = .attributes == other.attributes ? 0 : (.attributes < other.attributes ? -1 : 1)

        case 8:
            let area      = cast(u64, .width) * cast(u64, .height)
            let otherArea = cast(u64, other.width) * cast(u64, other.height)
            order = area == otherArea ? 0 : (area < otherArea ? -1 : 1)

        case 9:
            order = .lines == other.lines ? 0 : (.lines < other.lines ? -1 : 1)
        }

        if order == 0
        {
            order = Text.compareNames(.name, other.name)
        }

        return descending ? -order : order
    }
}

// The extensions whose content a cell of the mixed board draws, compared without case.
private const ProbeCodeExtensions     = [".swg", ".swgs", ".c", ".cpp", ".h", ".hpp", ".cs", ".js", ".ts", ".py", ".rs", ".go", ".java", ".json", ".xml", ".css", ".sh", ".lua", ".toml", ".yaml", ".yml", ".ini", ".cfg", ".conf", ".properties", ".txt"]
private const ProbeImageExtensions    = [".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tga", ".webp", ".qoi", ".ico"]
private const ProbeMarkdownExtensions = [".md", ".markdown"]
private const ProbeFontExtensions     = [".ttf", ".otf"]
private const ProbeOfficeExtensions   = [".docx", ".xlsx", ".pptx", ".odt", ".ods", ".odp", ".odg"]
private const ProbeCaptionExtensions  = [".srt", ".vtt", ".ass", ".ssa", ".lrc", ".sub"]
private const ProbeWebExtensions      = [".htm", ".html", ".shtml", ".xht", ".xhtml"]
private const ProbeTableExtensions    = [".csv", ".tsv", ".tab"]

// The most a probe reads of a file it reads whole, such as a score or a notebook.
private const ProbeWholeLimit = 8 * 1024 * 1024_u64

// The first bytes the specimen of an unread file shows.
private const ProbeHeadBytes = 24_u64

// The names an archive's specimen shows, folders first.
private const ProbeArchiveNames = 5_u64

// Reports whether the lowercased extension is one of `list`.
private func probeKind(extension: string, list: [..] const string)->bool
{
    for one in list where extension == one
    {
        return true
    }

    return false
}

// Reads the head of `path`, at most `limit` bytes.
private func readHead(path: string, limit: u64)->Array!{u8} fail
{
    var result: #returntype
    var stream = try File.openRead(path)
    result.resize(Math.min(try stream.size(), limit))
    result.resize(try stream.read(result.toSlice()))
    return result
}

// Reads what a cell shows of `entry` and the facts written under it. Returns whether the file
// was one it reads.
func probeEntry(entry: *ExplorerEntry)->bool
{
    let name      = entry.name.toString()
    let extension = Path.lowercaseExtension(name)
    if extension == ".mp3" or extension == ".flac"
    {
        let tags = SoundTags.read(entry.path)
        entry.music = localMusicSummary(ref tags)
        return true
    }

    if probeKind(extension, ProbeImageExtensions)
    {
        // The size of a picture is in its head; the pixels are not decoded.
        catch
        {
            let head  = try readHead(entry.path, 512 * 1024)
            let image = try Image.decode(name, head.toSlice(), DecodeOptions{decodePixels: false, decodeMetadata: false})
            entry.width  = cast(u32, image.width)
            entry.height = cast(u32, image.height)
        }

        return true
    }

    if extension == ".pdf"
    {
        if entry.size <= 64 * 1024 * 1024
        {
            catch
            {
                let reader = try Pdf.Reader.open(entry.path)
                entry.pages = reader.pageCount()
            }
        }

        return true
    }

    let markdown = probeKind(extension, ProbeMarkdownExtensions)
    if markdown or probeKind(extension, ProbeCodeExtensions)
    {
        catch
        {
            let excerpt = try Viewer.readTextPrefix(entry.path, 1024 * 1024)
            let text    = excerpt.toString()
            var lines, sections: u64
            var start   = 0_u64
            var kept    = 0_u64
            for at in text.count + 1
            {
                if at < text.count and text[at] != '\n'
                {
                    continue
                }

                lines += 1
                var line = text[start until at]
                if line.count and line[line.count - 1] == '\r'
                {
                    line = line[0 until line.count - 1]
                }

                if markdown and line.count and line[0] == '#'
                {
                    sections += 1
                }

                if kept < 8
                {
                    var end = Math.min(line.count, 80_u64)
                    while end < line.count and (line[end] & 0xC0) == 0x80
                    {
                        end -= 1
                    }

                    entry.excerpt += line[0 until end]
                    entry.excerpt += "\n"
                    kept += 1
                }

                start = at + 1
            }

            if text.count and text[text.count - 1] == '\n'
            {
                lines -= 1
            }

            entry.lines    = lines
            entry.sections = sections
        }

        return true
    }

    // An archive holds files; its directory says how many without unpacking any.
    if extension == ".zip"
    {
        catch
        {
            let zip = try Viewers.Archive.Zip.load(entry.path)
            for ref member in zip.entries where not member.isDirectory
            {
                entry.members += 1
            }

            entry.excerpt = archiveNames(ref zip)
        }

        return true
    }

    if probeKind(extension, ProbeOfficeExtensions)
    {
        probeOffice(entry, extension)
        return true
    }

    if extension == ".epub"
    {
        let book = Viewers.Package.DocumentProperties.readBook(entry.path)
        entry.title  = book.title
        entry.byline = book.author
        return true
    }

    if extension == ".cbz"
    {
        // A comic is as long as the pictures it holds; its directory says so without decoding one.
        catch
        {
            let zip = try Viewers.Archive.Zip.load(entry.path)
            for ref member in zip.entries where not member.isDirectory and probeKind(Path.lowercaseExtension(member.path), ProbeImageExtensions)
            {
                entry.pages += 1
            }
        }

        return true
    }

    if extension == ".mid" or extension == ".midi"
    {
        probeScore(entry)
        return true
    }

    if probeKind(extension, ProbeCaptionExtensions)
    {
        entry.excerpt = catch Viewers.Captions.loadPreviewCue(entry.path) orelse {}
        return true
    }

    if probeKind(extension, ProbeWebExtensions)
    {
        catch
        {
            let text = try Viewer.readTextPrefix(entry.path, 256 * 1024)
            entry.title  = elementText(text, "title")
            entry.byline = elementText(text, "h1")
        }

        return true
    }

    if extension == ".ipynb"
    {
        // A notebook is a JSON document; each cell declares its type once.
        if entry.size <= ProbeWholeLimit
        {
            catch
            {
                let text = try Viewer.readTextPrefix(entry.path, ProbeWholeLimit)
                var at   = 0_u64
                while true
                {
                    at = Utf8.indexOf(text, "\"cell_type\"", at)
                    if at == Swag.U64.Max
                    {
                        break
                    }

                    entry.cells += 1
                    at += 1
                }
            }
        }

        return true
    }

    if probeKind(extension, ProbeTableExtensions)
    {
        probeTable(entry, extension)
        return true
    }

    if extension == ".rtf"
    {
        catch
        {
            let text = try Viewer.readTextPrefix(entry.path, 64 * 1024)
            entry.title = rtfFirstLine(text)
        }

        return true
    }

    if probeKind(extension, ProbeFontExtensions)
    {
        catch
        {
            let bytes = try File.readAllBytes(entry.path)
            let face  = try TrueType.Face.load(bytes.toSlice())
            entry.face = face.familyName
            if not face.styleName.isEmpty()
            {
                entry.face += " · "
                entry.face += face.styleName
            }
        }

        return true
    }

    // Any other file shows its first bytes; reading them costs one small read.
    if entry.size
    {
        entry.head = catch readHead(entry.path, ProbeHeadBytes) orelse {}
        return true
    }

    return false
}

// Reads what an office package says of itself: its title and author, its pages, words or slides,
// and the names of a workbook's sheets.
private func probeOffice(entry: *ExplorerEntry, extension: string)
{
    let zip        = catch Viewers.Archive.Zip.load(entry.path) { return; }
    let properties = Viewers.Package.DocumentProperties.read(entry.path, ref zip)
    entry.title  = properties.title
    entry.byline = properties.author
    entry.pages  = properties.pages
    entry.slides = properties.slides

    // A workbook lists its sheets in its own part; an OpenDocument one in its content.
    let workbook = extension == ".xlsx"
    if not workbook and extension != ".ods"
    {
        return
    }

    let part = zip.tryFindEntry(workbook ? "xl/workbook.xml" : "content.xml")
    if not part or part.uncompressedSize > 4 * 1024 * 1024
    {
        return
    }

    let bytes   = catch Viewers.Archive.Zip.loadEntry(entry.path, part) { return; }
    var scanner = Viewers.Package.Scanner.create(cast(string, bytes.toSlice()))
    var token: Viewers.Package.Token
    var sheets  = 0_u64
    while sheets < 8 and scanner.next(ref token)
    {
        if token.kind == .Start and token.isElement(workbook ? "sheet" : "table")
        {
            if let name = token.attribute("name")
            {
                entry.excerpt += name
                entry.excerpt += "\n"
                sheets        += 1
            }
        }
    }
}

// Reads the first notes of a score, at most eight bars, and how many tracks and seconds it holds.
private func probeScore(entry: *ExplorerEntry)
{
    if entry.size > 256 * 1024
    {
        return
    }

    let score = catch Viewers.Midi.loadDocument(entry.path) { return; }
    entry.tracks   = score.tracks.count
    entry.duration = cast(u64, score.durationSeconds + 0.5)
    let span = Math.min(score.durationTicks, cast(u64, Math.max(score.division, 1)) * 32)
    if span == 0
    {
        return
    }

    for ref note in score.notes where not note.isHit() and note.startTick < span and entry.notes.count < 64
    {
        let end = Math.min(note.endTick, span)
        entry.notes.add(FileTile.SpecimenNote{cast(f32, note.startTick) / cast(f32, span), cast(f32, end - note.startTick) / cast(f32, span), note.key})
    }
}

// Reads the first rows of a table as cells split by tabs, and how many lines it holds.
private func probeTable(entry: *ExplorerEntry, extension: string)
{
    let text   = catch Viewer.readTextPrefix(entry.path, 1024 * 1024) { return; }
    let source = text.toString()

    // A comma-separated file may use semicolons where a comma writes decimals.
    var separator = extension == ".csv" ? ','_u8 : '\t'_u8
    let firstLine = source[until Math.min(Utf8.indexOf(source, '\n'_rune), source.count)]
    var commas, semicolons = 0_u64
    for value in firstLine
    {
        commas     += value == ',' ? 1 : 0
        semicolons += value == ';' ? 1 : 0
    }

    if separator == ',' and semicolons > commas
    {
        separator = ';'
    }

    var rows   = 0_u64
    var quoted = false
    for value in source
    {
        if value == '\n'
        {
            entry.lines += 1
            if rows < 6
            {
                entry.excerpt += "\n"
            }

            rows += 1
            continue
        }

        if rows >= 6 or value == '\r'
        {
            continue
        }

        if value == '"'
        {
            quoted = not quoted
        }
        else if value == separator and not quoted
        {
            entry.excerpt += "\t"
        }
        else
        {
            entry.excerpt += value
        }
    }
}

// Returns the names an archive's specimen shows: its first top-level entries, folders first, a
// folder ending with a slash.
private func archiveNames(zip: *const Viewers.Archive.Zip)->String
{
    var folders, files: Array!{String}
    for ref member in zip.entries
    {
        let path  = member.path.toString()
        let slash = Utf8.indexOf(path, '/'_rune)
        if slash == Swag.U64.Max and not member.isDirectory
        {
            if files.count < ProbeArchiveNames
            {
                files.add(String.from(path))
            }
        }
        else
        {
            let top = slash == Swag.U64.Max ? path : path[until slash + 1]
            if folders.count < ProbeArchiveNames and not folders.contains(top)
            {
                folders.add(String.from(top))
            }
        }
    }

    var result: #returntype
    for name in folders
    {
        result += deref name
        result += "\n"
    }

    for name, index in files where folders.count + index < ProbeArchiveNames
    {
        result += deref name
        result += "\n"
    }

    return result
}

// Returns the text of the first `tag` element of an HTML page, tags inside it removed.
private func elementText(text: String, tag: string)->String
{
    var result: #returntype
    let source = text.toString()
    let open   = Utf8.indexOf(source, Format.toString("<%", tag), comparisonType: .Latin1NoCase)
    if open == Swag.U64.Max
    {
        return result
    }

    let start = Utf8.indexOf(source, '>'_rune, open)
    let close = Utf8.indexOf(source, Format.toString("</%", tag), start, comparisonType: .Latin1NoCase)
    if start == Swag.U64.Max or close == Swag.U64.Max
    {
        return result
    }

    var inside = false
    for value in source[start + 1 until close]
    {
        if value == '<' or value == '>'
        {
            inside = value == '<'
        }
        else if not inside
        {
            result += Latin1.isSpace(value) ? ' '_u8 : value
        }
    }

    return String.from(Latin1.trim(result.toString()))
}

// Returns the first line of text of an RTF document: its header groups skipped, its control
// words removed, up to its first paragraph mark.
private func rtfFirstLine(text: String)->String
{
    var result: #returntype
    let source = text.toString()
    var depth, skipFrom = 0_u64
    var at     = 0_u64
    while at < source.count
    {
        let value = source[at]
        if value == '{'
        {
            // The header groups name fonts, colours, styles and properties, none of them text.
            depth += 1
            let group = source[at + 1 to]
            if not skipFrom and
               (Utf8.startsWith(group, "\\*") or
                Utf8.startsWith(group, "\\fonttbl") or
                Utf8.startsWith(group, "\\colortbl") or
                Utf8.startsWith(group, "\\stylesheet") or
                Utf8.startsWith(group, "\\info"))
            {
                skipFrom = depth
            }

            at += 1
            continue
        }

        if value == '}'
        {
            if skipFrom == depth
            {
                skipFrom = 0
            }

            depth -= depth ? 1 : 0
            at    += 1
            continue
        }

        if value == '\\'
        {
            // A control word ends at its first character that is neither a letter nor a digit,
            // and a space after it belongs to it.
            var end = at + 1
            while end < source.count and (Latin1.isLetter(source[end]) or Latin1.isDigit(source[end]) or source[end] == '-')
            {
                end += 1
            }

            let word = source[at + 1 until end]
            if not skipFrom and
               (word == "par" or word == "line") and
               Latin1.trim(result.toString()).count
            {
                break
            }

            if end == at + 1 and end < source.count
            {
                end += 1
            }
            else if end < source.count and source[end] == ' '
            {
                end += 1
            }

            at = end
            continue
        }

        if not skipFrom and value != '\r' and value != '\n'
        {
            result += value
        }

        at += 1
    }

    return String.from(Latin1.trim(result.toString()))
}

// A listing is acquired off the GUI thread; archive folders are projected without extraction.
struct ExplorerListing
{
    path:          String
    entries:       Array!{ExplorerEntry}
    archive:       Viewers.Archive.Zip
    isArchive:     bool
    isFileStore:   bool
    fileStorePath: Array!{ExplorerFileStoreBreadcrumb}
}

impl ExplorerListing
{
    func load(path: string,
              pool: maybe *Viewers.Archive.PreviewPool = null,
              catalog: maybe *FileStore.Catalog = null,
              virtualFolder: string = "")->ExplorerListing fail
    {
        var result: #returntype
        result.path = try Path.absolute(path)
        Path.normalize(ref result.path)
        if catalog
        {
            result.isFileStore = true
            var parentId: Guid128
            if virtualFolder.count and not Guid128.tryParse(virtualFolder, ref parentId)
            {
                fail Errors.InvalidFormatError{"File Store virtual folder identity is invalid"}
            }

            result.fileStorePath = try fileStoreBreadcrumbs(catalog, parentId)
            result.entries       = try loadFileStoreFolder(catalog, parentId)
        }
        else if Directory.exists(path)
        {
            let files = try Directory.enumerate(path, {})
            for ref file in files where not explorerTemporaryPeer(file.fullName)
            {
                with var entry: ExplorerEntry
                {
                    .name          = Path.fileName(file.fullName) orelse file.fullName.toString()
                    .path          = file.fullName
                    .size          = file.size
                    .creationStamp = Hash.hash64(file.creationTime)
                    .modifiedStamp = Hash.hash64(file.lastWriteTime)
                    .directory     = file.isDirectory()
                    .modified      = file.lastWriteTime.toString(.DateTimeIsoHm)
                    .when          = file.lastWriteTime.toLocal()
                    .created       = file.creationTime.toString(.DateTimeIsoHm)
                    .accessed      = file.lastAccessTime.toString(.DateTimeIsoHm)
                    .createdWhen   = file.creationTime.toLocal()
                    .accessedWhen  = file.lastAccessTime.toLocal()
                    .attributes    = cast(u64, file.attributes)
                }

                result.entries.add(#move entry)
            }

            // What a cell shows of a file is read for a bounded number of them.
            var probed = 0_u64
            for ref entry in result.entries where not entry.directory and probed < 256
            {
                if Swag.isCancelled()
                {
                    break
                }

                if probeEntry(entry)
                {
                    probed += 1
                }
            }

            // A folder says how many items it holds; past a few dozen folders, counting them all
            // would keep a slow share waiting, and the count is left out.
            var counted = 0_u64
            for ref entry in result.entries where entry.directory and counted < 64
            {
                counted += 1
                let inside = catch Directory.enumerate(entry.path, {}) orelse {}
                entry.children = inside.count
                var tracks = 0_u64
                var first: String
                for ref file in inside where not file.isDirectory() and albumAudio(file.fullName)
                {
                    tracks += 1
                    if first.isEmpty()
                    {
                        first = file.fullName
                    }
                }

                if tracks and tracks * 2 >= inside.count
                {
                    entry.albumTrack = #move first
                    let tags = SoundTags.read(entry.albumTrack)
                    entry.music = localMusicSummary(ref tags)
                    if entry.music.title.isEmpty()
                    {
                        entry.music.title = entry.name
                    }
                }
            }
        }
        else
        {
            result.archive   = try Viewers.Archive.Zip.loadForPreview(path, pool)
            result.isArchive = true
        }

        return result
    }

    mtd children(folder: string)->Array!{ExplorerEntry}
    {
        if not .isArchive
        {
            return .entries
        }

        // A recorded TAR directory keeps its own date. Other archive folders use their latest member.
        var result:  #returntype
        var folders: HashTable!{String, u64}
        var latest:  Array!{Time.DateTime}
        for ref entry, index in .archive.entries where Utf8.startsWith(entry.path, folder)
        {
            let relative = entry.path.toString()[folder.count to]
            if not relative.count
            {
                continue
            }

            let slash = Utf8.indexOf(relative, "/")
            if slash != Swag.U64.Max or entry.isDirectory
            {
                let name = String.from(slash != Swag.U64.Max ? relative[0 until slash] : relative)
                if name.isEmpty()
                {
                    continue
                }

                let recorded = entry.isDirectory and (slash == Swag.U64.Max or slash + 1 == relative.count)
                let found    = folders.tryFind(name)
                if found
                {
                    if recorded and result[found.value].archiveIndex == Swag.U64.Max
                    {
                        result[found.value].archiveIndex = index
                    }

                    if entry.modified > latest[found.value]
                    {
                        latest[found.value] = entry.modified
                    }

                    continue
                }

                folders.add(name, result.count)
                latest.add(entry.modified)
                var path = String.from(folder)
                path += name
                path += '/'_u8
                result.add({name: name, path: #move path, directory: true,
                            archiveIndex: recorded ? index : Swag.U64.Max})
            }
            else
            {
                result.add({name: relative, path: entry.path, size: entry.uncompressedSize,
                            archiveLink: entry.isLink(), archiveIndex: index})
                latest.add(entry.modified)
            }
        }

        for ref entry, index in result
        {
            let recordedTar = entry.archiveIndex < .archive.entries.count and .archive.entries[entry.archiveIndex].isTar
            let modified    = recordedTar and entry.directory ? .archive.entries[entry.archiveIndex].modified : latest[index]
            if modified.year
            {
                entry.modified      = modified.toString(recordedTar ? .DateTimeIso : .DateTimeIsoHm)
                entry.when          = modified
                entry.modifiedStamp = Hash.hash64(modified)
            }
        }

        return result
    }
}

private func loadFileStoreFolder(catalog: *FileStore.Catalog, parentId: Guid128)->Array!{ExplorerEntry} fail
{
    var result: Array!{ExplorerEntry}
    let children = try catalog.listFolder(parentId)
    for child in children
    {
        var entry: ExplorerEntry
        entry.name = child.name
        entry.fileStoreText = child.name
        if child.isFolder
        {
            entry.directory   = true
            entry.fileStoreId = child.id
            entry.path        = child.id.toString()
        }
        else
        {
            entry.fileStoreId = child.id
            entry.path        = try FileStore.itemPath(catalog.root.toString(), child.id)
            let indexed = catalog.find(child.id)
            if indexed
            {
                for tag in indexed.info.tags
                {
                    entry.fileStoreText += " "
                    entry.fileStoreText += deref tag
                }

                for property in indexed.info.properties
                {
                    entry.fileStoreText += " "
                    entry.fileStoreText += property.name
                    entry.fileStoreText += " "
                    switch property.kind
                    {
                    case FileStore.PropertyText:     entry.fileStoreText += property.textValue
                    case FileStore.PropertySigned:   entry.fileStoreText += Format.toString("%", property.signedValue)
                    case FileStore.PropertyUnsigned: entry.fileStoreText += Format.toString("%", property.unsignedValue)
                    case FileStore.PropertyFloat:    entry.fileStoreText += Format.toString("%", property.floatValue)
                    case FileStore.PropertyBoolean:  entry.fileStoreText += property.booleanValue ? "true" : "false"
                    }
                }
            }
        }

        result.add(#move entry)
    }

    return result
}

private func fileStoreBreadcrumbs(catalog: *FileStore.Catalog,
                                  parentId: Guid128)->Array!{ExplorerFileStoreBreadcrumb} fail
{
    var result: Array!{ExplorerFileStoreBreadcrumb}
    var current = parentId
    for var depth = 0_u64; depth <= catalog.count; depth += 1
    {
        if current.isNull()
        {
            return result
        }

        let entry = catalog.find(current)
        if not entry or not entry.info.isFolder
        {
            fail Errors.InvalidFormatError{"File Store folder identity is absent from the catalogue"}
        }

        result.add({id: current, name: entry.info.name})
        current = entry.info.parentId
    }

    fail Errors.InvalidFormatError{"File Store folder ancestry contains a cycle"}
}

func findFileStoreRoot(path: string)->String fail
{
    if not Directory.exists(path)
    {
        return ""
    }

    var current = try Path.absolute(path)
    Path.normalize(ref current)
    while current.count
    {
        let database = Path.combine(current, FileStore.DatabaseFileName)
        let objects  = Path.combine(current, "objects")
        if File.exists(database) and Directory.exists(objects)
        {
            return current
        }

        let parent = Path.directoryName(current) orelse ""
        if not parent.count or parent == current
        {
            break
        }

        current = parent
    }

    return ""
}
