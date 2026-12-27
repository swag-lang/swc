#global private

using Core, Gui, Viewers

// Exercise the real child layout, including the minimum pane, both sides of
// the docking threshold, and the trip back from a wide specimen.
#test
{
    for layout in [SceneLayout.Single, .SideBySide, .Grid2]
    {
        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host)
        defer host.shutdown()
        let font = scopeTestFixturePath("ttc/arabic.ttc")
        let text = scopeTestFixturePath("txt/comprehensive.txt")
        if layout == .Single
        {
            workspace.openScene([font], layout)
        }
        else if layout == .Grid2
        {
            workspace.openScene([font, text, text, text], layout)
        }
        else
        {
            workspace.openScene([font, text], layout)
        }

        openViews(ref host, workspace)
        let window = workspace.activeDocument()
        let view = assume cast(*Typeface.Panel, window.currentView)
        for width in [600, 780, 880, 1140, 1440, 1920, 900, 600]
        {
            host.surfaceWnd.resize(cast(f32, width), width < 800 ? 460 : 720)
            host.surfaceWnd.applyLayout()
            host.finishAnimations()
            window.revealViewerBar()
            let area = window.documentArea()
            let bar = window.viewerBar.position
            Swag.require(window.viewerBar.isVisible() and area.bottom() <= bar.y)
            Swag.require(bar.x >= area.x and bar.right() <= area.right())
            Swag.require(view.sampleEdit.position.width >= 40)
            Swag.require(view.nextButton.surfaceRect().right() <= view.sampleEdit.surfaceRect().x)
            window.concealViewerBar()
            Swag.require(window.documentArea() == area and window.viewerBar.isVisible())
            window.toggleInformation()
            host.surfaceWnd.applyLayout()
            host.finishAnimations()
            let sheet = window.infoSheet
            Swag.require(sheet.isVisible() and sheet.position.height >= 90)
            if window.informationDocked()
            {
                Swag.require(window.viewerBar.surfaceRect().right() <= sheet.surfaceRect().x)
            }
            else if window.viewerBar.isVisible()
            {
                Swag.require(sheet.position.bottom() <= window.viewerBar.position.y)
            }

            // Close the sheet through its own button and restore the whole row.
            for child in sheet.children where child is IconButton and child.isVisible()
            {
                host.clickWnd(child)
                break
            }

            host.finishAnimations()
            Swag.require(not window.informationOpen() and window.viewerBar.isVisible())
        }
    }
}

// A long query and count must not collide with navigation, options or close.
// Opening Find in a shallow grid keeps the query available when the sheet returns.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 600, height: 460)
    defer host.shutdown()
    let path = scopeTestFixturePath("txt/comprehensive.txt")
    workspace.openScene([path, path, path, path], .Grid2)
    openViews(ref host, workspace)
    let window = workspace.activeDocument()
    window.toggleInformation()
    window.showSearch()
    window.searchBox.setText("verification")
    host.finishAnimations()
    Swag.require(window.informationOpen() and window.searchBox.hasFocus())
    Swag.require(window.paneBar.isVisible() and window.searchBar.parent == workspace)
    Swag.require(window.infoSheet.parent == workspace.inspector)
    Swag.require(window.searchBar.surfaceRect().bottom() <= window.infoSheet.surfaceRect().y)
    Swag.require(window.informationFloats() and workspace.inspectorLane() == 0)
    window.setFocus()
    host.keyPress(.Escape)
    host.finishAnimations()
    Swag.require(not window.informationOpen() and window.searchBar.isVisible())
    Swag.require(window.searchTarget.name.text == "comprehensive.txt")
    Swag.require(window.searchBox.text() == "verification")
    for width in [520, 600, 780, 900, 1140, 1440, 1920, 600]
    {
        host.surfaceWnd.resize(cast(f32, width), 720)
        host.surfaceWnd.applyLayout()
        host.finishAnimations()
        window.searchCountLabel.setText("1000/10000")
        window.layoutSearchBar()
        let field = window.searchBox.surfaceRect()
        let nav   = window.searchNavigation.surfaceRect()
        Swag.require(field.width >= 100 and field.right() <= window.searchCloseButton.surfaceRect().x)
        Swag.require(field.right() <= nav.x or field.bottom() <= nav.y)
        Swag.require(nav.x >= window.searchGroup.surfaceRect().x)
        Swag.require(nav.right() <= window.searchOptionsButton.surfaceRect().x)
        Swag.require(window.searchBar.surfaceRect().bottom() <= window.surfaceRect().y)
        Swag.require(window.searchTarget.surfaceRect().right() <= field.x)
        Swag.require(Math.abs(window.searchBar.surfaceRect().horzCenter() - workspace.surfaceRect().horzCenter()) <= 1)
    }
}

// The frame owns the two slots, but the query, focus and metadata belong to the active file.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 1200, height: 760)
    defer host.shutdown()
    let text = scopeTestFixturePath("txt/comprehensive.txt")
    let code = scopeTestFixturePath("cpp/sample.cpp")
    workspace.openScene([text, code, code, text], .Grid2)
    openViews(ref host, workspace)
    let first = workspace.activeDocument()
    let original = first.surfaceRect()
    first.toggleInformation()
    first.showSearch()
    first.searchBox.setText("verification")
    host.finishAnimations()
    let sheet = first.infoSheet.surfaceRect()
    let row = first.searchBar.surfaceRect()
    Swag.require(first.surfaceRect().right() <= sheet.x and first.surfaceRect().y >= row.bottom())
    Swag.require(Math.abs(row.horzCenter() - workspace.surfaceRect().horzCenter()) <= 1)
    first.toggleInformation()
    Swag.require(first.searchBar.surfaceRect() == row)
    first.toggleInformation()
    Swag.require(first.searchBar.surfaceRect() == row)
    workspace.selectView(2)
    host.finishAnimations()
    let next = workspace.activeDocument()
    Swag.require(next != first and next.searchTarget.name.text == "sample.cpp")
    Swag.require(next.infoSheet.isVisible() and next.infoSheet.surfaceRect() == sheet)
    Swag.require(next.searchBar.isVisible() and next.searchBar.surfaceRect() == row)
    Swag.require(not first.searchBar.isVisible() and not first.infoSheet.isVisible())
    Swag.require(next.searchBox.text().count == 0 and not next.searchBox.hasFocus())
    next.searchBox.setText("include")
    workspace.selectView(0)
    host.finishAnimations()
    Swag.require(first.searchBox.text() == "verification")
    first.showSearch()
    first.searchBox.setText("e")
    completeViewerSearch(ref host, first)
    first.sendCommandEvent(ViewerCommands.SearchResults)
    host.finishAnimations()
    Swag.require(first.searchResults.isVisible() and first.searchResults.position.height <= workspace.clientRect().height / 3)
    Swag.require(first.searchBar.surfaceRect().bottom() <= first.infoSheet.surfaceRect().y)
    first.closeSearchResults()
    Swag.require(first.searchBar.surfaceRect() == row)
    workspace.toggleMaximized()
    Swag.require(first.searchBar.parent == first and not workspace.inspector.isVisible())
    Swag.require(not first.searchTarget.isVisible())
    workspace.toggleMaximized()
    Swag.require(first.searchBar.parent == workspace and first.infoSheet.parent == workspace.inspector)
    first.showSearch()
    host.keyPress(.Escape)
    host.finishAnimations()
    Swag.require(not first.searchBar.isVisible() and first.infoSheet.isVisible())
    first.toggleInformation()
    host.finishAnimations()
    Swag.require(not workspace.inspector.isVisible() and first.surfaceRect() == original)
}
