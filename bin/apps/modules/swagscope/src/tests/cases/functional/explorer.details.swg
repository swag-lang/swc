#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel

// Opening a ZIP shows sortable column headings over its detail rows.
#test
{
    var host: Testing.HeadlessHost
    host.setup(720, 500)
    host.theme.setLight()
    host.notify(.ThemeChanged)

    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(Path.combine(testSourceRoot(#curlocation), "fixtures", "zip/archive.zip"))
    completeViewerWindowClassification(ref host, window)
    Swag.require(window.explorer != null)
    let explorer = window.explorer
    completeExplorer(ref host, explorer)
    window.applyLayout()

    let header  = explorer.archiveHeader
    let archive = Viewers.Archive.texts()
    Swag.require(explorer.mode == .Details and header.isVisible())
    Swag.require(header.items.count == 6)
    Swag.require(header.itemAt(0).name.text == appStrings().explore_Name)
    Swag.require(header.itemAt(1).name.text == archive.ui_ColPackedBytes and not header.itemAt(1).isClickable)
    Swag.require(header.itemAt(2).name.text == archive.ui_ColRawBytes and header.itemAt(2).isClickable)
    Swag.require(header.itemAt(3).name.text == appStrings().explore_Modified)
    Swag.require(header.itemAt(4).name.text == archive.ui_ColMethod and not header.itemAt(4).isClickable)
    Swag.require(header.itemAt(5).name.text == archive.ui_Permissions and not header.itemAt(5).isClickable)
    Swag.require(header.surfaceRect().x == explorer.grid.surfaceRect().x)
    let lastColumnRight = header.itemPositionAt(5) + header.itemWidthAt(5)
    Swag.require(lastColumnRight == explorer.grid.clientRect().width - ExplorerGrid.CellInset)

    header.sigColumnClicked.call(cast(*Wnd, header), 2_u32)
    completeExplorer(ref host, explorer)
    Swag.require(header.sortColumn == 2 and header.sortDirection == .Ascending)
    header.sigColumnClicked.call(cast(*Wnd, header), 2_u32)
    completeExplorer(ref host, explorer)
    Swag.require(header.sortColumn == 2 and header.sortDirection == .Descending)

    explorer.setMode(.Names)
    Swag.require(not header.isVisible() and explorer.list.isVisible())
    explorer.setMode(.Details)
    Swag.require(header.isVisible() and not explorer.list.isVisible())
}

// Local audio inspection can provide a track duration without a network lookup or sample decode.
#test
{
    let file = Path.combine(testSourceRoot(#curlocation), "fixtures", "wav/pacman-beginning.wav")
    Swag.require(localSoundDuration(file) >= 4)
}
