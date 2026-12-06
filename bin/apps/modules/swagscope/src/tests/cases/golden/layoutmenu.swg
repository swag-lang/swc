#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel

// The Grid button's Layout page shows both folder arrangements after the standard layouts.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 900, height: 565)
    defer host.shutdown()
    workspace.openDocument(scopeTestDataPath("sample.cpp"))
    openViews(ref host, workspace)

    var image:    Image
    var captured: bool
    host.app.sigFrame += func|host = ref host, image = ref image, captured = ref captured|(_)
    {
        let sheet = host.capturedOptionSheet()
        if deref captured or not sheet
        {
            return
        }

        Swag.require(sheet.activateRow(appStrings().scene_Layout))
        host.finishAnimations()
        Swag.require(sheet.page.rows.count == 11)
        let divider = SceneCommands.LayoutValues.count
        Swag.require(sheet.page.rows[divider].kind == .Heading and
                     sheet.page.rows[divider].label == appStrings().scene_ExplorerSetups)
        Swag.require(sheet.page.rows[divider + 1].kind == .Action and
                     sheet.page.rows[divider + 1].label == appStrings().scene_ExplorerFile)
        Swag.require(sheet.page.rows[divider + 2].kind == .Action and
                     sheet.page.rows[divider + 2].label == appStrings().scene_ExplorerExplorerFile)
        deref image    = host.renderSettled(ref host.surfaceWnd)
        deref captured = true
        sheet.close()
    }

    host.clickWnd(workspace.mediaTransport)
    host.app.sigFrame.clear()
    Swag.require(captured)
    assertScopeImageGolden(ref image, "menu.layouts.paper")
}
