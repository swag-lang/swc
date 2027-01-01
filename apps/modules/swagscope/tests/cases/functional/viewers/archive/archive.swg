#global private

using Core, Pixel, Gui, Viewers

// Extraction owns a formatted worker failure after the task's caught error has been released.
#test
{
    var operation: Archive.ZipEntryExtract
    var entry:     Archive.ZipEntry
    entry.method = 99
    let destination = Testing.tempFilePath("scope-extract-failure-", ".bin")
    defer discard catch File.delete(destination)
    operation.start("unused.zip", ref entry, destination)
    operation.task.wait()
    let failure = operation.finish()
    Swag.require(failure == failureShape(appStrings().ui_FailureUnsupported, Format.toString(Archive.texts().err_Method, 99)))
    Swag.require(not File.exists(destination))

    entry.method = 100
    operation.start("unused.zip", ref entry, destination)
    operation.task.wait()
    let replacement = operation.finish()
    Swag.require(replacement == failureShape(appStrings().ui_FailureUnsupported, Format.toString(Archive.texts().err_Method, 100)))
    Swag.require(failure == failureShape(appStrings().ui_FailureUnsupported, Format.toString(Archive.texts().err_Method, 99)))
}

func buildZipFixture()->Array!{u8}
{
    var entries: [2] ZipFixtureEntry
    entries[0].name = "docs/readme.txt"
    entries[0].plain.add("Archive preview through the text viewer.\n")
    entries[0].packed = entries[0].plain

    entries[1].name = "data/json/sample.json"
    entries[1].plain.add("{\"answer\": 42}\n")
    entries[1].method = 8
    var deflater: Compress.Deflate
    deflater.init(.BestSpeed, flags: .Zero)
    expect deflater.compress(ref entries[1].packed, entries[1].plain.toSlice())

    return buildZipEntries(entries[0 until entries.count])
}

func writeZipFixture()->String
{
    let path = Gui.Testing.tempFilePath("scope-archive-", ".zip")
    discard expect File.writeAllBytes(path, buildZipFixture().toSlice())
    return path
}

// Archive member actions open that member through the ordinary reader.
#test
{
    let path = writeZipFixture()
    defer discard catch File.delete(path)
    var host: Testing.HeadlessHost
    host.setup(920, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(path)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.navigate(path, "docs/")
    completeExplorer(ref host, explorer)
    Swag.require(explorer.shown.count == 1 and explorer.entries[explorer.shown[0]].name == "readme.txt")

    var handled: bool
    host.app.sigFrame += func|host = ref host, ref handled|(_)
    {
        if let menu = host.capturedPopupMenu() where not handled
        {
            let expected = [ViewerCommands.OpenChosen, ViewerCommands.OpenDefault, ViewerCommands.OpenWith,
                            ViewerCommands.RevealArchive, ViewerCommands.CopyPath, ViewerCommands.CopyName, ViewerCommands.ExtractChosen]
            var index: u64
            for item in menu.items where item and item.id and not item.separator
            {
                Swag.require(index < expected.count and item.id == expected[index] and not item.disabled)
                index += 1
            }

            Swag.require(index == expected.count)
            handled = true
            Swag.require(host.clickPopupMenuItem(ViewerCommands.OpenChosen))
        }
    }

    explorer.showEntryMenu(0, explorer.surfaceRect().center())
    host.app.sigFrame.clear()
    Swag.require(handled)
    host.pump()
    completeArchiveMemberOpen(ref host, explorer)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView and not window.isExploring())
    Swag.require(window.logicalFile() == Format.toString("%/docs/readme.txt", path))
    Swag.require((expect File.readAllText(window.currentFile)) == "Archive preview through the text viewer.\n")
}

func buildZipLinkFixture()->Array!{u8}
{
    var entries: [3] ZipFixtureEntry
    entries[0].name       = "README.md"
    entries[0].creator    = 3
    entries[0].attributes = 0xA1FF0000
    entries[0].plain.add("docs/readme.txt")
    entries[0].packed = entries[0].plain

    entries[1].name = "docs/"
    entries[2].name = "docs/readme.txt"
    entries[2].plain.add("Ordinary archive content.\n")
    entries[2].packed = entries[2].plain
    return buildZipEntries(entries[0 until entries.count])
}

// Embedded SVG, PDF and RTF use their normal readers without a filesystem entry.
#test
{
    var entries: [3] ZipFixtureEntry
    entries[0].name = "art.svg"
    entries[0].plain.add("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"18\" height=\"12\"><rect width=\"18\" height=\"12\" fill=\"red\"/></svg>")
    entries[0].packed = entries[0].plain
    entries[1].name   = "note.rtf"
    entries[1].plain.add("{\\rtf1\\ansi Embedded note}")
    entries[1].packed = entries[1].plain
    entries[2].name   = "pages.pdf"
    entries[2].plain  = expect File.readAllBytes(scopeTestFixturePath("pdf/sample.pdf"))
    entries[2].packed = entries[2].plain
    let path = Gui.Testing.tempFilePath("scope-archive-content-", ".zip")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())

    var host: Testing.HeadlessHost
    host.setup(920, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(path)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    for ref entry in entries
    {
        var index = Swag.U64.Max
        for ref candidate, position in explorer.entries where candidate.name == entry.name
        {
            index = position
            break
        }

        Swag.require(index != Swag.U64.Max)
        openArchiveMember(ref host, explorer, index)
        completeQueuedViewerFile(ref host, window)
        let opened = expect File.readAllBytes(window.currentFile)
        Swag.require(Slice.equals(opened.toSlice(), entry.plain.toSlice()))
        Swag.require(window.logicalFile() == Format.toString("%/%", path, entry.name))
        Swag.require(not Directory.exists(unwrap Path.directoryName(window.currentFile)))
        if entry.name == "art.svg"
        {
            Swag.require(window.currentView is Picture.Panel)
            let picture = assume cast(*Picture.Panel, window.currentView)
            Swag.require(picture.failure.kind == .None and picture.facts.width == "18")
        }
        else if entry.name == "note.rtf"
        {
            Swag.require(window.currentView is Rtf.Panel)
            let note = assume cast(*Rtf.Panel, window.currentView)
            Swag.require(Utf8.contains(note.document.html, "Embedded note"))
        }
        else
        {
            Swag.require(window.currentView is PdfDocument.Panel)
            let pdf = assume cast(*PdfDocument.Panel, window.currentView)
            Swag.require(pdf.pdfView.pageCount() != 0)
        }

        window.openExplorer(path)
        completeExplorer(ref host, explorer)
    }
}

// The tab command opens the targeted member without replacing the archive tab.
#test
{
    let path = writeZipFixture()
    defer discard catch File.delete(path)
    var host: Testing.HeadlessHost
    host.setup(920, 680)
    defer host.shutdown()
    let workspace     = ViewerWorkspace.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let archiveWindow = workspace.primary
    archiveWindow.openExplorer(path)
    let archive = unwrap archiveWindow.explorer
    completeExplorer(ref host, archive)
    archive.navigate(path, "docs/")
    completeExplorer(ref host, archive)

    var clicked: bool
    host.app.sigFrame += func|host = ref host, ref clicked|(_)
    {
        if host.capturedPopupMenu() and not clicked
        {
            clicked = host.clickPopupMenuItem(TabCommands.OpenItem)
            Swag.require(clicked)
        }
    }

    archive.showEntryMenu(0, archive.surfaceRect().center())
    host.app.sigFrame.clear()
    host.pump()
    Swag.require(clicked)
    Swag.require(workspace.scenes.count == 2)
    Swag.require(archiveWindow.explorerActive)
    let document    = workspace.activeDocument()
    let destination = unwrap document.explorer
    completeExplorer(ref host, destination)
    completeArchiveMemberOpen(ref host, destination)
    completeQueuedViewerFile(ref host, document)

    Swag.require(document != archiveWindow and document.logicalFile() == Format.toString("%/docs/readme.txt", path))
    Swag.require(archive.listing.path == path and archive.folder == "docs/")
    workspace.selectScene(0)
    workspace.selectScene(1)
    Swag.require(workspace.activeDocument() == document and not document.isExploring())
    document.runFileAction(TabCommands.OpenItem, document.currentFile)
    let another       = workspace.activeDocument()
    let anotherSource = unwrap another.explorer
    completeExplorer(ref host, anotherSource)
    completeArchiveMemberOpen(ref host, anotherSource)
    completeQueuedViewerFile(ref host, another)
    Swag.require(workspace.scenes.count == 3 and another.logicalFile() == document.logicalFile())
}

private struct ArchiveFailureCapture
{
    kind:   Viewer.FailureKind
    detail: String
}

private func captureArchiveFailureDiagnostic(wnd: *Wnd, diagnostic: *const Viewer.FailureDiagnostic)
{
    let captured = cast(*ArchiveFailureCapture, unwrap wnd.userData)
    captured.kind   = diagnostic.kind
    captured.detail = diagnostic.detail
}

// The recorded target has its own verified bytes. A file reader must never receive it as content.
#test
{
    let path = Testing.tempFilePath("scope-archive-link-bytes-", ".zip")
    defer discard catch File.delete(path)
    var bytes = buildZipLinkFixture()
    discard expect File.writeAllBytes(path, bytes.toSlice())
    let archive = expect Archive.Zip.load(path)
    let member  = unwrap archive.tryFindEntry("README.md")
    Swag.require(member.linkKind == .Symbolic and not member.isDirectory)
    Swag.require(archive.tryFindEntry("docs")!.isDirectory)
    Swag.require(not archive.tryFindEntry("docs/readme.txt")!.isLink())

    var range: Archive.MemberRange
    let target = expect Archive.Zip.loadLinkTarget(path, member, ref range)
    Swag.require(target == "docs/readme.txt")
    Swag.require(range.known and range.offset == 39 and range.length == 15)

    var readError: Swag.Error
    discard catch Archive.Zip.loadEntry(path, member) into readError
    Swag.require(readError.value() is Errors.UnsupportedFormatError)

    let output = Testing.tempFilePath("scope-archive-link-output-", ".md")
    defer discard catch File.delete(output)
    var extractError: Swag.Error
    catch Archive.Zip.extractEntry(path, member, output) into extractError
    Swag.require(extractError.value() is Errors.UnsupportedFormatError and not File.exists(output))

    bytes[range.offset] ^= 1
    discard expect File.writeAllBytes(path, bytes.toSlice())
    var checksumError: Swag.Error
    discard catch Archive.Zip.loadLinkTarget(path, member) into checksumError
    Swag.require(checksumError.value() is Errors.InvalidFormatError)
}

// Activating a ZIP link shows metadata in Explorer, leaving the ordinary file openable and
// extractable. Bulk extraction skips the link and still writes the ordinary sibling.
#test
{
    let path = Testing.tempFilePath("scope-archive-link-view-", ".zip")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipLinkFixture().toSlice())

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(path)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    Swag.require(explorer.entries.count == 2 and explorer.entries[0].directory)
    Swag.require(explorer.entries[1].archiveLink and explorer.entries[1].name == "README.md")
    Swag.require(explorer.entryIcon(1).index == cast(s32, ThemeIcons.Link))

    explorer.activate(1)
    completeInformation(ref host, window)
    let sheet   = window.infoSheet.text()
    let strings = Archive.texts()
    Swag.require(window.infoSheet.isLocallyVisible())
    Swag.require(Utf8.contains(sheet, strings.ui_SymbolicLink) and Utf8.contains(sheet, strings.ui_LinkTarget))
    Swag.require(Utf8.contains(sheet, "README.md") and Utf8.contains(sheet, "docs/readme.txt"))
    Swag.require(Utf8.contains(sheet, "[39, 54)") and Utf8.contains(sheet, "CRC-32"))
    Swag.require(window.currentFile.isEmpty() and
                 window.pendingFile.isEmpty() and
                 explorer.temporaryFiles.isEmpty())

    let output = Testing.tempFilePath("scope-archive-link-extract-", "")
    defer discard catch Directory.delete(output, recurse: true)
    explorer.extractTo(output, all: true)
    explorer.extraction.task.wait()
    host.pump()
    Swag.require(explorer.extraction.linksSkipped == 1 and explorer.extraction.written == 1)
    Swag.require(explorer.extraction.error.isEmpty() and not File.exists(Path.combine(output, "README.md")))
    Swag.require((expect File.readAllText(Path.combine(output, "docs", "readme.txt"))) == "Ordinary archive content.\n")

    explorer.activate(0)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.entries.count == 1 and not explorer.entries[0].archiveLink)
    openArchiveMember(ref host, explorer, 0)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.isArchivePreview())
    Swag.require((expect File.readAllText(window.currentFile)) == "Ordinary archive content.\n")
}

// The archive listing and its information sheet use saved member facts before preview or extraction.
#test
{
    var entries: [4] ZipFixtureEntry
    entries[0].name       = ".ci.sh"
    entries[0].method     = 8
    entries[0].creator    = 3
    entries[0].attributes = 0x81ED0000
    for _ in 25
    {
        entries[0].plain.add("printf 'archive metadata fixture'\n")
    }

    var deflater: Compress.Deflate
    deflater.init(.BestSpeed, flags: .Zero)
    expect deflater.compress(ref entries[0].packed, entries[0].plain.toSlice())
    entries[1].name       = "README.md"
    entries[1].creator    = 3
    entries[1].attributes = 0xA1FF0000
    entries[1].plain.add(".ci.sh")
    entries[1].packed     = entries[1].plain
    entries[2].name       = "empty/"
    entries[2].creator    = 3
    entries[2].attributes = 0x41ED0010
    entries[3].name       = "implicit/data.bin"
    entries[3].attributes = 0x81ED0000     // MS-DOS creator does not publish POSIX mode bits.
    let path = Testing.tempFilePath("scope-archive-metadata-", ".zip")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())

    let archive = expect Archive.Zip.load(path)
    let program = unwrap archive.tryFindEntry(".ci.sh")
    Swag.require(program.uncompressedSize == entries[0].plain.count and program.compressedSize == entries[0].packed.count)
    Swag.require(Archive.memberHasPackedSize(program) and Archive.memberCompression(program, compact: true) == appStrings().explore_Deflated)
    Swag.require(Archive.memberPermissions(program) == "-rwxr-xr-x")
    let link = unwrap archive.tryFindEntry("README.md")
    Swag.require(Archive.memberPermissions(link) == "lrwxrwxrwx" and Archive.memberCompression(link, compact: true) == Archive.texts().ui_StoredShort)
    Swag.require(Archive.memberPermissions(unwrap archive.tryFindEntry("empty")) == "drwxr-xr-x")
    Swag.require(Archive.memberPermissions(unwrap archive.tryFindEntry("implicit/data.bin")).isEmpty())

    var host: Testing.HeadlessHost
    host.setup(1250, 750)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(path)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.setMode(.Details)
    window.applyLayout()
    discard host.render(window)
    let header  = explorer.archiveHeader
    let strings = Archive.texts()
    Swag.require(header.itemAt(1).name.text == strings.ui_ColPackedBytes and header.itemAt(2).name.text == strings.ui_ColRawBytes)
    Swag.require(header.itemWidthAt(4) > 0 and header.itemWidthAt(5) > 0)
    Swag.require(header.itemAt(4).name.text == strings.ui_ColMethod and header.itemAt(5).name.text == strings.ui_Permissions)

    for ref entry, index in explorer.entries
    {
        if entry.name == ".ci.sh"
        {
            explorer.selected = index
        }
        else if entry.name == "empty"
        {
            Swag.require(entry.archiveIndex < explorer.listing.archive.entries.count)
        }
        else if entry.name == "implicit"
        {
            Swag.require(entry.archiveIndex == Swag.U64.Max)
        }
    }

    Swag.require(explorer.selected < explorer.entries.count and explorer.entries[explorer.selected].name == ".ci.sh")
    explorer.showInformation()
    completeInformation(ref host, window)
    let sheet = window.infoSheet.text()
    Swag.require(Utf8.contains(sheet, "-rwxr-xr-x") and Utf8.contains(sheet, appStrings().explore_Deflated))
    Swag.require(Utf8.contains(sheet, Format.toString(strings.ui_ByteCount, program.compressedSize).toString()))
    Swag.require(Utf8.contains(sheet, Format.toString(strings.ui_ByteCount, program.uncompressedSize).toString()))
    Swag.require(explorer.temporaryFiles.isEmpty() and window.currentFile.isEmpty())
}

// Archive hierarchy sorting keeps folders ahead of files at the root and inside each folder,
// including explicit empty directories that have no child row to identify them.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)

    with let list = ListCtrl.createMultiColumns(ref host.root)
    {
        .addColumn("Name", 200)
        .addColumn("Size", 80)
        .compareLines = ref Archive.compareTreeLines
    }

    with let rootFile = list.createLine(null)
    {
        .setItem(0, "a.txt")
        .setItem(1, "1 B")
        .userData0 = cast(maybe *void, 1)
    }

    let rootFolder = list.createLine("z-folder")

    with let childFile = list.createLine(rootFolder)
    {
        .setItem(0, "a.txt")
        .setItem(1, "1 B")
        .userData0 = cast(maybe *void, 2)
    }

    let childFolder = list.createLine("z-empty", parentLine: rootFolder)

    list.sort(0, persistent: true)
    Swag.require(list.lineAt(0) == rootFolder)
    list.expand(rootFolder)
    Swag.require(list.lineAt(1) == childFolder)
    Swag.require(list.lineAt(2) == childFile)
    Swag.require(list.lineAt(3) == rootFile)

    list.sort(0, descending: true)
    Swag.require(list.lineAt(0) == rootFolder and list.lineAt(1) == childFolder)
}

// Legacy ZIP names use CP437 when the UTF-8 flag is absent.
#test
{
    const EncodedName: [8] u8 = ['c', 'a', 'f', 0x82, '.', 't', 'x', 't']
    Swag.require(Compress.Zip.decodeText(EncodedName, false) == "café.txt")
}

// ZIP discovery reads the real hierarchy and both stored and Deflate entries round-trip through
// the same bounded extractor used for previews.
#test
{
    let archiveFile = writeZipFixture()
    defer discard catch File.delete(archiveFile)

    let archive = expect Archive.Zip.load(archiveFile)
    Swag.require(archive.entries.count == 2)
    Swag.require(archive.entries[0].path == "data/json/sample.json")
    Swag.require(archive.entries[1].path == "docs/readme.txt")

    for ref entry in archive.entries
    {
        let extension = Path.extension(entry.path) orelse ".bin"
        let output    = Gui.Testing.tempFilePath("scope-archive-entry-", extension)
        defer discard catch File.delete(output)
        expect Archive.Zip.extractEntry(archiveFile, entry, output)
        let decoded = expect File.readAllBytes(output)
        if entry.path == "data/json/sample.json"
        {
            Swag.require(cast(string, decoded.toSlice()) == "{\"answer\": 42}\n")
        }
        else
        {
            Swag.require(cast(string, decoded.toSlice()) == "Archive preview through the text viewer.\n")
        }
    }
}

// The archive fixture contains only the two generated entries the preview tests exercise.
#test
{
    let path    = scopeTestFixturePath("zip/archive.zip")
    let archive = expect Archive.Zip.load(path)
    Swag.require(archive.entries.count == 2)
    var foundReadme = false
    var foundJson   = false
    for ref entry in archive.entries
    {
        let payload = expect Archive.Zip.loadEntry(path, entry)
        if entry.path == "docs/readme.txt"
        {
            foundReadme = true
            Swag.require(cast(string, payload.toSlice()) == "Archive preview through the text viewer.\n")
        }
        else if entry.path == "data/sample.json"
        {
            foundJson = true
            Swag.require(cast(string, payload.toSlice()) == "{\"answer\": 42}\n")
        }
        else
        {
            Swag.require(false, entry.path)
        }
    }

    Swag.require(foundReadme and foundJson, path)
}

// ZIP64 size, offset, and end-directory fields resolve through their extra records and trailer.
#test
{
    let archiveFile = scopeTestFixturePath("zip/zip64.zip")
    let archive     = expect Archive.Zip.load(archiveFile)
    Swag.require(archive.entries.count == 1)
    let entry = ref archive.entries[0]
    Swag.require(entry.path == "reports/zip64-summary.txt")
    Swag.require(entry.uncompressedSize == 61 and entry.compressedSize == 61)
    let output = Gui.Testing.tempFilePath("scope-zip64-entry-", ".txt")
    defer discard catch File.delete(output)
    expect Archive.Zip.extractEntry(archiveFile, entry, output)
    Swag.require((expect File.readAllText(output)) == "ZIP64 central directory and local extra fields are readable.\n")
}

// A forward-only writer uses bit 3 and a data descriptor after the compressed payload.
#test
{
    let archiveFile = scopeTestFixturePath("zip/zip-descriptor.zip")
    let archive     = expect Archive.Zip.load(archiveFile)
    Swag.require(archive.entries.count == 1)
    let entry = ref archive.entries[0]
    Swag.require(entry.path == "logs/streamed-observations.txt" and entry.flags & 8 != 0)
    let output = Gui.Testing.tempFilePath("scope-zip-descriptor-", ".txt")
    defer discard catch File.delete(output)
    expect Archive.Zip.extractEntry(archiveFile, entry, output)
    Swag.require((expect File.readAllText(output)) == "A forward-only writer records this payload before its CRC and sizes.\n")
}

// Valid UTF-8 paths survive decoding, and duplicate member names remain individually browseable.
#test
{
    let archiveFile = scopeTestFixturePath("zip/zip-unicode-duplicates.zip")
    let archive     = expect Archive.Zip.load(archiveFile)
    Swag.require(archive.entries.count == 3)
    Swag.require(archive.tryFindEntry("field notes/café-日本語.txt") != null)

    var firstCopy  = false
    var secondCopy = false
    var duplicates = 0_u64
    for ref entry in archive.entries where entry.path == "reports/repeated.txt"
    {
        duplicates += 1
        let output = Gui.Testing.tempFilePath("scope-zip-duplicate-", ".txt")
        defer discard catch File.delete(output)
        expect Archive.Zip.extractEntry(archiveFile, entry, output)
        let text = expect File.readAllText(output)
        if text == "first copy\n"
        {
            firstCopy = true
        }
        else if text == "second copy\n"
        {
            secondCopy = true
        }
    }

    Swag.require(duplicates == 2 and firstCopy and secondCopy)
}

// A generated PKZIP/ZipCrypto member is listed, then reported as unsupported before output.
#test
{
    let archiveFile = scopeTestFixturePath("zip/zipcrypto-encrypted.zip")
    let archive     = expect Archive.Zip.load(archiveFile)
    Swag.require(archive.entries.count == 1 and archive.entries[0].flags & 1 != 0)
    let output = Gui.Testing.tempFilePath("scope-zip-encrypted-", ".txt")
    defer discard catch File.delete(output)
    var error: Swag.Error
    catch Archive.Zip.extractEntry(archiveFile, ref archive.entries[0], output) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
    Swag.require(not File.exists(output))
}

// Corrupt central-directory bytes fail during discovery before an entry can be previewed.
#test
{
    var error: Swag.Error
    discard catch Archive.Zip.load(scopeTestFixturePath("zip/zip-damaged-directory.zip")) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// The Archive viewer preserves the malformed ZIP category and parser detail for its host.
#test
{
    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, true)
    defer host.shutdown()
    let path = scopeTestFixturePath("zip/zip-damaged-directory.zip")
    var session:         ViewerSession = {}
    with var pluginHost: ViewerPluginHost
    {
        .thumbnail       = false
        .embedded        = false
        .session         = ref session
        .documentParent  = window.documentPanel
        .sidePanelParent = window.documentPanel
        .sideSplitter    = null
        .sidePaneIndex   = 1
        .actionParent    = window.documentPanel
        .infoParent      = window.documentPanel
        .commandParent   = window.documentPanel
        .sourceFileName  = path
        .pluginIcon      = {}
        .hostServices    = {reportFailureDiagnostic: ref captureArchiveFailureDiagnostic}
        .window          = window
    }

    let viewerHost: Viewer.Host = ref pluginHost
    let plugin = Archive.viewerPlugin()
    plugin.create(viewerHost)
    let view = assume cast(*Archive.Panel, session.view)
    var failure: ArchiveFailureCapture
    view.userData = ref failure
    completeViewerBackgroundLoad(ref host, ref view.load)

    Swag.require(failure.kind == .InvalidContent)
    Swag.require(not failure.detail.isEmpty(), failure.detail)
}

// A declared output follows the current archive preview limit and never writes when over it.
#test
{
    let archiveFile = scopeTestFixturePath("zip/zip-preview-limit.zip")
    let archive     = expect Archive.Zip.load(archiveFile)
    let entry       = archive.tryFindEntry("data/preview-limit.txt")
    let limit = Archive.Zip.previewLimit()
    Swag.require(entry != null and entry.uncompressedSize == 256 * 1024 * 1024 + 1)
    let output = Gui.Testing.tempFilePath("scope-zip-preview-limit-", ".txt")
    defer discard catch File.delete(output)
    if entry.uncompressedSize > limit
    {
        var error: Swag.Error
        catch Archive.Zip.extractEntry(archiveFile, entry, output) into error
        Swag.require(error.value() is Errors.UnsupportedFormatError)
        Swag.require(not File.exists(output))
    }
    else
    {
        var error: Swag.Error
        catch Archive.Zip.extractEntry(archiveFile, entry, output) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
        Swag.require(not File.exists(output))
    }
}

// A realistic, generated project archive keeps its nested source and data files browseable.
#test
{
    let archiveFile = scopeTestFixturePath("zip/project.zip")
    let archive     = expect Archive.Zip.load(archiveFile)
    Swag.require(archive.entries.count == 7)

    var found = false
    if let entry = archive.tryFindEntry("data/observations.csv")
    {
        found = true
        Swag.require(entry.uncompressedSize > 150)
        let output = Gui.Testing.tempFilePath("scope-project-observations-", ".csv")
        defer discard catch File.delete(output)
        expect Archive.Zip.extractEntry(archiveFile, entry, output)
        let decoded = expect File.readAllBytes(output)
        Swag.require(Utf8.contains(cast(string, decoded.toSlice()), "north-marsh,2026-05-18T08:30:00Z"))
    }

    Swag.require(found)
}

// The JAR fallback fixture is a valid, deterministic Java package rather than a renamed text ZIP.
#test
{
    let archive = expect Archive.Zip.load(scopeTestFixturePath("jar/sample.jar"))
    Swag.require(archive.entries.count == 4)
    Swag.require(archive.tryFindEntry("META-INF/MANIFEST.MF") != null)
    Swag.require(archive.tryFindEntry("FixtureApp.class") != null)
    Swag.require(archive.tryFindEntry("data/sites.csv") != null)
}

// A generated POSIX ustar package is browsable and its bounded payload opens through the shared extractor.
#test
{
    let archiveFile = scopeTestFixturePath("tar/field-kit.tar")
    let archive     = expect Archive.Zip.load(archiveFile)
    Swag.require(archive.entries.count == 3)
    Swag.require(archive.tryFindEntry("data/observations.csv") != null)
    let entry = archive.tryFindEntry("notes/README.txt")
    Swag.require(entry != null and entry.isTar and not entry.isDirectory)
    Swag.require(Archive.memberPermissions(entry) == "-rw-r--r--" and Archive.memberHasPackedSize(entry))
    let output = Gui.Testing.tempFilePath("scope-tar-entry-", ".txt")
    defer discard catch File.delete(output)
    expect Archive.Zip.extractEntry(archiveFile, entry, output)
    Swag.require((expect File.readAllText(output)) == "Generated field kit archive.\n")
}

// TAR headers are checked before any member is offered to preview.
#test
{
    var bytes = expect File.readAllBytes(scopeTestFixturePath("tar/field-kit.tar"))
    bytes[0] ^= 1
    let archiveFile = Gui.Testing.tempFilePath("scope-tar-bad-header-", ".tar")
    defer discard catch File.delete(archiveFile)
    discard expect File.writeAllBytes(archiveFile, bytes.toSlice())
    var archiveErrorOutcome: Swag.Error
    discard catch Archive.Zip.load(archiveFile) into archiveErrorOutcome
    Swag.require(archiveErrorOutcome.value() is Errors.InvalidFormatError)
}

// POSIX PAX path records preserve long member names through listing and bounded extraction.
#test
{
    const Path = "field-reports/observations/2026/seasonal/north-marsh/watershed-measurements-early-summer-early-summer-early-summer-early-summer-early-summer-summary.txt"
    let archiveFile = scopeTestFixturePath("tar/pax-field-kit.tar")
    let archive     = expect Archive.Zip.load(archiveFile)
    Swag.require(archive.entries.count == 1, Format.toString("PAX entries: %", archive.entries.count))
    Swag.require(archive.entries[0].path == Path, Format.toString("PAX path: %", archive.entries[0].path))
    let output = Gui.Testing.tempFilePath("scope-pax-entry-", ".txt")
    defer discard catch File.delete(output)
    expect Archive.Zip.extractEntry(archiveFile, ref archive.entries[0], output)
    Swag.require((expect File.readAllText(output)) == "PAX extended paths remain browseable.\n")
}

// A GZIP member opens by its stored filename, checks its trailer, and extracts through Archive's preview path.
#test
{
    let archiveFile = scopeTestFixturePath("gz/field-notes.txt.gz")
    let archive     = expect Archive.Zip.load(archiveFile)
    Swag.require(archive.entries.count == 1 and archive.entries[0].path == "field-notes.txt")
    Swag.require(archive.entries[0].isGzip and archive.entries[0].uncompressedSize > 0)
    let output = Gui.Testing.tempFilePath("scope-gzip-entry-", ".txt")
    defer discard catch File.delete(output)
    expect Archive.Zip.extractEntry(archiveFile, ref archive.entries[0], output)
    Swag.require((expect File.readAllText(output)) == "Generated watershed field notes.\nRainfall: 12 mm\n")
}

// A TAR.GZ keeps each TAR payload offset relative to the bounded, CRC-checked GZIP output.
#test
{
    let archiveFile = scopeTestFixturePath("gz/field-kit.tar.gz")
    let archive     = expect Archive.Zip.load(archiveFile)
    Swag.require(archive.entries.count == 3 and archive.entries[0].isGzip and archive.entries[0].isTar)
    let entry = ref archive.entries[1]
    Swag.require(entry.path == "notes/README.txt" and entry.isGzip and entry.isTar)
    Swag.require(Archive.memberPermissions(entry) == "-rw-r--r--" and not Archive.memberHasPackedSize(entry))
    let output = Gui.Testing.tempFilePath("scope-targz-entry-", ".txt")
    defer discard catch File.delete(output)
    expect Archive.Zip.extractEntry(archiveFile, entry, output)
    Swag.require((expect File.readAllText(output)) == "Generated field kit archive.\n")
}

// A GZIP CRC mismatch rejects the compressed document before offering a browsable member.
#test
{
    var bytes = expect File.readAllBytes(scopeTestFixturePath("gz/field-notes.txt.gz"))
    bytes[bytes.count - 8] ^= 1
    let path = Gui.Testing.tempFilePath("scope-gzip-crc-", ".gz")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice())
    var error: Swag.Error
    discard catch Archive.Zip.load(path) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// A GZIP ISIZE mismatch also rejects the stream before exposing its payload.
#test
{
    var bytes = expect File.readAllBytes(scopeTestFixturePath("gz/field-notes.txt.gz"))
    bytes[bytes.count - 4] ^= 1
    let path = Gui.Testing.tempFilePath("scope-gzip-size-", ".gz")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice())
    var error: Swag.Error
    discard catch Archive.Zip.load(path) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// A part is found by its exact name among names that differ only by case, and of a name stored
// twice, the entry found is the first in the archive's order.
#test
{
    var zip: Archive.Zip
    Swag.require(zip.tryFindEntry("missing") == null)
    for path in ["b/Chapter.xhtml", "a/one.xml", "B/chapter.xhtml", "b/chapter.xhtml", "b/chapter.xhtml", "c.txt"]
    {
        var entry: Archive.ZipEntry
        entry.path = path
        zip.entries.add(#move entry)
    }

    zip.entries.sort(func(a, b) => Utf8.compare(a.path.toSlice(), b.path.toSlice(), .Latin1NoCase))
    for path in ["a/one.xml", "b/Chapter.xhtml", "B/chapter.xhtml", "c.txt"]
    {
        let entry = zip.tryFindEntry(path)
        Swag.require(entry != null and entry.path == path, path)
    }

    var first: maybe *const Archive.ZipEntry = null
    for ref entry in zip.entries where first == null and entry.path == "b/chapter.xhtml"
    {
        first = entry
    }

    Swag.require(first != null and zip.tryFindEntry("b/chapter.xhtml") == first)
    Swag.require(zip.tryFindEntry("b/chapter.xhtml", acceptCaseVariant: true) == first)
    Swag.require(zip.tryFindEntry("B/CHAPTER.XHTML", acceptCaseVariant: true) == null)
    let unique = zip.tryFindEntry("A/ONE.XML", acceptCaseVariant: true)
    Swag.require(unique and unique.path == "a/one.xml")

    for path in ["b/CHAPTER.xhtml", "b/chapter", "0", "d"]
    {
        Swag.require(zip.tryFindEntry(path) == null, path)
    }
}

// A split central directory is rejected before any entry is offered for preview.
#test
{
    var bytes = buildZipFixture()
    bytes[bytes.count - 14] = 1
    let archiveFile = Gui.Testing.tempFilePath("scope-archive-split-", ".zip")
    defer discard catch File.delete(archiveFile)
    discard expect File.writeAllBytes(archiveFile, bytes.toSlice())

    var archiveErrorOutcome: Swag.Error
    discard catch Archive.Zip.load(archiveFile) into archiveErrorOutcome
    let archiveError = archiveErrorOutcome.value()
    Swag.require(archiveError is Errors.UnsupportedFormatError)
}

// A changed payload cannot cross the archive boundary under a stale central-directory checksum.
#test
{
    var bytes = buildZipFixture()
    bytes[30 + "docs/readme.txt".count] ^= 1
    let archiveFile = Gui.Testing.tempFilePath("scope-archive-crc-", ".zip")
    defer discard catch File.delete(archiveFile)
    discard expect File.writeAllBytes(archiveFile, bytes.toSlice())

    let archive = expect Archive.Zip.load(archiveFile)
    let output  = Gui.Testing.tempFilePath("scope-archive-crc-entry-", ".txt")
    defer discard catch File.delete(output)
    var extractErrorOutcome: Swag.Error
    catch Archive.Zip.extractEntry(archiveFile, ref archive.entries[1], output) into extractErrorOutcome
    let extractError = extractErrorOutcome.value()
    Swag.require(extractError is Errors.InvalidFormatError)
}

// Extraction refuses an occupied destination and leaves its bytes untouched.
#test
{
    let archiveFile = writeZipFixture()
    defer discard catch File.delete(archiveFile)
    let archive = expect Archive.Zip.load(archiveFile)
    let output  = Gui.Testing.tempFilePath("scope-archive-occupied-", ".txt")
    defer discard catch File.delete(output)
    discard expect File.writeAllText(output, "keep existing file")

    var extractErrorOutcome: Swag.Error
    catch Archive.Zip.extractEntry(archiveFile, ref archive.entries[1], output) into extractErrorOutcome
    Swag.require(extractErrorOutcome.value() is Swag.SystemError)
    Swag.require((expect File.readAllText(output)) == "keep existing file")
}

// Following nested archives in Explorer stops before writing one too many previews. Returning
// to the parent restores its allowance, so a different member can still be opened.
#test
{
    var report: [1] ZipFixtureEntry
    report[0].name = "report.txt"
    report[0].plain.add("Field report.")
    report[0].packed = report[0].plain
    var bytes = buildZipEntries(report[0 until report.count])
    for _ in Archive.PreviewBudget.MemberLimit
    {
        var entries: [2] ZipFixtureEntry
        entries[0].name   = "inside.zip"
        entries[0].plain  = #move bytes
        entries[0].packed = entries[0].plain
        entries[1]        = report[0]
        bytes             = buildZipEntries(entries[0 until entries.count])
    }

    let root = Testing.tempFilePath("scope-archive-nested-", ".zip")
    discard expect File.writeAllBytes(root, bytes.toSlice())
    defer discard catch File.delete(root)

    var host: Testing.HeadlessHost
    host.setup(900, 600)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(root)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    for level in 1 until Archive.PreviewBudget.MemberLimit + 1
    {
        Swag.require(explorer.listing.isArchive and explorer.entries[0].name == "inside.zip")
        let parentPath    = String.from(explorer.logicalPath(explorer.listing.path))
        let parentVersion = expect File.version(explorer.listing.path)
        openArchiveMember(ref host, explorer, 0)
        completeQueuedViewerFile(ref host, window)
        completeExplorer(ref host, explorer)
        let child = unwrap explorer.tryFindArchiveChild(explorer.listing.path)
        Swag.require(not Directory.exists(unwrap Path.directoryName(explorer.listing.path)))
        Swag.require(child.parentPath == parentPath and child.parentVersion.sameVersion(parentVersion))
        Swag.require(child.path == Format.toString("%/inside.zip", parentPath) and child.member.path == "inside.zip")
        Swag.require(child.packedRange.known and child.packedRange.length == child.member.compressedSize)
        Swag.require(explorer.archiveBudgetFor(explorer.listing.path).members == level)
        let crumbs = ref explorer.address.breadcrumb.items
        let shown  = crumbs.count - level
        Swag.require(crumbs[shown - 1].name == Path.fileName(root))
        for ancestor in shown until crumbs.count
        {
            Swag.require(crumbs[ancestor].name == "inside.zip")
        }
    }

    Swag.require(explorer.entries.count == 1 and explorer.entries[0].name == "report.txt")
    openArchiveMember(ref host, explorer, 0)
    Swag.require(window.pendingFile.isEmpty())
    Swag.require(explorer.status.text() == Archive.texts().ui_PreviewDepth)

    explorer.goBack()
    completeExplorer(ref host, explorer)
    Swag.require(explorer.entries.count == 2 and explorer.entries[1].name == "report.txt")
    openArchiveMember(ref host, explorer, 1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.isArchivePreview())
    Swag.require((expect File.readAllText(window.currentFile)) == "Field report.")
}

// A member that exactly fits can be materialized, and its child cannot exceed the remaining
// byte budget. The boundary uses the real extractor with ordinary small entries.
#test
{
    let source = writeZipFixture()
    defer discard catch File.delete(source)
    let archive = expect Archive.Zip.load(source)
    let entry   = ref archive.entries[0]
    let output  = Testing.tempFilePath("scope-preview-bytes-", ".json")
    defer discard catch File.delete(output)
    let parent = Archive.PreviewBudget{members: 1, unpackedBytes: Archive.PreviewBudget.byteLimit() - entry.uncompressedSize}
    let child  = expect parent.extractEntry(source, entry, output)
    Swag.require(child.unpackedBytes == Archive.PreviewBudget.byteLimit())
    Swag.require((expect File.readAllText(output)) == "{\"answer\": 42}\n")

    let blocked = Testing.tempFilePath("scope-preview-over-budget-", ".json")
    defer discard catch File.delete(blocked)
    var error: Swag.Error
    discard catch child.extractEntry(source, entry, blocked) into error
    Swag.require(error.value() is Archive.PreviewLimit)
    Swag.require(Archive.previewFailureText(error.value()) == Archive.texts().ui_PreviewBytes)
    Swag.require(not File.exists(blocked))
}

// An identical replacement invalidates the listed revision and releases the preview reservation.
#test
{
    let zip = writeZipFixture()
    defer discard catch File.delete(zip)
    let tar = scopeTestFixturePath("tar/field-kit.tar")
    for fixture, index in [zip.toString(), tar.toString()]
    {
        let source      = Testing.tempFilePath("scope-child-parent-", ".archive")
        let replacement = Testing.tempFilePath("scope-child-replacement-", ".archive")
        let output      = Testing.tempFilePath("scope-child-stale-", ".txt")
        defer discard catch File.delete(source)
        defer discard catch File.delete(replacement)
        defer discard catch File.delete(output)
        expect File.duplicate(source, fixture)
        expect File.duplicate(replacement, fixture)

        let listing = expect Archive.Zip.load(source)
        let member  = unwrap listing.tryFindEntry(index ? "notes/README.txt" : "docs/readme.txt")
        Swag.require(listing.sourceVersion.sameVersion(expect File.version(source)))
        expect File.move(source, replacement)

        var pool:    Archive.PreviewPool
        var failure: Swag.Error
        catch Archive.Zip.extractEntry(source, member, output, pool: ref pool, expectedVersion: listing.sourceVersion) into failure
        Swag.require(failure.value() is Errors.InvalidFormatError and not File.exists(output))
        Swag.require(Utf8.contains(Viewer.failureText(failure.value()), Archive.texts().err_ArchiveChanged))
        expect pool.reserve(output, Archive.PreviewPool.storageLimit(), Archive.PreviewPool.workLimit())
        pool.finish(output, written: false, needsCleanup: false)
    }
}
