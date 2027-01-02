#global #[Swag.StrictSafety]
#global private

using Core, Gui, Pixel

// The selection sheet shows the document's own page art after a keyboard scroll.
#[Swag.TestTag("golden")]
#test
{
    let folder = Testing.tempFilePath("scope-pdf-preview-golden-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    makeExplorerPreviewPdf(Path.combine(folder, "Field notes.pdf"), 6)

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    host.surface.updateFlags(SurfaceFlags.StandardWindow | SurfaceFlags.NoShadow)
    host.theme.setLight()
    host.notify(.ThemeChanged)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    explorer.columns.set(.Modified, false)     // The dates change with each run.
    explorer.setMode(.Details)
    completeExplorerCapture(ref host, explorer)
    explorer.address.breadcrumb.clear()
    explorer.address.breadcrumb.addItem("Field reports", hasArrow: false)
    explorer.address.refreshPath()
    selectExplorerPreviewPdf(window, "Field notes.pdf")
    window.toggleInformation()
    host.clickWnd(unwrap window.infoSheet.secondary)
    completeExplorerPdfPreview(ref host, window)
    host.keyPress(.PageDown)
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "explorer.pdf.preview.paper")
}

// A damaged PDF reports its reader failure with both actions still available.
#[Swag.TestTag("golden")]
#test
{
    let folder = Testing.tempFilePath("scope-pdf-preview-damage-golden-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    discard expect File.writeAllBytes(Path.combine(folder, "Incomplete report.pdf"), "%PDF-1.6\n")

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    host.surface.updateFlags(SurfaceFlags.StandardWindow | SurfaceFlags.NoShadow)
    host.theme.setDark()
    host.notify(.ThemeChanged)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    explorer.columns.set(.Modified, false)     // The dates change with each run.
    explorer.setMode(.Details)
    completeExplorerCapture(ref host, explorer)
    explorer.address.breadcrumb.clear()
    explorer.address.breadcrumb.addItem("Field reports", hasArrow: false)
    explorer.address.refreshPath()
    selectExplorerPreviewPdf(window, "Incomplete report.pdf")
    window.toggleInformation()
    host.clickWnd(unwrap window.infoSheet.secondary)
    completeExplorerPdfPreview(ref host, window)
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "explorer.pdf.preview.damage.encre")
}
