#global #[Swag.StrictSafety]
#global private

using Core, Gui, Pixel

// Hover a second tab while the active scene keeps its selected ground and close glyph.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 880, height: 560)
    defer host.shutdown()
    workspace.openDocument(scopeTestFixturePath("md/sample.md"))
    openViews(ref host, workspace)
    workspace.openDocument(scopeTestFixturePath("cpp/sample.cpp"))
    openViews(ref host, workspace)
    workspace.openDocument(scopeTestFixturePath("png/sample.png"))
    openViews(ref host, workspace)
    workspace.selectScene(2)
    openViews(ref host, workspace)

    let tabs  = workspace.tabs
    let strip = tabs.presentation
    var point = tabs.localToSurface(tabs.items[1].rect.center())
    host.surface.surfaceToScreen(ref point)
    host.moveMouse(point)
    let image = host.renderSettled(ref host.surfaceWnd)
    Swag.require(tabs.hovered == 1 and strip.painted.count == 3)
    Swag.require(not strip.painted[0].active and not strip.painted[0].raised and not strip.painted[0].close)
    Swag.require(not strip.painted[1].active and strip.painted[1].raised and strip.painted[1].close)
    Swag.require(strip.painted[2].active and strip.painted[2].close)

    let active = strip.painted[2].rect
    let hover  = strip.painted[1].rect
    let colors = tabs.themeColors()
    Swag.require(strip.painted[1].glyph.color == colors.fileKind_Code)
    Swag.require(strip.painted[2].glyph.color == colors.fileKind_Image)
    let inset        = SceneTabs.Leading * 0.5
    let activeGround = image.pixelColor(cast(s32, active.x + inset), cast(s32, active.vertCenter()))
    let hoverGround  = image.pixelColor(cast(s32, hover.x + inset), cast(s32, hover.vertCenter()))
    Swag.require(hoverGround == colors.raised and activeGround.b > hoverGround.b)
    Swag.require(colors.softText.contrastRatio(activeGround) >= 4.5)
    Swag.require(colors.softText.contrastRatio(hoverGround) >= 4.5)
    assertScopeImageGolden(ref image, "scene.tabs.active-hover.encre")

    workspace.selectScene(1)
    host.settleAnimations(ref host.surfaceWnd)
    Swag.require(strip.painted[1].active and strip.painted[1].glyph.color == colors.fileKind_Code)
    workspace.selectScene(2)
    workspace.activeDocument().sendCommandEvent(TabCommands.CloseOthers)
    host.settleAnimations(ref host.surfaceWnd)
    Swag.require(tabs.items.count == 1 and tabs.isLocallyVisible() and strip.painted.count == 1)
    let remaining = strip.painted[0]
    Swag.require(remaining.active and remaining.close and remaining.label == "sample.png")
}
