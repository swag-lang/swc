#global #[Swag.StrictSafety]
#global private

using Core, Gui, Pixel

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 1180, height: 520)
    defer host.shutdown()
    let root   = Testing.tempFilePath("scope-explorer-chain-", "")
    let nested = Path.combine(root, "Design")
    expect Directory.create(nested, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(Path.combine(root, "Brief.txt"), "Brief")
    discard expect File.writeAllText(Path.combine(nested, "Notes.txt"), "Design notes")
    workspace.openScene([root, nested, scopeTestFixturePath("cpp/sample.cpp")], .SideBySide, manual: true)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    workspace.setSceneLink(MediaCommands.Explorer, true)
    Swag.require(scene.linked and scene.links.explorer)
    for index in 2
    {
        let explorer = unwrap scene.views[index].document!.explorer
        completeExplorerCapture(ref host, explorer)
        explorer.listing.path = index == 0 ? "/Projects" : "/Projects/Design"
        explorer.updateBreadcrumb()
        explorer.columns.set(.Modified, false)     // The dates change with each run.
        explorer.setMode(.Details)
    }

    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.chain.encre")
}

// The Explorer, Explorer and File setup shows two linked Explorers and the file they open.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 1180, height: 520)
    defer host.shutdown()
    let root   = Testing.tempFilePath("scope-explorer-setup-", "")
    let nested = Path.combine(root, "Design")
    expect Directory.create(nested, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(Path.combine(root, "Brief.txt"), "Brief")
    let notes = Path.combine(nested, "Notes.cpp")
    discard expect File.writeAllText(notes, "// Design notes\nint answer()\n{\n    return 42;\n}\n")
    workspace.openDocument(notes)
    openViews(ref host, workspace)
    Swag.require(workspace.primary.runCommand(SceneCommands.ExplorerExplorerFile))
    let scene = unwrap workspace.scene()
    Swag.require(scene.layout == .Columns3 and scene.views.count == 3)
    for cell in 2
    {
        let explorer = unwrap scene.views[scene.viewInCell(cell)].document!.explorer
        completeExplorerCapture(ref host, explorer)
        explorer.listing.path = "/Projects/Design"
        explorer.updateBreadcrumb()
        explorer.columns.set(.Modified, false)     // The dates change with each run.
        explorer.setMode(.Details)
    }

    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.setup.explorers.paper")
}

// A short text file in the narrow file cell of the Explorer, Explorer and File setup keeps its
// words on lines of a readable length, whatever the width of the window it was first opened in.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 1500, height: 420)
    defer host.shutdown()
    let root = Testing.tempFilePath("scope-explorer-text-", "")
    expect Directory.create(root, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    let notes = Path.combine(root, "Notes.txt")
    discard expect File.writeAllText(notes, "Short notes about the calibration run, written down while the sample labels were replaced.\nSecond line of plain words.\n")
    workspace.openDocument(notes)
    openViews(ref host, workspace)
    Swag.require(workspace.primary.runCommand(SceneCommands.ExplorerExplorerFile))
    let scene = unwrap workspace.scene()
    openViews(ref host, workspace)
    for cell in 2
    {
        let explorer = unwrap scene.views[scene.viewInCell(cell)].document!.explorer
        completeExplorerCapture(ref host, explorer)
        explorer.listing.path = "/Projects/Design"
        explorer.updateBreadcrumb()
        explorer.columns.set(.Modified, false)     // The dates change with each run.
        explorer.setMode(.Details)
    }

    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.setup.explorerfile.text.encre")
}
