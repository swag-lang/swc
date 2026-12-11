#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// A selected cell shows its saved validation list in a themed, anchored menu.
#[Swag.TestTag("golden")]
#test
{
    let generated = validationWorkbookVariant()
    defer discard catch File.delete(generated)
    let folder = Testing.tempFilePath("scope-validation-golden-", "")
    expect Directory.create(folder, recurse: true)
    defer discard catch Directory.delete(folder, recurse: true)
    let path  = Path.combine(folder, "Product categories.xlsx")
    let bytes = expect File.readAllBytes(generated)
    expect File.writeAllBytes(path, bytes.toSlice())

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, true, 620, 410)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    grid.selectAddress({1, 1})
    host.finishAnimations()

    var captured: bool
    host.app.sigFrame += func|host = ref host, captured = ref captured|(_)
    {
        if deref captured or not host.capturedPopupMenu()
        {
            return
        }

        deref captured = true
        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        assertScopeImageGolden(ref image, "sample.xlsx.validation-list.paper")
        Swag.require(host.dismissPopupMenu())
    }

    grid.showValidationChoices()
    host.app.sigFrame.clear()
    Swag.require(captured)
}
