#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel

// Opens the Details listing of a small folder in `host`, with a column set the reader chose:
// Created, Dimensions and Lines shown, Attributes and Duration hidden.
func columnsWindow(host: *Testing.HeadlessHost)->*ViewerWindow
{
    host.setup(ViewerWindow.MinWidth, 560)
    shipFrame(host)
    registerAppStrings(ref host.app.resources)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.onlineMusic  = false
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    explorer.address.breadcrumb.clear()
    explorer.address.breadcrumb.addItem("Z:/", tag: "Z:/")
    explorer.address.breadcrumb.addItem("Work", hasArrow: false, tag: "Z:/Work")
    explorer.address.setText("Z:/Work")
    explorer.address.refreshPath()
    explorer.title.setText("Work")
    explorer.entries.add({name: "cover.png", path: "cover.png", size: 482_000, modified: "2026-10-12 14:26",
                          width: 1920, height: 1080, attempted: true})
    explorer.entries.add({name: "main.swg", path: "main.swg", size: 12_400, modified: "2026-10-10 09:08",
                          lines: 412, attempted: true})
    explorer.entries.add({name: "notes.txt", path: "notes.txt", size: 1_200, modified: "2026-10-08 17:42",
                          lines: 36, attempted: true})

    // Dates a year apart from today would drift with the clock; these are far in the past.
    for ref entry in explorer.entries
    {
        entry.when        = {year: 2020, month: 3, day: 14, hour: 9, minute: 5}
        entry.createdWhen = {year: 2019, month: 6, day: 15, hour: 10, minute: 30}
    }

    explorer.setMode(.Details)
    explorer.showColumn(.Created, true)
    explorer.showColumn(.Dimensions, true)
    explorer.showColumn(.Lines, true)
    explorer.showColumn(.Attributes, false)
    explorer.showColumn(.Duration, false)
    explorer.fill()
    explorer.selected = 1
    explorer.list.setFocusedIndex(1, ensureVisible: false)
    explorer.list.selectLine(1)
    explorer.show()
    window.updateSearchAvailability()
    window.applyLayout()
    explorer.fitColumns()
    return window
}

// A chosen set of columns shows its own cells in Encre, and the name stays first.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window   = columnsWindow(ref host)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    let text = appStrings()
    Swag.require(explorer.list.header.items.count == 7)
    Swag.require(explorer.list.header.itemAt(5).name.text == text.explore_Dimensions)
    Swag.require(explorer.list.header.itemAt(6).name.text == text.explore_LinesColumn)
    var image = host.render(window)
    Pixel.Testing.assertImageGolden(ref image, "explorer.columns.encre")
}

// The view options offer the columns as checkable commands, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window   = columnsWindow(ref host)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    host.theme.setLight()
    host.notify(.ThemeChanged)

    var rendered: u32
    host.app.sigFrame += func|host = ref host, rendered = ref rendered|(_)
    {
        let sheet = host.capturedOptionSheet()
        if not sheet or deref rendered == 2
        {
            return
        }

        host.finishAnimations()
        if deref rendered == 0
        {
            Swag.require(sheet.activateRow(appStrings().explore_Columns))
            host.finishAnimations()
        }
        else
        {
            var image = host.render(ref host.surfaceWnd)
            Pixel.Testing.assertImageGolden(ref image, "explorer.columns.options.paper")
            sheet.close()
        }

        deref rendered += 1
    }

    explorer.showModeMenu()
    host.app.sigFrame.clear()
    Swag.require(rendered == 2)
}
