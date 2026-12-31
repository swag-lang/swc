#global #[Swag.StrictSafety]
#global private

using Core, Gui, Pixel

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let image  = expect Path.absolute(scopeTestFixturePath("webp/synthetic-review.webp"))
    let window = openFramedViewerWindow(ref host, image, false)
    let key    = window.recentViewerKey()
    window.rememberViewerRecent(expect Path.absolute(scopeTestFixturePath("png/title.png")), key)
    window.rememberViewerRecent(image, key)
    for ref entry in window.viewerRecent
    {
        entry.opened = HomeNow
    }

    Swag.require(window.runCommand(ViewerCommands.ViewerRecent))
    let pane = unwrap window.recentPanel
    Swag.require(pane.panel.isLocallyVisible() and pane.paths.count == 2)
    var shot = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref shot, "viewer.recents.images.encre")
}
