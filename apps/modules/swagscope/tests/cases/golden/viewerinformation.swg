#global private

using Core, Gui, Pixel, Audio, Swagscope.Viewers

// A poster for a film no provider made: an evening sky, its sun and three ranges of mountains.
private func filmPoster()->Image
{
    const Width  = 300
    const Height = 450
    var bytes: Array!{u8}
    bytes.resize(cast(u64, Width * Height * 3))
    for row in Height
    {
        // The rows of an image run from the bottom up.
        let y = cast(f32, Height - 1 - row) / Height
        for column in Width
        {
            let x     = cast(f32, column) / Width
            var color = Math.Vector3{0.11 + 0.85 * y, 0.17 + 0.38 * y, 0.36 + 0.02 * y}
            let sunX  = x - 0.62
            let sunY  = (y - 0.42) * 1.5
            if sunX * sunX + sunY * sunY < 0.022
            {
                color = {0.99, 0.85, 0.58}
            }

            for range in 3
            {
                let depth = cast(f32, range)
                let ridge = 0.52 + 0.14 * depth + 0.06 * Math.sin(x * (7 + 3 * depth) + 1.7 * depth) + 0.025 * Math.sin(x * 23 + depth)
                if y > ridge
                {
                    color = {0.34 - 0.13 * depth, 0.27 - 0.08 * depth, 0.40 - 0.11 * depth}
                }
            }

            let at = cast(u64, (row * Width + column) * 3)
            bytes[at]     = cast(u8, Math.clamp(color.x, 0, 1) * 255)
            bytes[at + 1] = cast(u8, Math.clamp(color.y, 0, 1) * 255)
            bytes[at + 2] = cast(u8, Math.clamp(color.z, 0, 1) * 255)
        }
    }

    return Image.create(Width, Height, .RGB8, bytes.toSlice())
}

// A cover for a record no one released: rings around a warm centre.
private func recordCover()->Image
{
    const Side = 400
    var bytes: Array!{u8}
    bytes.resize(cast(u64, Side * Side * 3))
    for row in Side
    {
        for column in Side
        {
            let x      = cast(f32, column) / Side - 0.5
            let y      = cast(f32, row) / Side - 0.5
            let radius = Math.sqrt(x * x + y * y)
            let ring   = 0.5 + 0.5 * Math.sin(radius * 70)
            let at     = cast(u64, (row * Side + column) * 3)
            bytes[at]     = cast(u8, 40 + 190 * ring * (1 - radius))
            bytes[at + 1] = cast(u8, 52 + 90 * ring * (1 - radius))
            bytes[at + 2] = cast(u8, 78 + 60 * radius)
        }
    }

    return Image.create(Side, Side, .RGB8, bytes.toSlice())
}

// Photographs the film with everything the providers can tell of it.
private func photographFilm(light: bool, golden: string)
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, picturedFixture("mp4/glint-aac-mjpeg.mp4"), light, 1100, 700)
    window.onlineMovies = false
    window.concealViewerBar()
    window.toggleInformation()
    completeInformation(ref host, window)
    pinVideoFrame(assume cast(*Viewers.Film.Panel, window.currentView), 0)
    let poster = filmPoster()
    let entry  = ref window.information.entry
    entry.media.setMovie({title: "Northbound", date: "2024", imdbRating: "8.1/10", genre: "Adventure, Drama",
                          overview: "After the last ferry leaves, a retired cartographer and her grandson follow an unfinished map along the northern coast, looking for a lighthouse nobody remembers building.",
                          director: "Avery Morgan", actors: "Alex Rivera, Robin Blake, Sam Okafor, Noor Lindqvist", sources: "Apple, Wikidata, IMDb"})
    entry.texture = host.app.renderer.addImage(ref poster)
    pinInformationDates(window)
    window.information.describe(window.infoSheet)
    window.layoutFloatingParts()
    photographViewer(ref host, window, golden)
}

// Photographs a track with its cover, its record and its artist.
private func photographTrack(light: bool, golden: string)
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, picturedFixture("wav/pacman-beginning.wav"), light, 1100, 700)
    window.onlineMusic = false
    window.siblings.clear()
    window.siblings.add(window.currentFile)
    window.siblingIndex  = 0
    window.siblingsDirty = false
    window.layoutFileInfo()
    window.toggleInformation()
    completeInformation(ref host, window)
    let cover = recordCover()
    let entry = ref window.information.entry
    entry.media.setMusic({title: "Tidal Hours", track: "Slow Lanterns", artist: "The Harbour Lights", albumArtist: "The Harbour Lights", date: "2019", source: "musicbrainz"})
    entry.texture = host.app.renderer.addImage(ref cover)
    pinInformationDates(window)
    window.information.describe(window.infoSheet)
    window.layoutFloatingParts()
    photographViewer(ref host, window, golden)
}

// A film with its poster, rating, genres, story and cast stands beside the picture it plays.
#[Swag.TestTag("golden")]
#test
{
    photographFilm(false, "viewer.information.film.encre")
}

// A track with its cover stands beside its player.
#[Swag.TestTag("golden")]
#test
{
    photographTrack(true, "viewer.information.track.papier")
}

// A film's media page keeps a stable panel height in Encre.
#[Swag.TestTag("golden")]
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, picturedFixture("mp4/glint-aac-mjpeg.mp4"), false, 960, 640)
    window.onlineMovies = false
    window.concealViewerBar()
    window.toggleInformation()
    completeInformation(ref host, window)
    let view = assume cast(*Viewers.Film.Panel, window.currentView)
    pinVideoFrame(view, 0)
    window.information.entry.media.setMovie({title: "Northbound", date: "2024", imdbRating: "8.1/10",
                                             overview: "A quiet journey through the northern coast.",
                                             director: "Avery Morgan", actors: "Alex Rivera, Robin Blake", sources: "Apple"})
    pinInformationDates(window)
    window.information.describe(window.infoSheet)
    window.layoutFloatingParts()
    photographViewer(ref host, window, "viewer.information.movie.encre")
}

// A recording's technical page shares the same placement, with the player remaining visible in Papier.
#[Swag.TestTag("golden")]
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, picturedFixture("wav/pacman-beginning.wav"), true, 960, 640)
    window.onlineMusic = false

    // Keep the footer's file position independent of the shared WAV fixture directory.
    window.siblings.clear()
    window.siblings.add(picturedFixture("mp3/sample.mp3"))
    window.siblings.add(window.currentFile)
    window.siblings.add(picturedFixture("wav/sample.wav"))
    window.siblingIndex  = 1
    window.siblingsDirty = false
    window.layoutFileInfo()
    Swag.require(window.readingLine.fileSteps.ordinal.text() == "2/3")

    window.toggleInformation()
    completeInformation(ref host, window)
    pinInformationDates(window)
    window.information.location = "fixtures"
    window.information.describe(window.infoSheet)
    window.infoSheet.selectPage(1)
    window.layoutFloatingParts()
    photographViewer(ref host, window, "viewer.information.sound.papier")
}

// Full-screen information leaves the complete transport usable and keeps both vertical margins.
#[Swag.TestTag("golden")]
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, picturedFixture("mp4/glint-aac-mjpeg.mp4"), true, 960, 640)
    window.onlineMovies = false
    window.toggleInformation()
    completeInformation(ref host, window)
    pinVideoFrame(assume cast(*Viewers.Film.Panel, window.currentView), 0)
    window.information.entry.media.setMovie({title: "Northbound", date: "2024"})
    pinInformationDates(window)
    window.information.describe(window.infoSheet)
    window.infoSheet.selectPage(1)
    let viewport = host.surface.position
    window.setFullScreen(true)
    host.surface.showNormalAt(viewport)
    Swag.require(window.themeIndex == cast(u32, AppearanceTheme.Light) and host.app.appearance == .Light)
    Swag.require(host.theme.colors.ground == ThemeColors.papierPalette().ground)
    window.applyLayout()
    window.revealViewerBar()
    window.layoutFloatingParts()
    let inset = window.themeMetrics().floating_Inset
    Swag.require(window.infoSheet.position.bottom() + inset <= window.viewerBar.position.y)
    photographViewer(ref host, window, "viewer.information.fullscreen.papier")
}
