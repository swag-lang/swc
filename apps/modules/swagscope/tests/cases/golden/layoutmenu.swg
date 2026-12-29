#global private

using Core, Gui, Pixel

// The Grid button separates layout choices from the pane actions.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: ViewerWindow.MinWidth, height: 420)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    workspace.openDocument(scopeTestFixturePath("cpp/sample.cpp"))
    openViews(ref host, workspace)
    expect host.app.setLanguage("fr")
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    host.notify(.LanguageChanged)
    Swag.require(appStrings().scene_Panes == "Volets")

    var image:    Image
    var captured: bool
    host.app.sigFrame += func|host = ref host, image = ref image, captured = ref captured|(_)
    {
        let menu = host.capturedPopupMenu()
        if deref captured or not menu
        {
            return
        }

        host.finishAnimations()
        Swag.require(menu.items[0]!.name.text == appStrings().scene_Layout)
        Swag.require(menu.items[SceneCommands.LayoutValues.count + 2]!.name.text == appStrings().scene_Panes)
        Swag.require(menu.surfaceRect().bottom() <= host.surfaceWnd.surfaceRect().bottom())

        deref image    = host.renderSettled(ref host.surfaceWnd)
        deref captured = true
        Swag.require(host.dismissPopupMenu())
    }

    host.clickWnd(workspace.mediaTransport)
    host.app.sigFrame.clear()
    Swag.require(captured)
    assertScopeImageGolden(ref image, "menu.layouts.encre.fr")
}
