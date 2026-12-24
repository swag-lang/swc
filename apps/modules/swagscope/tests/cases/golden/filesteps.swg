#global private

using Core, Gui, Pixel

#[Swag.TestTag("golden")]
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    discard fileStepText(folder, "01-Index.txt", "Project index")
    let path = fileStepText(folder, "02-Field notes.md", "# Field notes\n\nThe fifth survey follows the ridge above the valley.\n\n## Observations\n\n- Strong wind from the west\n- Clear view of the north slope\n")
    discard fileStepText(folder, "03-Readings.csv", "Station,Temperature\nNorth,14\n")
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false, width: 820, height: 500)
    defer host.shutdown()
    Swag.require(window.readingLine.fileSteps.ordinal.text() == "2/3",
                 Format.toString("ordinal %, file %, desired %, siblings %",
                                 window.readingLine.fileSteps.ordinal.text(),
                                 window.currentFile,
                                 window.desiredFile(),
                                 window.siblings.count))
    let steps = window.readingLine.fileSteps
    Swag.require(steps.previous.flags.has(.IconOnly) and steps.next.flags.has(.IconOnly))

    // Both commands publish names during a state refresh. The captured arrows must still be glyphs.
    for button in [steps.previous, steps.next]
    {
        var state = window.sendComputeCommandStateEvent(button.id)
        button.itf.onApplyStateEvent(ref state)
        Swag.require(not button.name.isEmpty())
    }

    Swag.require(steps.previous.position.x == 0 and
                 steps.previous.position.width == Viewer.ReadingCellSize and
                 steps.ordinal.position.x == Viewer.ReadingCellSize and
                 steps.ordinal.position.right() <= steps.next.position.x and
                 steps.next.position.right() == steps.position.width)
    var image   = host.renderSettled(window)
    let options = unwrap Viewer.outerChild(unwrap window.currentActions, trailing: true)
    let zoom    = unwrap Viewer.outerChild(unwrap window.currentInfo, trailing: true)
    let caption = unwrap window.readingLine.caption
    let gap     = window.themeMetrics().action_Gap
    Swag.require(caption.icon.isValid())
    Swag.require(zoom.surfaceRect().x == options.surfaceRect().right() + gap)
    Swag.require(steps.previous.surfaceRect().x == zoom.surfaceRect().right() + gap)
    Swag.require(steps.position.right() == window.readingLine.clientRect().right())
    Pixel.Testing.assertImageGolden(ref image, "file-steps.middle.encre")
}

#[Swag.TestTag("golden")]
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let path = fileStepText(folder, "A-Ventes.csv", "Produit,Quantité\nPapier,12\nEncre,4\n")
    discard fileStepText(folder, "B-Stock.txt", "Stock disponible")
    let otherFolder = Path.combine(folder, "Notes")
    expect Directory.create(otherFolder)
    let other = fileStepText(otherFolder, "Notes.md", "# Inventaire\n\nVérifier le stock avant la commande.\n")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 750, height: 440)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    expect host.app.setLanguage("fr")
    defer expect host.app.setLanguage(ReferenceLanguage)
    workspace.openScene([path, other], .SideBySide, manual: true)
    openViews(ref host, workspace)
    let window = workspace.activeDocument()
    Swag.require(window.readingLine.fileSteps.ordinal.toolTip == "Fichier 1 sur 2",
                 Format.toString("ordinal %, file %, source count %",
                                 window.readingLine.fileSteps.ordinal.toolTip,
                                 window.currentFile,
                                 window.folderFiles.count))
    Swag.require(not window.readingLine.fileSteps.previous.isEnabled() and window.readingLine.fileSteps.next.isEnabled())
    var image = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "file-steps.endpoint.papier")
}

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
    Swag.require(window.currentFile == path and window.readingLine.fileSteps.ordinal.text() == "1/3")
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
    explorer.setMode(.Names)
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
