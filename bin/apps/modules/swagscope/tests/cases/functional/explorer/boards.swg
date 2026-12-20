#global private

using Core, Pixel, Gui

// Waits for the explorer's listing, letting the window take what it published.
func settleBoardListing(host: *Testing.HeadlessHost, explorer: *Explorer)
{
    for 16
    {
        if not explorer.load.started
        {
            return
        }

        explorer.load.task.wait()
        host.pump()
    }

    Swag.require(false, "exploration did not settle")
}

// Builds the real window in the shipped frame, at the size of the pictures, its explorer showing
// `entries` under the title `folder` beside the path `parent`.
internal func boardWindow(host: *Testing.HeadlessHost, light: bool, films: bool, scale = 1.0, width = 1280, height = 800)->*ViewerWindow
{
    host.setup(width, height, scale)
    registerAppStrings(ref host.app.resources)
    host.surface.updateFlags(SurfaceFlags.StandardWindow | SurfaceFlags.NoShadow)
    if light
    {
        host.theme.setLight()
    }
    else
    {
        host.theme.setDark()
    }

    host.notify(.ThemeChanged)

    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = films
    window.onlineMusic  = false

    // These tests supply their own entries and thumbnails. Opening the entire media corpus
    // first would decode unrelated previews only to discard them before the assertion.
    // Keep the normal asynchronous listing lifecycle, with an empty sandbox-owned directory.
    let folder = Path.combine(Testing.tempFilePath("scope-board-", ""), "fixtures")
    expect Directory.create(folder, recurse: true)
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    settleBoardListing(host, explorer)

    // Retire listing/preview work before replacing the model, just as for a populated folder.
    explorer.suspend()
    for preview in explorer.previews
    {
        preview.wait()
    }

    explorer.generation += 1
    explorer.entries.clear()
    explorer.setMode(.Medium)
    return window
}

// Shows what the test put in the explorer, as its page.
internal func showBoard(host: *Testing.HeadlessHost, window: *ViewerWindow, parent, folder: string)
{
    let explorer = unwrap window.explorer
    explorer.address.breadcrumb.clear()
    explorer.address.breadcrumb.addItem("Z:/")
    explorer.address.breadcrumb.addItem(parent)
    explorer.address.breadcrumb.addItem(folder)
    explorer.address.setText(Format.toString("Z:/%/%", parent, folder))
    explorer.address.refreshPath()
    explorer.title.setText(folder)
    explorer.setMode(.Medium)
    explorer.fill()
    explorer.title.setText(folder)
    explorer.layoutTools()
    window.applyLayout()
    host.settleAnimations(window)
}

// The same view command acts from the lens and the menu; Covers and Posters must not trade places.
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false)
    let explorer = unwrap window.explorer
    explorer.entries.add({name: "notes.txt", path: "notes.txt", attempted: true})
    explorer.fill()
    for language in [ReferenceLanguage, "fr"]
    {
        expect host.app.setLanguage(language)
        host.notify(.LanguageChanged)
        for command, index in ViewerCommands.Boards
        {
            window.sendCommandEvent(command)
            let state = window.sendComputeCommandStateEvent(command)
            Swag.require(state.checked and not state.hidden and not state.disabled)
            Swag.require(explorer.forced == (index != 0))
            if index
            {
                Swag.require(cast(u64, explorer.forcedBoard) == index - 1)
            }

            if index == 2
            {
                Swag.require(state.name == appStrings().board_Posters and explorer.grid.board == .Posters)
            }

            if index == 3
            {
                Swag.require(state.name == appStrings().board_Covers and explorer.grid.board == .Covers)
            }

            window.lens.open(state.name)
            var found = false
            for section in window.lens.results.sections
            {
                for entry in section!.entries where entry.id == command
                {
                    found = true
                }
            }

            Swag.require(found)
            window.lens.close()
        }

        // The source of the pictures is a choice only where films or albums take pictures.
        if language == ReferenceLanguage
        {
            for command in ViewerCommands.Artwork
            {
                Swag.require(window.sendComputeCommandStateEvent(command).hidden)
            }

            explorer.entries.add({name: "Film.mkv", path: "Film.mkv", attempted: true})
            explorer.fill()
        }

        for command, index in ViewerCommands.Artwork
        {
            window.sendCommandEvent(command)
            let state = window.sendComputeCommandStateEvent(command)
            Swag.require(state.checked and not state.hidden and not state.disabled)
            Swag.require(cast(u64, explorer.artworkSource) == index)
        }

        for command, index in ViewerCommands.Modes
        {
            window.sendCommandEvent(command)
            Swag.require(explorer.modeChoice == ExplorerModeValues[index])
            Swag.require(window.sendComputeCommandStateEvent(command).checked)
            for board in ViewerCommands.Boards
            {
                let state = window.sendComputeCommandStateEvent(board)
                Swag.require(state.hidden == not explorer.isThumbnailView())
            }
        }

        window.onlineMovies = true
        window.onlineMusic  = true
        explorer.setKindFilter(.All)
        explorer.setKindFilter(.Videos)
        explorer.forceBoard(true, .Grid)
        explorer.setArtworkSource(.Local)
        let localSettings = expect ThumbnailSettings.decode(explorer.previewSettings)
        Swag.require(explorer.grid.board == .Grid and explorer.previewAspect == ExplorerFilmPreviewAspect)
        Swag.require(localSettings.onlineMovies and localSettings.onlineMusic and localSettings.localArtworkOnly)
        explorer.setArtworkSource(.Online)
        let onlineSettings = expect ThumbnailSettings.decode(explorer.previewSettings)
        Swag.require(not onlineSettings.localArtworkOnly)
        let folder = Path.combine(testSourceRoot(#curlocation), "cases", "functional")
        let audio  = Path.combine(folder, "song.flac")
        let video  = Path.combine(folder, "fixtures", "Film (1982).mkv")
        Swag.require(onlinePreviewWanted(audio, ref onlineSettings) and onlinePreviewWanted(video, ref onlineSettings, 5400))
        onlineSettings.localArtworkOnly = true
        Swag.require(not onlinePreviewWanted(audio, ref onlineSettings) and not onlinePreviewWanted(video, ref onlineSettings))
    }
}

// Albums stored as directories take the same cover board and open into their track pages.
#test
{
    let root = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-library-%", Guid64.random()))
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    for name in ["Discovery", "In Rainbows"]
    {
        let album = Path.combine(root, name)
        expect Directory.create(album)
        for index in 2
        {
            discard expect File.writeAllText(Path.combine(album, Format.toString("%.flac", index)), "fixture")
        }
    }

    var listing = expect ExplorerListing.load(root)
    Swag.require(listing.entries.count == 2)
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false)
    let explorer = unwrap window.explorer
    explorer.entries = #move listing.entries
    for ref entry in explorer.entries
    {
        Swag.require(entry.directory and entry.albumTrack.isEmpty())
    }

    explorer.details.start(explorer)
    explorer.details.task.wait()
    host.pump()
    Swag.require(not explorer.details.started)
    for ref entry in explorer.entries
    {
        Swag.require(not entry.albumTrack.isEmpty() and entry.music.title == entry.name)
    }

    showBoard(ref host, window, "Music", "Albums")
    Swag.require(explorer.grid.board == .Covers)
    Swag.require(Utf8.startsWith(explorer.status.text(), Format.toString(appStrings().explore_Albums, 2)))
}

// The listing reads what a cell shows of a file: the size of a picture from its head, the pages of
// a document, the lines and first lines of code, the sections of Markdown, a font's face.
#test
{
    let folder  = Path.combine(testSourceRoot(#curlocation), "fixtures")
    var picture = ExplorerEntry{name: "png/title.png", path: Path.combine(folder, "png/title.png")}
    var pdf     = ExplorerEntry{name: "pdf/sample.pdf", path: Path.combine(folder, "pdf/sample.pdf")}
    var code    = ExplorerEntry{name: "cpp/sample.cpp", path: Path.combine(folder, "cpp/sample.cpp")}
    var notes   = ExplorerEntry{name: "md/comprehensive.md", path: Path.combine(folder, "md/comprehensive.md")}
    var font    = ExplorerEntry{name: "ttf/arabic.ttf", path: Path.combine(folder, "ttf/arabic.ttf")}
    var archive = ExplorerEntry{name: "zip/archive.zip", path: Path.combine(folder, "zip/archive.zip")}
    var other   = ExplorerEntry{name: "notes.bin", path: Path.combine(folder, "notes.bin")}
    Swag.require(probeEntry(ref archive) and archive.members == 2)
    Swag.require(probeEntry(ref picture) and picture.width == 5000 and picture.height == 367)
    var upperPicture = ExplorerEntry{name: "title.PNG", path: picture.path}
    Swag.require(probeEntry(ref upperPicture) and upperPicture.width == 5000 and upperPicture.height == 367)
    Swag.require(probeEntry(ref pdf) and pdf.pages == 1)
    Swag.require(probeEntry(ref code) and
                 code.lines == 9 and
                 Utf8.startsWith(code.excerpt, "#include <cstdint>\n\n// Generic C++ lexer verification fixture.\n"))
    var upperCode = ExplorerEntry{name: "sample.CPP", path: code.path}
    Swag.require(probeEntry(ref upperCode) and
                 upperCode.lines == code.lines and
                 upperCode.excerpt == code.excerpt)
    Swag.require(probeEntry(ref notes) and notes.sections == 7)
    var upperNotes = ExplorerEntry{name: "comprehensive.MD", path: notes.path}
    Swag.require(probeEntry(ref upperNotes) and
                 upperNotes.sections == notes.sections and
                 upperNotes.excerpt == notes.excerpt)
    Swag.require(probeEntry(ref font) and font.face == "Swag Scope Arabic Fixture · Regular")
    Swag.require(not probeEntry(ref other))
}

// The listing reads what the specimen of a file without a picture is filled with: the title,
// pages and sheets of office documents, a book's title, a comic's pages, a score's first notes,
// a first caption, a page's title and heading, a notebook's cells, a table's first rows, an RTF
// document's first line, the names an archive holds and the first bytes of anything else.
#test
{
    var folder = Path.combine(testSourceRoot(#curlocation), "fixtures")
    let read   = func|ref folder|(name: string)->ExplorerEntry
    {
        var result = ExplorerEntry{name: Path.fileName(name) orelse name, path: Path.combine(folder, name)}
        result.size = catch File.info(result.path).size orelse 0
        Swag.require(probeEntry(ref result))
        return result
    }

    let docx = read("docx/christmas-carol.docx")
    Swag.require(docx.title == "A Christmas Carol" and docx.pages == 1)
    let odt = read("odt/christmas-carol.odt")
    Swag.require(odt.title == "A Christmas Carol" and odt.pages == 1)
    let workbook = read("xlsx/formats.xlsx")
    Swag.require(workbook.excerpt == "Everyday numbers\nDates & time\n")
    let budget = read("ods/monthly-budget.ods")
    Swag.require(budget.excerpt == "Simple Monthly Budget\n")
    let book = read("epub/christmas-carol.epub")
    Swag.require(book.title == "A Christmas Carol in Prose; Being a Ghost Story of Christmas" and
                 book.byline == "Charles Dickens")
    let comic = read("cbz/sample.cbz")
    Swag.require(comic.pages == 2)

    let mixedCaseComic = Gui.Testing.tempFilePath("scope-comic-extension-case-", ".cbz")
    defer discard catch File.delete(mixedCaseComic)
    var comicEntries: [3] ZipFixtureEntry
    comicEntries[0].name = "1.PNG"
    comicEntries[1].name = "2.JpG"
    comicEntries[2].name = "notes.txt"
    discard expect File.writeAllBytes(mixedCaseComic, buildZipEntries(comicEntries).toSlice())
    var mixedCaseEntry = ExplorerEntry{name: "mixed.cbz", path: mixedCaseComic}
    Swag.require(probeEntry(ref mixedCaseEntry) and mixedCaseEntry.pages == 2)

    let score = read("mid/sample.mid")
    Swag.require(score.tracks == 1 and score.notes.count == 7)
    for note in score.notes
    {
        Swag.require(note.start >= 0 and
                     note.start < 1 and
                     note.length >= 0 and
                     note.start + note.length <= 1.0001)
    }

    let groove = read("mid/groove.mid")
    Swag.require(groove.tracks == 5 and groove.notes.count == 53,
                 Format.toString("specimen tracks=% notes=%", groove.tracks, groove.notes.count))

    let captions = read("srt/sample.srt")
    Swag.require(captions.excerpt == "The first caption.")
    let page = read("html/page.html")
    Swag.require(page.title == "Ownership, without ceremony" and page.byline == "Ownership, without ceremony")
    let notebook = read("ipynb/field-notes.ipynb")
    Swag.require(notebook.cells == 3)
    let table = read("csv/sample.csv")
    Swag.require(table.excerpt == "city\ttemperature\tcondition\nParis\t22\tclear\nReykjavik\t8\train\nTokyo\t29\thumid\n" and
                 table.lines == 4)
    let letter = read("rtf/christmas-carol.rtf")
    Swag.require(letter.title == "The Project Gutenberg eBook of A Christmas Carol in Prose; Being a Ghost Story of Christmas")
    let archive = read("zip/archive.zip")
    Swag.require(archive.excerpt == "data/\ndocs/\n")
    let telemetry = read("bin/hex-telemetry.bin")
    Swag.require(telemetry.head.count == 24 and byteRows(telemetry.head.toSlice()).length == 91)

    let archivePath = Gui.Testing.tempFilePath("scope-archive-names-", ".zip")
    defer discard catch File.delete(archivePath)
    var archiveEntries: [6] ZipFixtureEntry
    const FolderEntries: [6] string = ["a/one.txt", "b/one.txt", "c/one.txt", "d/one.txt", "e/one.txt", "f/one.txt"]
    for name, index in FolderEntries
    {
        archiveEntries[index].name = name
    }

    discard expect File.writeAllBytes(archivePath, buildZipEntries(archiveEntries).toSlice())
    var manyFolders = ExplorerEntry{name: "folders.zip", path: archivePath}
    Swag.require(probeEntry(ref manyFolders) and
                 manyFolders.members == 6 and
                 manyFolders.excerpt == "a/\nb/\nc/\nd/\ne/\n")
}
