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
    Swag.require(not window.informationOpen() and window.searchBox.hasFocus())
    Swag.require(not window.paneBar.isVisible() and window.documentArea().height >= 90)
    window.toggleInformation()
    Swag.require(window.informationOpen() and not window.searchBar.isLocallyVisible())
    Swag.require(window.paneBar.isVisible())
    window.showSearch()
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
        Swag.require(window.searchBar.position.bottom() <= window.documentArea().y)
    }
}
