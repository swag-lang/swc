#global private

using Core, Pixel, Gui

// A picture that runs from `top` to `bottom`, standing for a thumbnail the renderer would make.
internal func boardPicture(width, height: s32, top, bottom: u32)->Image
{
    var bytes: Array!{u8}
    bytes.resize(cast(u64, width * height * 3))

    // The rows of an image run from the bottom up.
    for y in height
    {
        let t = cast(f32, height - 1 - y) / cast(f32, Math.max(height - 1, 1))
        for x in width
        {
            let at = cast(u64, (y * width + x) * 3)
            for channel in 3
            {
                let shift = cast(u32, (2 - channel) * 8)
                let a     = cast(f32, (top >> shift) & 0xFF)
                let b     = cast(f32, (bottom >> shift) & 0xFF)
                bytes[at + cast(u64, channel)] = cast(u8, Math.round(a + (b - a) * t))
            }
        }
    }

    return Image.create(width, height, .RGB8, bytes.toSlice())
}

// Adds an entry with a picture already rendered for it.
internal func addPictured(host: *Testing.HeadlessHost, explorer: *Explorer, name: string, picture: Image, size: u64, duration = 0_u64)
{
    with var entry: ExplorerEntry
    {
        .name      = name
        .path      = name
        .size      = size
        .duration  = duration
        .attempted = true
    }

    entry.texture = host.app.renderer.addImage(ref picture)
    explorer.entries.add(#move entry)
}

// Adds a folder pictured by its first items, as the preview pass composes it: each line of
// `slots` is `image`, `folder` or `file:` and a name, and the images take the slots in turn.
internal func addFolder(host: *Testing.HeadlessHost, explorer: *Explorer, name: string, held: u64, slots: [..] const string, pictures: [..] const Image)
{
    let side   = FolderMosaicSide
    var mosaic = Image.create(side * 2, side * 2, .RGBA8)
    var text   = Format.toString("%", held)
    var next   = 0_u64
    for slot, index in slots
    {
        text += Format.toString("\n%", slot)
        if slot == "image" and next < pictures.count
        {
            if pictures.count == 1
            {
                mosaic = pictures[next]
                mosaic.metadata.add(ImageMetadata{tag: FolderMosaicWholeTag, value: "1"})
            }
            else
            {
                var picture = pictures[next].convertedTo(.RGBA8)
                picture.cover(side, side)
                mosaic.mix(picture, cast(s32, index % 2) * side, cast(s32, 1 - index / 2) * side)
            }
            next += 1
        }
    }

    var record: ImageMetadata
    record.tag   = FolderMosaicTag
    record.value = text
    mosaic.metadata.add(#move record)
    with var entry: ExplorerEntry
    {
        .name      = name
        .path      = name
        .directory = true
        .children  = held
        .attempted = true
    }

    entry.mosaic  = folderMosaic(ref mosaic)
    entry.texture = host.app.renderer.addImage(ref mosaic)
    explorer.entries.add(#move entry)
}

// Fills a mixed folder: folders, pictures, a film and files of other kinds.
internal func fillMixedFolder(host: *Testing.HeadlessHost, explorer: *Explorer)
{
    let captures = [boardPicture(160, 100, 0x2B3F5C, 0x8FB4D8), boardPicture(160, 100, 0x5C3A2B, 0xD8A88F), boardPicture(160, 100, 0x23402E, 0x86C29A)]
    addFolder(host, explorer, "Captures", 24, ["image", "image", "image"], captures)
    addFolder(host, explorer, "Exports", 6, ["folder", "image", "file:notes.pdf"], [boardPicture(160, 100, 0x3B2B5C, 0xB08FD8)])
    addPictured(host, explorer, "dune-poster.png", boardPicture(160, 100, 0x9A5F2E, 0xE0A266), 412 * 1024)
    addPictured(host, explorer, "lens-demo.mp4", boardPicture(192, 108, 0x24456E, 0x3D6C9E), 24 * 1024 * 1024, 161)
    for name, size in ["annual-report.pdf", "explorer.swg", "voice-over.flac", "design.silence.md"]
    {
        explorer.entries.add({name: name, path: name, size: 2048 * (size + 1), attempted: true})
    }

    // What the listing reads of each file, as it would of the real ones.
    let at = explorer.entries.count
    explorer.entries[at - 4].pages = 12
    with let code = ref explorer.entries[at - 3]
    {
        .lines   = 214
    }

    with let markdown = ref explorer.entries[at - 1]
    {
        .sections = 3
    }

    addPictured(host, explorer, "forest.jpg", boardPicture(160, 120, 0x2F4A32, 0x7FA36A), 3 * 1024 * 1024)
    for name, size in ["vault.bin", "Inter-Light.ttf", "sources.zip"]
    {
        explorer.entries.add({name: name, path: name, size: 1024 * 1024 * (size + 1), attempted: true})
    }

    explorer.entries[2].width    = 800
    explorer.entries[2].height   = 500
    explorer.entries[8].width    = 4032
    explorer.entries[8].height   = 3024
    explorer.entries[10].face    = "Inter · Light"
    explorer.entries[11].members = 48
    with let sound = ref explorer.entries[at - 2]
    {
        .music.track  = "Voice over"
        .music.artist = "Studio B"
        .duration     = 185
    }

    var service: ThumbnailService
    service.palette = thumbnailPalette(explorer.themeColors())
    let samples = [
        {index: 4, file: "pdf/sample.pdf"}, {index: 5, file: "swg/sample.swg"}, {index: 6, file: "wav/pacman-beginning.wav"},
        {index: 7, file: "md/comprehensive.md"}, {index: 9, file: "bin/hex-telemetry.bin"}, {index: 10, file: "otf/cjk.otf"},
        {index: 11, file: "zip/archive.zip"}
    ]
    for sample in samples
    {
        let path  = scopeTestFixturePath(sample.file)
        let image = expect service.render(path)
        Swag.require(image.isValid(), path)
        let entry = ref explorer.entries[sample.index]
        entry.texture = host.app.renderer.addImage(ref image)
        entry.framing = ThumbnailFraming.fromImage(ref image)
    }

    explorer.selected = 3
}

// Fills a folder of films with their posters, one of them left in its middle.
internal func fillFilmFolder(host: *Testing.HeadlessHost, window: *ViewerWindow, explorer: *Explorer)
{
    let names:   [5] string = ["Blade Runner", "Alien", "Arrival", "Dune", "Heat"]
    let years:   [5] string = ["1982", "1979", "2016", "2021", "1995"]
    let lengths: [5] u64    = [117, 117, 116, 155, 170]
    let tops:    [5] u32    = [0x141A3C, 0x0A0F0C, 0xD2D4D4, 0xE8B27A, 0x26385A]
    let bottoms: [5] u32    = [0xC2561E, 0x2B3D2C, 0x3A3D40, 0x7A4A20, 0x16223A]
    for name, index in names
    {
        let file = Format.toString("%.mkv", name)
        let wide = index == 4
        addPictured(host,
                    explorer,
                    file,
                    boardPicture(wide ? 192 : 120, wide ? 108 : 176, tops[index], bottoms[index]),
                    8 * 1024 * 1024 * 1024,
                    lengths[index] * 60)
        let last = explorer.entries.count - 1
        explorer.entries[last].movie.title   = name
        explorer.entries[last].movie.date    = years[index]
        explorer.entries[last].movie.preview = wide ? .Frame : .Poster
    }

    with let first = ref explorer.entries[0]
    {
        .movie.imdbRating = "8.1/10"
        .movie.director   = "Ridley Scott"
        .movie.actors     = "Harrison Ford, Rutger Hauer"
        .movie.overview   = "A science-fiction film directed by Ridley Scott, adapted from the novel by Philip K. Dick."
        .movie.sources    = "Wikipedia · Wikidata"
    }

    var point: ViewerResumePoint
    point.file     = explorer.entries[0].path
    point.seconds  = 4332
    point.length   = 7020
    point.progress = cast(f32, point.seconds / point.length)
    window.resumePoints.add(#move point)

    explorer.selected = 0
}

// Fills a music library of album covers.
internal func fillMusicLibrary(host: *Testing.HeadlessHost, explorer: *Explorer)
{
    let albums:  [8] string = ["Discovery", "Random Access Memories", "In Rainbows", "Kid A", "Moon Safari", "Homework", "Currents", "Blue Lines"]
    let artists: [8] string = ["Daft Punk", "Daft Punk", "Radiohead", "Radiohead", "Air", "Daft Punk", "Tame Impala", "Massive Attack"]
    let years:   [8] string = ["2001", "2013", "2007", "2000", "1998", "1997", "2015", "1991"]
    let tops:    [8] u32    = [0x2A1A4A, 0x2A2418, 0xF0B050, 0xD8E2EA, 0xEDE6D2, 0x141414, 0x4A2A6A, 0x14305A]
    let bottoms: [8] u32    = [0xD8508A, 0xC8A040, 0xE04848, 0x5A7A96, 0x7A98C0, 0x3A3A3A, 0xE07038, 0x3A78C0]
    for album, index in albums
    {
        addPictured(host, explorer, Format.toString("%.flac", album), boardPicture(96, 96, tops[index], bottoms[index]), 30 * 1024 * 1024)
        let last = explorer.entries.count - 1
        explorer.entries[last].music = {title: album, artist: artists[index], date: years[index]}
    }

    explorer.selected = 0
}

// Fills one album: its cover and its tracks.
internal func fillAlbum(host: *Testing.HeadlessHost, explorer: *Explorer)
{
    let tracks: [10] string = ["One More Time", "Aerodynamic", "Digital Love", "Harder, Better, Faster, Stronger", "Crescendolls",
                               "Nightvision", "Superheroes", "High Life", "Something About Us", "Voyager"]
    let lengths: [10] u64 = [320, 207, 298, 224, 211, 104, 237, 201, 231, 227]
    for track, index in tracks
    {
        let file = Format.toString("%{02} - %.flac", index + 1, track)
        if index == 0
        {
            addPictured(host, explorer, file, boardPicture(120, 120, 0x24184A, 0xD8508A), 30 * 1024 * 1024, lengths[index])
        }
        else
        {
            explorer.entries.add({name: file, path: file, size: 30 * 1024 * 1024, duration: lengths[index], attempted: true})
        }

        let last = explorer.entries.count - 1
        explorer.entries[last].music = {title: "Discovery", artist: "Daft Punk", date: "2001-03-12"}
    }

    explorer.selected = 2
}

// Fills a folder of photographs over two days.
internal func fillPhotoFolder(host: *Testing.HeadlessHost, explorer: *Explorer)
{
    let widths:  [12] s32 = [180, 150, 96, 180, 150, 150, 180, 120, 96, 200, 150, 150]
    let heights: [12] s32 = [96, 100, 128, 96, 100, 100, 100, 100, 128, 100, 100, 100]
    let tops:    [12] u32 = [0x34452E, 0xC88A48, 0x203050, 0x4A2A2A, 0x7090B8, 0x222222, 0x305050, 0x9A6A34, 0x1C4A44, 0x24385A, 0x4A3A24, 0x5A3A7A]
    let bottoms: [12] u32 = [0x7AA06A, 0xF0D098, 0x4A6A9A, 0xB0645A, 0xEAE4D8, 0x4A4A4A, 0x98C0B8, 0xE0A060, 0xD8B460, 0x8AB0D8, 0xB89A70, 0xD898C8]
    for i in 12
    {
        addPictured(host, explorer, Format.toString("IMG_20%.jpg", 41 + i), boardPicture(widths[i], heights[i], tops[i], bottoms[i]), 4 * 1024 * 1024)
        explorer.entries[explorer.entries.count - 1].modified = i < 8 ? "2026-10-21 10:00" : "2026-10-22 10:00"
    }

    explorer.selected = 2
}

// Both photos and video frames occupy the whole thumbnail, including extreme proportions.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false, width: 880, height: 568)
    let explorer = unwrap window.explorer
    const Widths:  [3] s32 = [192, 252, 108]
    const Heights: [3] s32 = [108, 108, 192]
    for name, index in ["Landscape.mp4", "Cinema.mkv", "Portrait.webm", "Landscape.jpg", "Panorama.png", "Portrait.jpg"]
    {
        addPictured(ref host, explorer, name, boardPicture(Widths[index % 3], Heights[index % 3], 0x24456E, 0x7FA36A), 1024, index < 3 ? 120 : 0)
    }

    explorer.forceBoard(true, .Grid)
    showBoard(ref host, window, "Pictures", "Framing")
    let grid   = explorer.grid
    let origin = grid.localToSurface(Math.Point{})
    let image  = host.renderSettled(ref host.surfaceWnd)
    for row in explorer.shown.count
    {
        let tile    = grid.tileRect(row)
        for point in [Math.Point{tile.x + 2, tile.vertCenter()}, Math.Point{tile.horzCenter(), tile.y + 2}]
        {
            let color = image.pixelColor(cast(s32, origin.x + point.x), cast(s32, origin.y + point.y))
            Swag.require(color != host.theme.colors.raised)
        }
    }

    Pixel.Testing.assertImageGolden(ref image, "explorer.grid.framing.encre")
}

// A narrow explorer keeps its title, actions and filter apart in both languages and at 150%.
#[Swag.TestTag("golden")]
#test
{
    let light = false
    for language in [ReferenceLanguage, "fr"]
    {
        var host: Testing.HeadlessHost
        let window   = boardWindow(ref host, light, films: false, scale: language == "fr" ? 1.5 : 1.0, width: ViewerWindow.MinWidth, height: 680)
        let explorer = unwrap window.explorer
        expect host.app.setLanguage(language)
        host.notify(.LanguageChanged)
        for name in ["Documents", "A file with a descriptive name.txt", "Project notes.md", "Archive.zip"]
        {
            explorer.entries.add({name: name, path: name, attempted: true, directory: name == "Documents"})
        }

        showBoard(ref host, window, "Documents", "Project reference documents")
        window.resize(ViewerWindow.MinWidth, 680)
        explorer.selected = 1
        window.updateCommandState()
        explorer.layoutTools()
        window.applyLayout()

        let address = explorer.address.surfaceRect()
        let tools   = explorer.tools.surfaceRect()
        Swag.require(not explorer.title.isLocallyVisible())
        Swag.require(address.right() <= tools.x and address.width > 0)

        host.keyPress(.F, .Control)
        Swag.require(window.searchGroup.isVisible() and window.searchBox.hasFocus())
        Swag.require(window.searchGroup.surfaceRect().right() < tools.x)
        window.searchBox.setText("missing")
        Swag.require(explorer.shown.isEmpty())
        host.settleAnimations(window)
        var empty = host.render(ref host.surfaceWnd)
        Pixel.Testing.assertImageGolden(ref empty, Format.toString("explorer.empty.encre.%", language == "fr" ? "fr" : "en"))
        window.searchBox.setText("")
        Swag.require(explorer.shown.count == 4)
        host.settleAnimations(window)
        var image = host.render(ref host.surfaceWnd)
        Pixel.Testing.assertImageGolden(ref image, Format.toString("explorer.narrow.encre.%", language == "fr" ? "fr" : "en"))
    }
}

// The sheet floats over the album while the translated tools and hints stay reachable.
#[Swag.TestTag("golden")]
#test
{
    let light    = true
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, light, films: false, width: ViewerWindow.MinWidth, height: 680)
    let explorer = unwrap window.explorer
    for name in ["01 - First track.flac", "02 - Second track.flac"]
    {
        explorer.entries.add({name: name, path: name, attempted: true, duration: 120,
                              music: {title: "Discovery", artist: "Daft Punk", date: "2001", source: "tags"}})
    }

    showBoard(ref host, window, "Music", "Discovery")
    window.resize(ViewerWindow.MinWidth, 680)
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    window.applyLayout()
    let grid       = explorer.grid
    let cover      = grid.albumCover
    let firstTrack = grid.places[0]
    let tools      = explorer.tools.surfaceRect()
    explorer.selected = 0
    window.toggleInformation()
    explorer.revealFilter()
    window.applyLayout()
    Swag.require(grid.board == .Album and explorer.modeMenu.isLocallyVisible())
    Swag.require(grid.albumCover == cover and grid.places[0] == firstTrack)
    Swag.require(grid.albumText.right() <= grid.clientRect().width)
    Swag.require(explorer.tools.surfaceRect() == tools and window.infoSheet.surfaceRect().y >= tools.bottom())
    Swag.require(grid.playButton!.text() == appStrings().explore_Play)
    Swag.require(not window.sendComputeCommandStateEvent(ViewerCommands.AlbumPlay).hidden)
    host.settleAnimations(window)
    var image  = host.render(ref host.surfaceWnd)
    var golden = String.from("explorer.album.narrow.paper")
    #static if #os == Swag.TargetOs.Linux
    {
        golden += ".linux"
    }

    Pixel.Testing.assertImageGolden(ref image, golden)
}

// Folders of every kind read as folders before their contents: films, covers, code, models, a
// folder of folders and an empty one, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host:  Testing.HeadlessHost
    let window   = boardWindow(ref host, true, films: false, width: 880, height: 520)
    let explorer = unwrap window.explorer
    let films    = [boardPicture(120, 176, 0x141A3C, 0xC2561E), boardPicture(120, 176, 0x0A0F0C, 0x2B3D2C), boardPicture(120, 176, 0xE8B27A, 0x7A4A20)]
    let covers   = [boardPicture(120, 120, 0xC94F2C, 0x5B1F10), boardPicture(120, 120, 0x2D6A8A, 0x12304A), boardPicture(120, 120, 0xE3C04B, 0x8A6A12), boardPicture(120, 120, 0x5B3C88, 0x24124A)]
    let models   = [boardPicture(160, 120, 0xF45ADF, 0xA0008F), boardPicture(160, 120, 0x5FC4A8, 0x2B5BE0)]
    let none:  Array!{Image}
    let empty: Array!{string}
    addFolder(ref host, explorer, "Films", 14, ["image", "image", "image"], films)
    addFolder(ref host, explorer, "Albums", 4, ["image", "image", "image", "image"], covers)
    addFolder(ref host, explorer, "Sources", 3, ["file:explorer.swg", "file:lexer.swg", "file:README.md"], none.toSlice())
    addFolder(ref host, explorer, "Models", 2, ["image", "image"], models)
    addFolder(ref host, explorer, "Archive", 9, ["folder", "folder", "folder"], none.toSlice())
    addFolder(ref host, explorer, "Picture", 1, ["image"], [boardPicture(160, 82, 0x285A4B, 0xA8BE76)])
    addFolder(ref host, explorer, "Inbox", 0, empty.toSlice(), none.toSlice())
    explorer.selected = 1
    showBoard(ref host, window, "Documents", "Library")
    Swag.require(explorer.grid.board == .Grid)
    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "explorer.folders.paper")
}

// A mixed folder: every cell the same shape, a picture filling its cell, a film with its length
// in a chip, a folder holding its first items, anything without a picture the faint page of its
// kind with its extension; the name, then one mono line of facts.
#[Swag.TestTag("golden")]
#test
{
    let light    = true
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, light, films: false)
    let explorer = unwrap window.explorer
    fillMixedFolder(ref host, explorer)
    showBoard(ref host, window, "Documents", "Projects")

    // Every tile has the same size and the grid fills the page between its margins.
    let grid = explorer.grid
    Swag.require(not grid.posters and grid.columns == 7)
    Swag.require(grid.tileRect(1).x - grid.tileRect(0).right() == ExplorerGrid.Gap)
    Swag.require(not window.searchBar.isLocallyVisible())
    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "explorer.mixed.paper")

    // A forced presentation does not turn a mixed folder's total into the number of films,
    // albums or photos found among its files.
    for board in [ExplorerBoard.Posters, .Covers, .Grid]
    {
        explorer.forceBoard(true, board)
        Swag.require(grid.board == board)
        Swag.require(Utf8.startsWith(explorer.status.text(), Format.toString(appStrings().explore_Count, explorer.shown.count)))
    }

    Swag.require(explorer.isThumbnailView())
    explorer.forceBoard(false)
    Swag.require(grid.board == .Grid)
}

// A folder of films: upright posters in their own shape, title then year and length, and the
// sheet headed by the poster beside the title, the year and length, and the rating. A film left in
// its middle carries how far it was watched along the foot of its poster, and the sheet's action
// takes it up again there.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, true, films: true)
    let explorer = unwrap window.explorer
    fillFilmFolder(ref host, window, explorer)
    showBoard(ref host, window, "Videos", "Films")
    window.applyLayout()
    let grid       = explorer.grid
    let columns    = grid.columns
    let scrollSize = explorer.scroll.scrollSize
    explorer.showInformation()
    window.applyLayout()
    host.settleAnimations(window)

    Swag.require(grid.posters and grid.tile.y > grid.tile.x)
    Swag.require(Utf8.startsWith(explorer.status.text(), Format.toString(appStrings().explore_Films, 5).toString()))
    Swag.require(window.infoSheet.beside and
                 Utf8.contains(window.infoSheet.text(), "1982") and
                 Utf8.contains(window.infoSheet.text(), "1 h 57") and
                 Utf8.contains(window.infoSheet.text(), Format.toString(appStrings().home_ResumeAt, "1:12:12").toString()))
    Swag.require(grid.tileRect(0).right() < window.infoSheet.surfaceRect().x)
    var image = host.render(ref host.surfaceWnd)
    Swag.require(grid.columns == columns and explorer.scroll.scrollSize == scrollSize)
    Pixel.Testing.assertImageGolden(ref image, "explorer.films.paper")
}

// A music library: square covers, the album, then who made it and when in mono.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false)
    let explorer = unwrap window.explorer
    fillMusicLibrary(ref host, explorer)
    showBoard(ref host, window, "Music", "Albums")
    let grid = explorer.grid
    Swag.require(grid.board == .Covers and grid.tile.x == grid.tile.y)
    Swag.require(Utf8.startsWith(explorer.status.text(), Format.toString("% · %", Format.toString(appStrings().explore_Albums, 8), Format.toString(appStrings().explore_Tracks, 8))))
    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "explorer.music")
}

#[Swag.TestTag("golden")]
#test
{
    let light               = true
    var host:    Testing.HeadlessHost
    let window              = boardWindow(ref host, light, films: false)
    let explorer            = unwrap window.explorer
    let names:   [6] string = ["Discovery", "Random Access Memories", "In Rainbows", "Kid A", "Moon Safari", "Homework"]
    let artists: [6] string = ["Daft Punk", "Daft Punk", "Radiohead", "Radiohead", "Air", "Daft Punk"]
    let years:   [6] string = ["2001", "2013", "2007", "2000", "1998", "1997"]
    let tops:    [6] u32    = [0x2A1A4A, 0x2A2418, 0xF0B050, 0xD8E2EA, 0xEDE6D2, 0x141414]
    let bottoms: [6] u32    = [0xD8508A, 0xC8A040, 0xE04848, 0x5A7A96, 0x7A98C0, 0x3A3A3A]
    for name, index in names
    {
        var picture = index == 5 ? Image.create(1, 1, .RGBA8) :
                      boardPicture(120, 120, tops[index], bottoms[index])
        var entry = ExplorerEntry{name: name, path: name, directory: true, albumTrack: "01.flac",
                                  attempted: true, music: {title: name, artist: artists[index], date: years[index], source: "tags"}}
        entry.texture = host.app.renderer.addImage(ref picture)
        explorer.entries.add(#move entry)
    }

    explorer.selected = 0
    showBoard(ref host, window, "Music", "Albums")
    Swag.require(explorer.grid.board == .Covers)
    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "explorer.albumfolders.paper")
}

// One album: its cover large with Play and Shuffle, then its kind and year, its title, who made
// it, its facts, and its tracks with their lengths in mono, the chosen one led by ▶ on the Arc ground.
#[Swag.TestTag("golden")]
#test
{
    let light    = false
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, light, films: false)
    let explorer = unwrap window.explorer
    fillAlbum(ref host, explorer)
    showBoard(ref host, window, "Music / Daft Punk", "Discovery")
    let grid = explorer.grid
    Swag.require(grid.board == .Album and
                 grid.playButton!.isLocallyVisible() and
                 not explorer.title.isLocallyVisible())
    Swag.require(trackTitle("03 - Digital Love.flac") == "Digital Love")
    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "explorer.album")
}

// Photographs use the same grid as other files, with their names and readings visible.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, true, films: false)
    let explorer = unwrap window.explorer
    fillPhotoFolder(ref host, explorer)
    showBoard(ref host, window, "Pictures", "Brittany 2026")
    let grid = explorer.grid

    grid.hovered = 5
    grid.invalidate()
    Swag.require(grid.board == .Grid and grid.columns > 1)
    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "explorer.photos.paper")
}

// Artwork source stays independent from board organization in either theme.
#[Swag.TestTag("golden")]
#test
{
    let light    = true
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, light, films: true)
    let explorer = unwrap window.explorer
    explorer.setArtworkSource(.Local)
    let names:  [4] string = ["One.mkv", "Two.mkv", "Three.mkv", "Four.mkv"]
    let colors: [4] u32    = [0x24385A, 0xA04030, 0x306040, 0x8A6A28]
    for name, index in names
    {
        addPictured(ref host,
                    explorer,
                    name,
                    boardPicture(192, 108, colors[index], colors[index] + 0x202020),
                    1_000_000_000,
                    117 + index * 60)
    }

    explorer.setKindFilter(.Videos)
    explorer.forceBoard(true, .Grid)
    showBoard(ref host, window, "Videos", "Films")
    Swag.require(explorer.grid.board == .Grid and explorer.previewAspect == ExplorerFilmPreviewAspect)
    Swag.require(explorer.grid.tile.x > explorer.grid.tile.y)
    let settings = expect ThumbnailSettings.decode(explorer.previewSettings)
    Swag.require(settings.localArtworkOnly)
    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "explorer.artwork.paper")
}

// The view options name the selected thumbnail size, and their choices keep that size checked.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false, width: 960, height: 600)
    let explorer = unwrap window.explorer
    explorer.entries.add({name: "notes.txt", path: "notes.txt", attempted: true})
    showBoard(ref host, window, "Documents", "Projects")
    explorer.setMode(.Small)
    host.settleAnimations(window)

    var rendered: u32
    host.app.sigFrame += func|host = ref host, rendered = ref rendered, explorer|(_)
    {
        let sheet = host.capturedOptionSheet()
        if not sheet or deref rendered == 3
        {
            return
        }

        host.finishAnimations()

        if deref rendered == 0
        {
            Swag.require(sheet.page.rows[0].label.text == appStrings().explore_View)
            Swag.require(sheet.page.rows[0].value == appStrings().explore_Small)
            var image = host.render(ref host.surfaceWnd)
            Pixel.Testing.assertImageGolden(ref image, "explorer.view.options.encre")
            Swag.require(sheet.activateRow(appStrings().explore_View))
            host.finishAnimations()
        }
        else
        {
            if deref rendered == 1
            {
                var checked = false
                for ref row in sheet.page.rows where row.label.text == appStrings().explore_Small
                {
                    Swag.require(row.checked)
                    checked = true
                }

                Swag.require(checked)
                host.theme.setLight()
                host.notify(.ThemeChanged)
                host.finishAnimations()
                var modes = host.render(ref host.surfaceWnd)
                Pixel.Testing.assertImageGolden(ref modes, "explorer.view.options.mode.paper")
                sheet.back()
                host.finishAnimations()
                Swag.require(sheet.activateRow(appStrings().explore_ShowTileCaption))
                host.finishAnimations()
            }
            else
            {
                Swag.require(not explorer.showTileCaption)
                var options = host.render(ref host.surfaceWnd)
                Pixel.Testing.assertImageGolden(ref options, "explorer.view.options.display.paper")
                sheet.close()
            }
        }

        deref rendered += 1
    }

    explorer.showModeMenu()
    host.app.sigFrame.clear()
    Swag.require(rendered == 3)
}

#[Swag.TestTag("golden")]
#test
{
    let picturePath = isolatedScopeFixture("png/sample.png")
    defer discardIsolatedScopeFixture(picturePath)
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let codePath = scopeTestFixturePath("cpp/sample.cpp")
    workspace.openScene([picturePath, codePath], .SideBySide)
    openViews(ref host, workspace)
    workspace.selectView(1)
    let window   = workspace.activeDocument()
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    explorer.setShown(true)
    explorer.entries.add({name: "Notes.txt", path: "Notes.txt", size: 864, attempted: true})
    addPictured(ref host, explorer, "Estuary.png", boardPicture(192, 108, 0x294263, 0x52816A), 1600)
    showBoard(ref host, window, "Research", "Field notes")
    explorer.listing.path = "/Research/Field notes"
    explorer.updateBreadcrumb()
    workspace.updateDocumentPath(window, explorer.listing.path)
    window.refreshTitle()
    let rendered = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref rendered, "explorer.cell.encre")
}
