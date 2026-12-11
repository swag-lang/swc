#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel

// Selected provider data follows the current language and disappears on a local entry.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(880, 420)
    shipFrame(ref host)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    registerAppStrings(ref host.app.resources)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.onlineMusic  = false
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    explorer.entries.add({name: "Blade Runner.mkv", attempted: true,
                          movie: {title: "Blade Runner", imdbRating: "8.1/10", director: "Ridley Scott", actors: "Harrison Ford"}})
    explorer.entries.add({name: "notes.txt", attempted: true})
    let artwork = expect Image.load(Path.combine(testSourceRoot(#curlocation), "fixtures", "png/title.png"))
    explorer.entries[0].texture = host.app.renderer.addImage(ref artwork)
    explorer.fill()
    explorer.setShown(true)
    explorer.grid.select(0)
    explorer.showInformation()
    window.applyLayout()
    Swag.require(window.infoSheet.isVisible())
    Swag.require(Utf8.contains(window.infoSheet.text(), "8.1 IMDb"))
    Swag.require(Utf8.contains(window.infoSheet.text(), "Director\nRidley Scott"))
    let english = host.render(window)
    Pixel.Testing.assertImageGolden(ref english, "explorer.movie")

    discard expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    explorer.entries[0].movie = {title: "Blade Runner", imdbRating: "8.1/10", director: "Ridley Scott", actors: "Harrison Ford"}
    explorer.showMediaInfo()
    Swag.require(Utf8.contains(window.infoSheet.text(), "8.1 IMDb"))
    Swag.require(Utf8.contains(window.infoSheet.text(), "Distribution\nHarrison Ford"))
    explorer.entries[0].movie.imdbRating = "8.2/10"
    explorer.entries[0].movie.date       = "1982-06-25"
    explorer.entries[0].movie.overview   = "Un détective dans le futur."
    explorer.showMediaInfo()
    Swag.require(Utf8.contains(window.infoSheet.text(), "8.2 IMDb"))
    Swag.require(Utf8.contains(window.infoSheet.text(), "1982"))
    Swag.require(Utf8.contains(window.infoSheet.text(), "Un détective dans le futur."))
    explorer.entries[1].music = {title: "Discovery", artist: "Daft Punk", date: "2001-03-12"}
    explorer.grid.select(1)
    Swag.require(Utf8.contains(window.infoSheet.text(), "Discovery"))
    Swag.require(Utf8.contains(window.infoSheet.text(), "Daft Punk"))
    Swag.require(Utf8.contains(window.infoSheet.text(), "2001-03-12"))
    explorer.entries[1].music = {}
    explorer.showMediaInfo()
    Swag.require(Utf8.contains(window.infoSheet.text(), "notes.txt"))
}

// The film's technical page uses the same sheet and clear readings in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(880, 640)
    host.theme.setLight()
    host.notify(.ThemeChanged)
    shipFrame(ref host)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    explorer.entries.add({name: "Northbound.mp4", size: 82_000_000, attempted: true,
                          movie: {title: "Northbound", date: "2024"}})
    with let technical = ref explorer.entries[0].technical
    {
        .add(.Format, "MPEG-4")
        .add(.Codec, "H.264 / AVC")
        .add(.Dimensions, "1920 × 1080 px")
        .add(.AspectRatio, "16:9")
        .add(.AverageFrameRate, "23.976 fps")
        .add(.FrameRateRatio, "24000/1001")
        .add(.Frames, "2,880")
        .add(.Bitrate, "4,560 kb/s")
    }

    explorer.fill()
    explorer.setShown(true)
    explorer.grid.select(0)
    explorer.showInformation()
    window.infoSheet.selectPage(1)
    window.applyLayout()
    var image = host.render(window)
    Pixel.Testing.assertImageGolden(ref image, "explorer.movie.technical.paper")
}

// The correction prompt fits a two-sentence explanation at normal and scaled DPI.
#[Swag.TestTag("golden")]
#test
{
    for scale in [1.0_f32, 1.5_f32]
    {
        var host: Testing.HeadlessHost
        host.setup(900, 700, scale)
        shipFrame(ref host)
        registerAppStrings(ref host.app.resources)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.onlineMovies = false
        window.onlineMusic  = false
        let explorer = Explorer.create(window.documentPanel, window)
        window.explorer       = explorer
        window.explorerActive = true
        let musicDialog = explorer.createMusicChoiceDialog("48140466-cff6-3222-bd55-63c27e43190d")
        musicDialog.applyLayout()
        Swag.require(musicDialog.text() == "48140466-cff6-3222-bd55-63c27e43190d")
        Swag.require(musicDialog.label.itf.measureContent(Math.Point{musicDialog.label.position.width, 0}).y <= musicDialog.label.position.height + 0.5)
        if scale == 1.0
        {
            var image = host.renderSurface(unwrap musicDialog.surface)
            Pixel.Testing.assertImageGolden(ref image, "explorer.music.choice")
        }

        musicDialog.surface!.destroy()
        host.pump()
    }
}
