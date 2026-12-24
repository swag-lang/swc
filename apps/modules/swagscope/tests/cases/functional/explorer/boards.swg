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
        var onlineSettings = expect ThumbnailSettings.decode(explorer.previewSettings)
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
        Swag.require(not entry.albumTrack.isEmpty() and entry.music().title == entry.name)
    }

    showBoard(ref host, window, "Music", "Albums")
    Swag.require(explorer.grid.board == .Covers)
    Swag.require(Utf8.startsWith(explorer.status.text(), Format.toString(appStrings().explore_Albums, 2)))
}

// The listing reads what a cell shows of a file: the size of a picture from its head, the pages of
// a document, the lines of code, the sections of Markdown, and a font's face.
#test
{
    let folder  = scopeTestFixtureDirectory()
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
    Swag.require(probeEntry(ref code) and code.lines == 9)
    var upperCode = ExplorerEntry{name: "sample.CPP", path: code.path}
    Swag.require(probeEntry(ref upperCode) and upperCode.lines == code.lines)
    Swag.require(probeEntry(ref notes) and notes.sections == 7)
    var upperNotes = ExplorerEntry{name: "comprehensive.MD", path: notes.path}
    Swag.require(probeEntry(ref upperNotes) and upperNotes.sections == notes.sections)
    Swag.require(probeEntry(ref font) and font.face == "Swag Scope Arabic Fixture · Regular")
    Swag.require(not probeEntry(ref other))
}

// A wide folder hands its reader only the bounded files it can describe, wherever they stand, and
// writes the paths a viewer steps through once one asks for them.
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false)
    let explorer = unwrap window.explorer
    explorer.details.wait()
    explorer.entries.clear()
    for index in 2_000
    {
        let name = Format.toString("%.%", index, index < 1_000 ? "bin" : "txt")
        explorer.entries.add({name: name, path: Path.combine("missing", name)})
    }

    explorer.details.start(explorer)
    explorer.details.task.wait()
    Swag.require(explorer.details.source.count == ExplorerListingDetails.MaxFiles)
    Swag.require(explorer.details.source[0].index == 1_000)
    host.pump()

    explorer.fill()
    Swag.require(explorer.readerFilesDirty and explorer.shown.count == 2_000)
    Swag.require(explorer.visibleFiles().count == 2_000 and not explorer.readerFilesDirty)
}

// The listing counts pages, tracks, cells, table lines, and archive members.
#test
{
    var folder = scopeTestFixtureDirectory()
    let read   = func|ref folder|(name: string)->ExplorerEntry
    {
        var result = ExplorerEntry{name: Path.fileName(name) orelse name, path: Path.combine(folder, name)}
        result.size = catch File.info(result.path).size orelse 0
        Swag.require(probeEntry(ref result))
        return result
    }

    let docx = read("docx/christmas-carol.docx")
    Swag.require(docx.pages == 1)
    let odt = read("odt/christmas-carol.odt")
    Swag.require(odt.pages == 1)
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

    Swag.require(read("mid/sample.mid").tracks == 1)
    Swag.require(read("mid/groove.mid").tracks == 5)
    Swag.require(read("ipynb/field-notes.ipynb").cells == 3)
    Swag.require(read("csv/sample.csv").lines == 4)
    Swag.require(read("zip/archive.zip").members == 2)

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
    Swag.require(probeEntry(ref manyFolders) and manyFolders.members == 6)
}
