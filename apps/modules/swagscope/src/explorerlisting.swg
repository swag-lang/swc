#global internal

using Core, Pixel, Gui, Audio, Video

// Swag writes these temporary peers before atomically publishing a finished file.
func explorerTemporaryPeer(path: string)->bool =>
    File.isStagedPath(path) or Utf8.startsWith(Path.fileName(path) orelse "", ".swag-clipboard-")

// What the name of a file says of it. The listing asks this of every row at each key of its filter,
// so the name is read once.
struct ExplorerNameFacts
{
    read:   bool
    plugin: u64 = Swag.U64.Max     // The viewer the name selects, or `U64.Max` when it selects none.
    icon:   ThemeIcons
    media:  bool     // A film or a piece of music with online or tagged facts.
    probe:  u64      // The largest file [[probeEntry]] reads under this name, or zero when it reads none.
}

// One immediate child of a filesystem or archive location.
struct ExplorerEntry
{
    name:           String
    path:           String
    location:       String     // The folder of a search result, written from where the search began.
    size:           u64
    folderSize:     ExplorerFolderSize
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
    converted:      bool       // Written when it is opened: `size` is zero, because nothing knows it yet.
    albumTrack:     String     // First direct audio file when this folder is an album.
    archiveIndex:   u64 = Swag.U64.Max
    texture:        Texture
    previewStart:   f32 = -1     // Grid animation time when this preview was published.
    framing:        ThumbnailFraming
    previewReader:  String
    previewFailure: ThumbnailFailure
    duration:       u64                    // Seconds of a time-based medium, from its thumbnail; zero for anything else.
    children:       u64 = Swag.U64.Max     // Items a folder holds, when they were counted.
    archiveItems:   u64                    // Items a folder of an archive holds, counted with the listing.
    fileStoreId:    Guid128                // GUID of an indexed File Store item, or null for a native item.
    fileStoreText:  String                 // Searchable metadata copied from the File Store index.
    nameFacts:      ExplorerNameFacts      // Read by [[readName]], on the listing worker when there is one.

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

    // What the specimen of a file without a picture is filled with, read the same way: the title
    // and author a document, book or page gives itself, a presentation's slides, a notebook's
    // cells, a score's tracks and first notes, and the first bytes of a file nothing else reads.
    // `excerpt` carries the lines a specimen quotes: rows of a table split by tabs, the names an
    // archive holds, the sheets of a workbook, a first caption.
    slides:        u64
    cells:         u64
    tracks:        u64
    media:         ExplorerMedia     // Film, music and folder picture, for the entries that have them.
    technical:     MediaInfoData     // Readings carried by a decoded thumbnail, when available.
    attempted:     bool
    timed:         bool                    // The Details column read the duration, found or not.
    onlinePending: bool
    awaitingPool:  bool     // A busy archive pool refused the preview, which is asked for again.
}

struct ExplorerFileStoreBreadcrumb
{
    id:   Guid128
    name: String
}

impl ExplorerEntry
{
    mtd const movie()->*const MovieSummary => ref .media.read().movie

    mtd const music()->*const MusicSummary => ref .media.read().music

    mtd const mosaic()->*const FolderMosaic => ref .media.read().mosaic

    mtd const viewerFileName()->string => .fileStoreId.isNull() ? .path.toString() : .name.toString()

    // Returns what the name of this file says of it, reading the name the first time.
    mtd readName(plugins: *const ViewerPluginRegistry)->*const ExplorerNameFacts
    {
        let facts = ref .nameFacts
        if not facts.read
        {
            var plugin: u64
            facts.read   = true
            facts.plugin = plugins.namePlugin(.viewerFileName(), ref plugin) ? plugin : Swag.U64.Max
            facts.icon   = Theme.fileIcon(.name)
            facts.media  = albumAudio(.name) or Reader.canOpen(.name)
            facts.probe  = probeSizeLimit(.name)
        }

        return facts
    }

    // Hidden by its attribute, or by the leading dot of its name.
    mtd const isHidden()->bool => explorerHiddenName(.name, .attributes)

    mtd const sizeText()->String
    {
        if .converted
        {
            return {}
        }

        if not .directory
        {
            return displaySize(.size)
        }

        if .folderSize.complete
        {
            return displaySize(.folderSize.bytes)
        }

        return .folderSize.bytes ? Format.toString("≥ %", displaySize(.folderSize.bytes)) : String{}
    }

    mtd const sameListingState(other: *const ExplorerEntry)->bool =>
        .path == other.path and
        .size == other.size and
        .modifiedStamp == other.modifiedStamp and
        .creationStamp == other.creationStamp and
        .attributes == other.attributes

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

    // Returns the member of `archive` this entry lists, or null for a folder it does not record.
    mtd const archiveMember(archive: *const Viewers.Archive.Zip)->maybe *const Viewers.Archive.ZipEntry
        where result from archive =>
            .archiveIndex < archive.entries.count ? ref archive.entries[.archiveIndex] : null
}

// What a sort reads of one entry, prepared once however often the entry is compared.
private struct ExplorerSortKey
{
    position:  u64
    directory: bool
    rank:      u64            // The value of a column that orders by a number.
    field:     Array!{u8}     // The key of a column that orders by its text.
    name:      Array!{u8}
    member:    maybe *const Viewers.Archive.ZipEntry
}

private impl ExplorerSortKey
{
    func create(entry: *const ExplorerEntry, position: u64, column: u32, archive: maybe *const Viewers.Archive.Zip)->ExplorerSortKey
    {
        with var result: #returntype
        {
            .position  = position
            .directory = entry.directory
            .name      = Latin1.naturalSortKey(entry.name, ignoreCase: true)

            switch column
            {
            case 1:
                .field = Latin1.naturalSortKey(entryExtension(entry.name) orelse "", ignoreCase: true)

            case 2:
                .rank = entry.directory ? entry.folderSize.bytes : entry.size

            case 3:
                .field = Latin1.naturalSortKey(entry.modified)

            case 5:
                .field = Latin1.naturalSortKey(entry.created)

            case 6:
                .field = Latin1.naturalSortKey(entry.accessed)

            case 7:
                .rank = entry.attributes

            case 8:
                .rank = cast(u64, entry.width) * cast(u64, entry.height)

            case 9:
                .rank = entry.lines

            case 10:
                .field = Latin1.naturalSortKey(entry.location, ignoreCase: true)

            case 11, 12, 13:
                if archive
                {
                    .member = entry.archiveMember(archive)
                }
            }
        }

        return result
    }

    mtd const compare(other: *const ExplorerSortKey, column: u32, descending: bool)->s32
    {
        if .directory != other.directory
        {
            return .directory ? -1 : 1
        }

        var order = .rank <=> other.rank
        if order == 0
        {
            order = Latin1.compare(.field.toSlice(), other.field.toSlice())
        }

        if order == 0 and (.member or other.member)
        {
            order = Viewers.Archive.compareMembers(.member, other.member, SortColumnValues[column])
        }

        if order == 0
        {
            order = Latin1.compare(.name.toSlice(), other.name.toSlice())
        }

        return descending ? -order : order
    }
}

// Returns the positions of `entries` in the order of `column`: folders first, then the field, then
// the natural order of names. The columns of an archive read the members of `archive`; without it
// they order by name.
func explorerSortOrder(entries: [..] const ExplorerEntry,
                       column: u32,
                       descending: bool,
                       archive: maybe *const Viewers.Archive.Zip = null)->Array!{u64}
{
    var keys: Array!{ExplorerSortKey}
    keys.reserve(entries.count)
    for ref entry, position in entries
    {
        keys.add(ExplorerSortKey.create(entry, position, column, archive))
    }

    keys.sort(func|column, descending|(a, b)->s32 => a.compare(ref b, column, descending))

    var result: #returntype
    result.reserve(keys.count)
    for ref key in keys
    {
        result.add(key.position)
    }

    return result
}

// Puts `entries` themselves in the order [[explorerSortOrder]] returns.
func sortExplorerEntries(entries: [..] ExplorerEntry,
                         column: u32,
                         descending: bool,
                         archive: maybe *const Viewers.Archive.Zip = null)
{
    var order  = explorerSortOrder(entries, column, descending, archive)
    let buffer = entries.buffer

    // Each cycle of the order moves its entries into place around one lifted out. A position that
    // already holds its entry names itself.
    for start in order.count where order[start] != start
    {
        var lifted = #relocate buffer[start]
        var hole   = start
        while order[hole] != start
        {
            let next = order[hole]
            buffer[hole] = #relocate buffer[next]
            order[hole]  = hole
            hole         = next
        }

        buffer[hole] = #relocate lifted
        order[hole]  = hole
    }
}

// The extensions whose content a cell of the mixed board draws, compared without case.
private const ProbeCodeExtensions     = [".swg", ".swgs", ".c", ".cpp", ".h", ".hpp", ".cs", ".js", ".ts", ".py", ".rs", ".go", ".java", ".json", ".xml", ".css", ".sh", ".lua", ".toml", ".yaml", ".yml", ".ini", ".cfg", ".conf", ".properties", ".txt"]
private const ProbeImageExtensions    = [".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tga", ".webp", ".qoi", ".ico", ".icns"]
private const ProbeMarkdownExtensions = [".md", ".markdown"]
private const ProbeFontExtensions     = [".ttf", ".otf"]
private const ProbeOfficeExtensions   = [".docx", ".docm", ".dotx", ".dotm", ".xlsx", ".xlsm", ".xltx", ".xltm", ".pptx", ".odt", ".ods", ".odp", ".odg", ".ott", ".ots", ".otp", ".otg"]
private const ProbeTableExtensions    = [".csv", ".tsv", ".tab"]
private const ProbeArchiveExtensions  = [".tar", ".7z", ".rar", ".cab", ".iso", ".cpio", ".deb"]

// The most a probe reads of a file it reads whole, such as a score or a notebook.
private const ProbeWholeLimit = 8 * 1024 * 1024_u64

// The first bytes the specimen of an unread file shows.

// The names an archive's specimen shows, folders first.

// Returns the extension of an entry name with its '.', or null when the name has none.
//
// A name read from an archive or another system can be one that no local path accepts, so this
// takes any text where [[Core.Path.extension]] requires a valid path.
func entryExtension(name: string)->maybe string
{
    for index in reversed(name.count)
    {
        switch name[index]
        {
        case '.': return name[index to]
        case '/', '\\', ':': return null
        }
    }

    return null
}

// Reports whether `extension` matches one of `list`, ignoring ASCII case.
private func probeKind(extension: string, list: [..] const string)->bool
{
    for one in list where Utf8.compare(extension, one, .Latin1NoCase) == 0
    {
        return true
    }

    return false
}

// Reports whether `extension` names a picture, without allocating a lowercased copy.
private func probeImageExtension(extension: string)->bool
{
    for candidate in ProbeImageExtensions where Utf8.compare(extension, candidate, .Latin1NoCase) == 0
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

// Returns the largest file [[probeEntry]] reads under `name`, or zero when it reads none.
private func probeSizeLimit(name: string)->u64
{
    let extension = entryExtension(name) orelse ""
    if probeKind(extension, ProbeArchiveExtensions)
    {
        return ProbeWholeLimit
    }

    let probed = probeKind(extension, [".mp3", ".flac", ".pdf", ".zip", ".cbz", ".cbr", ".mid", ".midi", ".ipynb"]) or
                 probeKind(extension, ProbeImageExtensions) or
                 probeKind(extension, ProbeMarkdownExtensions) or
                 probeKind(extension, ProbeCodeExtensions) or
                 probeKind(extension, ProbeOfficeExtensions) or
                 probeKind(extension, ProbeTableExtensions) or
                 probeKind(extension, ProbeFontExtensions)
    return probed ? Swag.U64.Max : 0
}

// Reads what a cell shows of `entry` and the facts written under it. Returns whether the file
// was one it reads.
func probeEntry(entry: *ExplorerEntry)->bool
{
    let name         = entry.name.toString()
    let rawExtension = entryExtension(name) orelse ""
    let audio        = Utf8.compare(rawExtension, ".mp3", .Latin1NoCase) == 0 or
                       Utf8.compare(rawExtension, ".flac", .Latin1NoCase) == 0
    if audio
    {
        let tags = SoundTags.read(entry.path)
        entry.media.setMusic(localMusicSummary(ref tags))
        return true
    }

    if probeImageExtension(rawExtension)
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

    if Utf8.compare(rawExtension, ".pdf", .Latin1NoCase) == 0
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

    let markdown = probeKind(rawExtension, ProbeMarkdownExtensions)
    if markdown or probeKind(rawExtension, ProbeCodeExtensions)
    {
        catch
        {
            let excerpt = try Viewer.readTextPrefix(entry.path, 1024 * 1024)
            let text    = excerpt.toString()
            var lines, sections: u64
            var start   = 0_u64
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

    let extension = Path.lowercaseExtension(name)

    // An archive holds files; its directory says how many without unpacking any.
    if extension == ".zip" or (entry.size <= ProbeWholeLimit and probeKind(extension, ProbeArchiveExtensions))
    {
        catch
        {
            let zip = try Viewers.Archive.Zip.load(entry.path)
            for ref member in zip.entries where not member.isDirectory
            {
                entry.members += 1
            }
        }

        return true
    }

    if probeKind(extension, ProbeOfficeExtensions)
    {
        probeOffice(entry)
        return true
    }

    if extension == ".cbz" or extension == ".cbr"
    {
        // A comic is as long as the pictures it holds; its directory says so without decoding one.
        catch
        {
            let zip = try Viewers.Archive.Zip.load(entry.path)
            for ref member in zip.entries where not member.isDirectory and
                                                not Viewers.Comic.isMacMetadata(member.path) and
                                                probeImageExtension(entryExtension(member.path) orelse "")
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

    if extension == ".ipynb"
    {
        // A notebook is a JSON document; each cell declares its type once.
        if entry.size <= ProbeWholeLimit
        {
            catch
            {
                let text = try Viewer.readTextPrefix(entry.path, ProbeWholeLimit)
                var at   = 0_u64
                for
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
        probeTable(entry)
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

    return false
}

// Reads the page or slide count recorded in an office package.
private func probeOffice(entry: *ExplorerEntry)
{
    let zip        = catch Viewers.Archive.Zip.load(entry.path)
    {
        return
    }
    let properties = Viewers.Package.DocumentProperties.read(entry.path, ref zip)
    entry.pages  = properties.pages
    entry.slides = properties.slides
}

// Reads the track count and duration of a score.
private func probeScore(entry: *ExplorerEntry)
{
    if entry.size > 256 * 1024
    {
        return
    }

    let score = catch Viewers.Midi.loadDocument(entry.path)
    {
        return
    }
    entry.tracks   = score.tracks.count
    entry.duration = cast(u64, score.durationSeconds + 0.5)
}

// Counts the line breaks in the resident table prefix.
private func probeTable(entry: *ExplorerEntry)
{
    let source = catch Viewer.readTextPrefix(entry.path, 1024 * 1024)
    {
        return
    }
    for value in source.toString() where value == '\n'
    {
        entry.lines += 1
    }
}

// Returns the entry a listing or a search shows for one file or folder of the file system.
func explorerFileEntry(file: *const File.FileInfo)->ExplorerEntry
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

    return entry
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
    // Whether the page shows what a document holds, rather than an archive or a folder.
    mtd const showsContents()->bool => .isArchive and .archive.contents != .None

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
            result.entries.reserve(files.count)
            for ref file in files where not explorerTemporaryPeer(file.fullName)
            {
                result.entries.add(explorerFileEntry(file))
            }
        }
        else
        {
            result.archive   = try Viewers.Archive.loadContents(path, pool)
            result.isArchive = true
        }

        return result
    }

    // Whether the member `relative` adds an item to the folder whose content starts at `start`: a
    // file directly in it, or a folder that no earlier member of `seen` went through.
    private func countsAsItem(relative: string, start: u64, directory: bool, seen: *HashSet!{string})->bool
    {
        let inside = relative[start to]
        if not inside.count
        {
            return false
        }

        let slash = Utf8.indexOf(inside, "/")
        if slash == Swag.U64.Max and not directory
        {
            return true
        }

        let folder = slash == Swag.U64.Max ? relative : relative[0 until start + slash]
        if slash == 0 or seen.contains(folder)
        {
            return false
        }

        seen.add(folder)
        return true
    }

    // Lists what `folder` holds. Each folder of an archive comes with the count of its own items,
    // as listing it in turn would find: this pass over the members sees them all.
    mtd const children(folder: string)->Array!{ExplorerEntry}
    {
        if not .isArchive
        {
            return .entries
        }

        // A recorded TAR directory keeps its own date. Other archive folders use their latest member.
        var result:  #returntype
        var folders: HashTable!{String, u64}
        var latest:  Array!{Time.DateTime}
        var nested:  HashSet!{string}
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
                }
                else
                {
                    var path = String.from(folder)
                    path += name
                    path += '/'_u8
                    folders.add(name, result.count)
                    latest.add(entry.modified)
                    result.add({name: name, path: #move path, directory: true,
                                archiveIndex: recorded ? index : Swag.U64.Max})
                }

                let holder = found ? found.value : result.count - 1
                if slash != Swag.U64.Max and countsAsItem(relative, slash + 1, entry.isDirectory, ref nested)
                {
                    result[holder].archiveItems += 1
                }
            }
            else
            {
                result.add({name: relative, path: entry.path, size: entry.converted ? 0 : entry.uncompressedSize,
                            converted: entry.converted, archiveLink: entry.isLink(), archiveIndex: index})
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
