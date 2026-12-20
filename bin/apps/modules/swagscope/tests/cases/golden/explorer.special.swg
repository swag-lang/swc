#global private

using Core, Gui, Pixel

// Shows the Special page of the view options at the root of a volume.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(ViewerWindow.MinWidth, 560)
    defer host.shutdown()
    shipFrame(ref host)
    registerAppStrings(ref host.app.resources)
    host.theme.setDark()
    host.notify(.ThemeChanged)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)

    // Use a native root and a fixed breadcrumb caption without listing the host's drives.
    const Root = #os == Swag.TargetOs.Windows ? "Z:/" : "/"
    explorer.listing.path = Root
    explorer.requested    = Root
    explorer.address.breadcrumb.clear()
    explorer.address.breadcrumb.addItem("Z:/", hasArrow: false, tag: Root)
    explorer.address.setText(Root)
    explorer.address.refreshPath()
    Swag.require(not explorer.canGoUp())
    for name in ["Archives", "Documents", "Photos"]
    {
        explorer.entries.add({name: name, directory: true, attempted: true})
    }

    explorer.setMode(.Details)
    explorer.fill()
    explorer.show()
    window.updateSearchAvailability()
    window.applyLayout()

    var frame: u32
    host.app.sigFrame += func|host = ref host, ref frame|(_)
    {
        let sheet = host.capturedOptionSheet()
        if not sheet
        {
            return
        }

        let title = appStrings().explore_Special
        host.finishAnimations()
        if frame == 0
        {
            let image = host.renderSettled(ref host.surfaceWnd)
            Pixel.Testing.assertImageGolden(ref image, "explorer.special.entry.encre.fr")
            Swag.require(sheet.activateRow(title))
        }
        else
        {
            Swag.require(sheet.page.title == title and sheet.page.rows.count == 1)
            Swag.require(sheet.page.rows[0].label.text == Viewers.DiskUsage.texts().ui_Open)
            let image = host.renderSettled(ref host.surfaceWnd)
            Pixel.Testing.assertImageGolden(ref image, "explorer.special.encre.fr")
            sheet.close()
        }

        frame += 1
    }

    explorer.showModeMenu()
    host.app.sigFrame.clear()
    Swag.require(frame == 2)
}
