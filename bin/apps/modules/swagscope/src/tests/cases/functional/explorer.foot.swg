#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui

// Requires every explorer foot and every viewer reading line of the scene to be one row: the same
// top, height and bottom inset relative to their own cell, and the same centre for their text.
func requireOneFootRow(workspace: *ViewerWorkspace)
{
    let scene   = unwrap workspace.scene()
    var rows    = 0
    var top     = 0.0_f32
    var height  = 0.0_f32
    var gap     = 0.0_f32
    var centre  = 0.0_f32
    var viewers = 0
    var folders = 0
    for ref view in scene.views
    {
        let document = unwrap view.document
        let cell     = document.surfaceRect().bottom()
        var rect     = Math.Rectangle{}
        var text     = Math.Rectangle{}
        if document.isExploring()
        {
            let explorer = unwrap document.explorer
            Swag.require(explorer.foot.isLocallyVisible())
            rect    = explorer.foot.surfaceRect()
            text    = explorer.footLabel.surfaceRect()
            folders += 1
        }
        else
        {
            Swag.require(document.readingLine.isLocallyVisible())
            rect    = document.readingLine.surfaceRect()
            text    = document.readingLine.details.surfaceRect()
            viewers += 1
        }

        if rows == 0
        {
            top    = cell - rect.y
            height = rect.height
            gap    = cell - rect.bottom()
            centre = cell - text.vertCenter()
        }
        else
        {
            Swag.require(cell - rect.y == top)
            Swag.require(rect.height == height)
            Swag.require(cell - rect.bottom() == gap)
            Swag.require(cell - text.vertCenter() == centre)
        }

        rows += 1
    }

    Swag.require(folders > 0 and viewers > 0)
    Swag.require(height == ViewerReadingLine.Height and gap == ViewerReadingLine.BottomInset)
}

// Opens `paths` as one scene of `layout` and settles every cell.
func footScene(host: *Testing.HeadlessHost, light: bool, width: u32, paths: [..] const String, layout = SceneLayout.SideBySide)->*ViewerWorkspace
{
    let workspace = testWorkspace(host, light: light, width: width, height: 640)
    workspace.openScene(paths, layout, manual: true)
    openViews(host, workspace)
    let scene = unwrap workspace.scene()
    for ref view in scene.views where view.document!.isExploring()
    {
        completeExplorer(host, unwrap view.document.explorer)
    }

    discard host.renderSettled(ref host.surfaceWnd)
    return workspace
}

// The foot of an explorer cell and the reading line of a viewer cell are one row, in both themes,
// in wide and in narrow cells.
#test
{
    let root   = Testing.tempFilePath("scope-foot-row-", "")
    let nested = Path.combine(root, "Nested")
    expect Directory.create(nested, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(Path.combine(root, "Alpha.txt"), "Alpha")
    discard expect File.writeAllText(Path.combine(nested, "Beta.txt"), "Beta")
    let notes = scopeTestFixturePath("txt/comprehensive.txt")

    for width, index in [1280_u32, 420]
    {
        var host: Testing.HeadlessHost
        let workspace = footScene(ref host, index == 1, width, [root, notes])
        defer host.shutdown()
        requireOneFootRow(workspace)
    }

    // Three columns: two chained explorers and a viewer.
    var host: Testing.HeadlessHost
    let workspace = footScene(ref host, true, 960, [root, nested, notes])
    defer host.shutdown()
    requireOneFootRow(workspace)
}

// A vacant cell beside the explorer and the viewer changes neither of their rows.
#test
{
    let root = Testing.tempFilePath("scope-foot-vacant-", "")
    expect Directory.create(root, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(Path.combine(root, "Alpha.txt"), "Alpha")

    var host: Testing.HeadlessHost
    let workspace = footScene(ref host, false, 1080, [root, scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("srt/sample.srt")], .Grid2)
    defer host.shutdown()
    let scene = unwrap workspace.scene()
    var point = workspace.localToSurface(workspace.gridCellRect(scene, 3).center())
    host.surface.surfaceToScreen(ref point)
    host.click(point)
    Swag.require(workspace.vacancy and workspace.vacantCell == 3 and scene.views.count == 3)
    requireOneFootRow(workspace)
}
