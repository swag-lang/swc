#global #[Swag.StrictSafety]
#global private

using Core, Gui, Pixel

// A departed middle tab fades as its neighbours move into their final positions.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 900, height: 600)
    defer host.shutdown()
    host.setReducedMotion(false)
    workspace.openDocument(scopeTestFixturePath("md/sample.md"))
    openViews(ref host, workspace)
    workspace.openDocument(scopeTestFixturePath("txt/comprehensive.txt"))
    openViews(ref host, workspace)
    workspace.openDocument(scopeTestFixturePath("srt/sample.srt"))
    openViews(ref host, workspace)
    host.settleAnimations(ref host.surfaceWnd)

    let tabs     = workspace.tabs
    let strip    = tabs.presentation
    let lastId   = tabs.items[2].tabId
    let initialX = strip.painted[0].rect.x
    workspace.activeDocument().sendCommandEvent(TabCommands.Close, ["tab: 2"])
    Swag.require(tabs.items.count == 2 and tabs.items[1].tabId == lastId and strip.progress < 1)
    let finalX = tabs.position.x + tabs.items[0].rect.x
    host.advanceAnimations(tabs.themeMetrics().motion_LeaveSeconds * 0.5)
    host.paint(ref host.surfaceWnd)
    Swag.require(strip.painted.count == 3 and strip.painted[0].opacity > 0 and strip.painted[0].opacity < 1)
    let movingX = strip.painted[1].rect.x

    // The trailing tab can already be at the right edge of the caption room.
    Swag.require(initialX < movingX and movingX < finalX)

    let image = host.renderSettled(ref host.surfaceWnd)
    Swag.require(strip.progress == 1 and strip.painted.count == 2 and strip.painted[0].rect.x == finalX)
    assertScopeImageGolden(ref image, "scene.tabs.after-close.paper")

    workspace.activeDocument().sendCommandEvent(TabCommands.CloseAll)
    Swag.require(tabs.items.isEmpty() and not tabs.isLocallyVisible() and strip.progress < 1)
    host.paint(ref host.surfaceWnd)
    Swag.require(strip.painted.count == 2)
    host.setReducedMotion(true)
    Swag.require(strip.progress == 1 and strip.painted.isEmpty() and not strip.isLocallyVisible())

    workspace.newTab()
    host.paint(ref host.surfaceWnd)
    Swag.require(strip.painted.count == 1)
    workspace.activeDocument().sendCommandEvent(TabCommands.Close)
    Swag.require(strip.progress == 1 and strip.painted.isEmpty() and not strip.isLocallyVisible())
}
