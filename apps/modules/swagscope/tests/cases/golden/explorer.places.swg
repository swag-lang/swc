#global private

using Core, Gui, Pixel

// Places replaces the folder listing within the same Explorer and keeps its navigation.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 900, height: 490)
    defer host.shutdown()
    let window = workspace.primary
    window.home.useSystemPlaces = true
    for folder in ["cpp", "txt", "pdf", "png", "srt", "wav"]
    {
        // The Explorer records normalized paths, and Places compares the two.
        var place = scopeTestFixturePath(folder)
        Path.normalize(ref place)
        window.systemPlaces.add(place)
    }

    window.pinnedFolders.add(scopeTestFixturePath("txt"))
    window.openExplorer(scopeTestFixturePath("cpp"))
    let explorer = unwrap window.explorer
    completeExplorerCapture(ref host, explorer)
    Swag.require(window.runCommand(ViewerCommands.Places))
    let places = unwrap explorer.placesPage
    completeHomeFolders(ref host, places)
    Swag.require(explorer.showingPlaces() and
                 not window.sendComputeCommandStateEvent(ViewerCommands.Back).disabled and
                 window.sendComputeCommandStateEvent(ViewerCommands.Up).disabled)
    Swag.require(not places.openButton.isVisible() and not explorer.modeMenu.isVisible())
    Swag.require(places.places.count == 7 and
                 places.places[0].group == .Pinned and
                 places.places[2].group == .Folders)

    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "explorer.places.paper")
}

// An empty linked reader names the double click at the minimum window width.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: ViewerWindow.MinWidth, height: 490)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)

    let window = workspace.primary
    window.openExplorer(scopeTestFixturePath("cpp"))
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.columns.set(.Modified, false)     // The dates change with each run.
    explorer.setMode(.Details)
    Swag.require(window.runCommand(SceneCommands.ExplorerPane))
    let content = unwrap workspace.scene()!.views[1].document
    Swag.require(content.home.isVacant() and content.home.empty!.openButton.isVisible())
    settleExplorer(ref host, explorer.window, explorer)

    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "explorer.linked.empty.encre.fr")
}
