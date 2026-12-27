#global private

using Core, Gui, Pixel

// The archive page of the charter and its golden: a member chosen, its sheet open, its picture not asked for.
internal func archiveSheetPage(host: *Testing.HeadlessHost, light: bool)->*ViewerWindow
{
    let window   = archivePage(host, light)
    let explorer = unwrap window.explorer
    Swag.require(explorer.extractAll.isLocallyVisible() and explorer.extractAll.flags.has(.IconOnly) and explorer.extractAll.toolTip == appStrings().cmd_ExtractAll)
    for ref entry in explorer.entries
    {
        Swag.require(entry.directory and entry.modified.length == 16)
    }

    // The chosen member, its picture not asked for so the page holds still.
    explorer.navigate(explorer.listing.path, "docs/")
    completeExplorerCapture(host, explorer)
    explorer.address.breadcrumb.clear()
    explorer.address.breadcrumb.addItem("zip/archive.zip")
    explorer.address.breadcrumb.addItem("docs", hasArrow: false)
    explorer.address.refreshPath()
    for ref entry in explorer.entries
    {
        entry.attempted = true
    }

    explorer.selected = 0
    explorer.fill()
    explorer.showInformation()
    completeInformation(host, window)
    Swag.require(not explorer.title.isLocallyVisible())
    let sheet = window.infoSheet.text()
    Swag.require(Utf8.contains(sheet, appStrings().cmd_OpenChosen) and Utf8.contains(sheet, appStrings().cmd_Extract))
    Swag.require(Utf8.contains(sheet, "CRC-32"))
    window.applyLayout()
    return window
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    defer g_ExplorerClock = {}
    let window = archiveSheetPage(ref host, false)
    var image  = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, "explorer.archive")
    var frame = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref frame, "explorer.frame.encre")
}

// A listing failure uses the page's readable center instead of the narrow status line.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    host.surface.updateFlags(SurfaceFlags.StandardWindow | SurfaceFlags.NoShadow)
    host.theme.setLight()
    host.notify(.ThemeChanged)

    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(Path.combine(testSourceRoot(#curlocation), "fixtures"))
    let explorer = unwrap window.explorer
    completeExplorerCapture(ref host, explorer)
    explorer.showListingFailure("The filename, directory name, or volume label syntax is incorrect.")
    if explorer.details.started
    {
        explorer.details.task.wait()
        host.pump()
    }

    explorer.fill()
    explorer.applyLayout()
    window.applyLayout()
    Swag.require(explorer.footLabel.text().count == 0 and not explorer.footSpace.isLocallyVisible())

    var image = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, "explorer.failure.paper")
}
