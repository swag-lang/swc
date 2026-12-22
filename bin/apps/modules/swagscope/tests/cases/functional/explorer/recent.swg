#global private

using Core, Gui

// Places and the file viewer both close the current Explorer visit.
#test
{
    var host: Testing.HeadlessHost
    host.setup(880, 560)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let root   = expect Path.absolute(scopeTestFixtureDirectory())
    let text   = Path.combine(root, "txt")
    let images = Path.combine(root, "png")

    window.openExplorer(root)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.navigate(text)
    completeExplorer(ref host, explorer)
    Swag.require(Path.equals(explorer.recentFolder(), text), "the current visit must expose its absolute directory")
    Swag.require(window.exploredFolders.isEmpty())

    window.sendCommandEvent(ViewerCommands.Places)
    Swag.require(window.isExploring() and explorer.showingPlaces())
    Swag.require(window.exploredFolders.count == 1 and Path.equals(window.exploredFolders[0], text))

    window.openExplorer(images)
    completeExplorer(ref host, explorer)
    window.openFile(Path.combine(images, "title.png"))
    completeQueuedViewerFile(ref host, window)
    Swag.require(not window.isExploring())
    Swag.require(window.exploredFolders.count == 2 and Path.equals(window.exploredFolders[0], images))
}

// A suspended tab remembers its folder only when it is closed.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    let root   = expect Path.absolute(scopeTestFixtureDirectory())
    let text   = Path.combine(root, "txt")

    window.openExplorer(root)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.navigate(text)
    completeExplorer(ref host, explorer)

    workspace.newTab()
    let home = workspace.activeDocument().home
    completeHomeFolders(ref host, home)
    Swag.require(window.exploredFolders.isEmpty() and home.places.isEmpty())
    workspace.closeScene(0)
    completeHomeFolders(ref host, home)
    Swag.require(window.exploredFolders.count == 1 and Path.equals(window.exploredFolders[0], text))
    Swag.require(home.places.count == 1 and Path.equals(home.places[0].folder, text))
}

// Closing the application persists the folder of the live Explorer.
#test
{
    let state = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-recent-%.scc", Guid64.random()))
    defer catch File.delete(state)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    host.app.setStatePath(state)
    let root = expect Path.absolute(scopeTestFixtureDirectory())
    let text = Path.combine(root, "txt")

    workspace.primary.openExplorer(root)
    let explorer = unwrap workspace.primary.explorer
    completeExplorer(ref host, explorer)
    explorer.navigate(text)
    completeExplorer(ref host, explorer)
    Swag.require(workspace.primary.exploredFolders.isEmpty())

    workspace.destroy()
    host.pump()

    let reopened = ViewerWorkspace.create(ref host.surfaceWnd, createViewerPluginRegistry())
    expect host.app.loadState()
    Swag.require(reopened.primary.exploredFolders.count == 1 and Path.equals(reopened.primary.exploredFolders[0], text))
}
