#global private

using Core, Gui, Pixel

// The pictures of the Silence charter's Scope section, rendered by the real window.
//
// Every scenario is built here from generated fixtures (gradient pictures, tiny generated files,
// no real artwork and no network) and rendered at 1280 x 800, the size of the charter pictures.
// The golden images are named `charter.<picture>.png`; `tools/design/refresh-charter-images.py` copies them to
// `docs/design/silence/imgs/<picture>.png`. The palette of each scenario is fixed: Encre for
// the pictures named `scope.*.png`, Papier for those named `scope.*.paper.png`.

// A mixed folder, shown on the palette of `light`.
func charterMixed(light: bool, name: string)
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, light, films: false)
    let explorer = unwrap window.explorer
    fillMixedFolder(ref host, explorer)
    showBoard(ref host, window, "Documents", "Projects")
    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, name)
}

#[Swag.TestTag("golden")]
#test { charterMixed(false, "charter.scope.explorer.mixed") }

#[Swag.TestTag("golden")]
#test { charterMixed(true, "charter.scope.explorer.mixed.paper") }

// One album, shown on the palette of `light`.
func charterAlbum(light: bool, name: string)
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, light, films: false)
    let explorer = unwrap window.explorer
    fillAlbum(ref host, explorer)
    showBoard(ref host, window, "Music / Daft Punk", "Discovery")
    Swag.require(explorer.grid.board == .Album)
    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, name)
}

#[Swag.TestTag("golden")]
#test { charterAlbum(false, "charter.scope.explorer.album") }

#[Swag.TestTag("golden")]
#test { charterAlbum(true, "charter.scope.explorer.album.paper") }

// A folder of films, its first one chosen and its sheet open, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: true)
    let explorer = unwrap window.explorer
    fillFilmFolder(ref host, window, explorer)
    showBoard(ref host, window, "Videos", "Films")
    window.applyLayout()
    explorer.showInformation()
    window.applyLayout()
    host.settleAnimations(window)
    Swag.require(explorer.grid.posters and window.infoSheet.beside)
    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "charter.scope.explorer.films")
}

// A music library of covers, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false)
    let explorer = unwrap window.explorer
    fillMusicLibrary(ref host, explorer)
    showBoard(ref host, window, "Music", "Albums")
    Swag.require(explorer.grid.board == .Covers)
    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "charter.scope.explorer.music")
}

// A folder of photographs as a mosaic, one of them under the pointer, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false)
    let explorer = unwrap window.explorer
    fillPhotoFolder(ref host, explorer)
    showBoard(ref host, window, "Pictures", "Brittany 2026")
    let grid = explorer.grid
    grid.hovered = 5
    grid.invalidate()
    Swag.require(grid.board == .Grid and grid.columns > 1)
    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "charter.scope.explorer.photos")
}

// An archive with a member chosen and its sheet open, on the palette of `light`.
func charterArchive(light: bool, name: string)
{
    var host: Testing.HeadlessHost
    defer g_ExplorerClock = {}
    let window = archiveSheetPage(ref host, light)
    var image  = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, name)
}

#[Swag.TestTag("golden")]
#test { charterArchive(false, "charter.scope.archive") }

#[Swag.TestTag("golden")]
#test { charterArchive(true, "charter.scope.archive.paper") }

// Three cells of a side-by-side scene chained left to right: an explorer on a folder, a second
// explorer on the folder chosen in the first, and a viewer on the file chosen in the second, in
// Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 1280, height: 800)
    defer host.shutdown()
    let root   = Testing.tempFilePath("scope-charter-chain-", "")
    let nested = Path.combine(root, "Design")
    expect Directory.create(nested, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(Path.combine(root, "Brief.txt"), "Brief")
    discard expect File.writeAllText(Path.combine(root, "Budget.csv"), "Item,Cost\nPaper,12\nInk,30\n")
    discard expect File.writeAllText(Path.combine(root, "Schedule.txt"), "Monday: review\nFriday: ship\n")
    discard expect File.writeAllText(Path.combine(nested, "Palette.txt"), "Encre\nPapier\n")
    let notes = Path.combine(nested, "Notes.md")
    discard expect File.writeAllText(notes, "# Design notes\n\nThe window shows the document and nothing else.\n\n## Motion\n\nWhat floats arrives and leaves.\n\n- Every command is an entry of the lens.\n- Every color comes from a palette token.\n")
    workspace.openScene([root, nested, notes], .SideBySide, manual: true)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    workspace.setSceneLink(MediaCommands.Explorer, true)
    Swag.require(scene.linked and scene.links.explorer)
    for index in 2
    {
        let explorer = unwrap scene.views[index].document!.explorer
        completeExplorerCapture(ref host, explorer)
        explorer.listing.path = index == 0 ? "/Projects" : "/Projects/Design"

        // The files were just written: their dates are not those of the picture.
        for ref entry in explorer.entries
        {
            entry.when = {2026, 10, 12, 14, 26, 0, 0}
        }

        explorer.updateBreadcrumb()
        explorer.setMode(.Details)
    }

    let image = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "charter.scope.chain.paper")
}

// A vacant cell of a grid scene, which invites instead of showing the home, in Encre.
#[Swag.TestTag("golden")]
#test
{
    let picture = isolatedScopeFixture("png/sample.png")
    defer discardIsolatedScopeFixture(picture)
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: false, width: 1280, height: 800)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("cpp/sample.cpp"), picture, scopeTestFixturePath("srt/sample.srt")], .Grid2)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    var point = workspace.localToSurface(workspace.gridCellRect(scene, 3).center())
    host.surface.surfaceToScreen(ref point)
    host.click(point)
    Swag.require(workspace.vacancy and workspace.vacantCell == 3 and scene.views.count == 3)
    let image = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "charter.scope.vacant")
}

// The home of a first launch, without history: the mark, the invitation, the two actions and the
// system's places, in Encre. The places are two generated folders.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 720)
    shipFrame(ref host)
    host.app.setAppIcon(expect Image.decode(".png", AppIcon))
    host.theme.setDark()
    host.notify(.ThemeChanged)

    let root = Testing.tempFilePath("scope-charter-home-", "")
    expect Directory.create(Path.combine(root, "Documents"), recurse: true)
    expect Directory.create(Path.combine(root, "Pictures"), recurse: true)
    defer discard catch Directory.delete(root, recurse: true)

    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.resize(960, 720)
    window.recent.clear()
    window.recentOpened.clear()
    window.exploredFolders.clear()
    window.systemPlaces.clear()
    window.systemPlaces.add(Path.combine(root, "Documents"))
    window.systemPlaces.add(Path.combine(root, "Pictures"))
    window.home.now = HomeNow
    window.showEmpty(appStrings().ui_DropTitle)
    window.applyLayout()
    completeHomePreviews(ref host, window.home)
    Swag.require(window.home.places.count == 2 and window.home.layout().places.height > 0)
    var image = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, "charter.scope.home")
}
