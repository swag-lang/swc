#global private

using Core, Gui, Pixel

#[Swag.TestTag("golden")]
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let path = fileStepText(folder, "01-Dispatch.md", "# Dispatch\n\nThe first set of pages is ready to review.\n")
    discard fileStepFixture(folder, "02-Reference.pdf", "pdf/sample.pdf")
    discard fileStepText(folder, "03-Notes.txt", "Follow up after the review.")
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, true, width: 800, height: 480)
    defer host.shutdown()

    // Age just the indicator clock. Rendering must not deliver the queued open before capture.
    window.navigate(1)
    window.stopTimer(ref window.startupTimer)
    expireViewerLoadingDelay(window)
    Swag.require(window.currentFile == path and fileOrdinal(window) == "1/3")
    var image = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, "file-steps.opening.papier")
}

#[Swag.TestTag("golden")]
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let path    = fileStepText(folder, "A-Agenda.txt", "Meeting agenda")
    let missing = fileStepText(folder, "B-Minutes.txt", "Meeting minutes")
    discard fileStepText(folder, "C-Tasks.md", "# Tasks\n")
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false, width: 800, height: 480)
    defer host.shutdown()
    expect File.delete(missing)
    window.navigate(1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is ViewerErrorView and window.currentFile == missing)
    var image = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, "file-steps.missing.encre")
}

#[Swag.TestTag("golden")]
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let path  = fileStepText(folder, "01-Brief.md", "# Brief\n\nWe will review the field notes before the next expedition.\n")
    let table = fileStepText(folder, "02-Readings.csv", "Station,Height\nNorth,420\nSouth,388\n")
    discard fileStepText(folder, "03-Notes.txt", "Field notes")
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: false, width: 920, height: 520)
    defer host.shutdown()
    workspace.openScene([folder, path], .SideBySide, manual: true)
    openViews(ref host, workspace)
    let scene    = unwrap workspace.scene()
    let explorer = unwrap scene.views[0].document!.explorer
    let reader   = unwrap scene.views[1].document
    completeExplorerCapture(ref host, explorer)
    explorer.columns.set(.Modified, false)     // The dates change with each run.
    explorer.setMode(.Details)
    explorer.listing.path = "/Survey"
    explorer.updateBreadcrumb()
    workspace.setSceneLink(MediaCommands.Explorer, true)
    workspace.selectView(1)
    reader.navigate(1)
    completeQueuedViewerFile(ref host, reader)
    Swag.require(reader.currentFile == table and explorer.entries[explorer.selected].path == table)
    workspace.updateDocumentPath(explorer.window, "/Survey")
    var image = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "file-steps.linked.encre")
}
