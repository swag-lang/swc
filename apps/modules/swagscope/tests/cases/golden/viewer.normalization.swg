#global #[Swag.StrictSafety]
#global private

using Core, Gui

// A narrow document keeps a useful Find field and reachable controls beside the information sheet.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost

    let window = framedViewerWindow(ref host, scopeTestFixturePath("txt/comprehensive.txt"), true, width: ViewerWindow.MinWidth)
    isolateScopeFileSequence(window)

    window.toggleInformation()
    completeInformation(ref host, window)
    pinInformationDates(window)
    window.information.location = "fixtures"
    window.information.describe(window.infoSheet)
    window.showSearch()
    window.applyLayout()
    Swag.require(window.searchBox.position.width >= 120)
    Swag.require(window.searchBar.surfaceRect().right() <= window.infoSheet.surfaceRect().x)
    Swag.require(window.searchNavigation.position.x >= 0)
    Swag.require(window.searchBar.position.bottom() <= window.documentArea().y)
    var image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "viewer.find.narrow.paper")
}
