#global if #os == Swag.TargetOs.Windows
#global private

using Swag, Core, Gui, Pixel

// A quiet chevron extends the single primary Copy action in the Papier in-place bar.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let editor      = testSetupInPlace(ref host, dark: false)
    let wasExit     = g_Exit
    let wasGrabDone = g_GrabDone
    defer
    {
        g_Exit = wasExit
        g_GrabDone = wasGrabDone
        g_Main?.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    expect Clipboard.resetFake()
    var inspected: bool
    host.app.sigFrame += func|host = ref host, ref inspected|(_)
    {
        if inspected
        {
            return
        }

        let menu = unwrap host.capturedPopupMenu()
        Swag.require(menu.items.count == 2 and menu.itemAt(1).id == ActionInPlace.CopyAndQuit)
        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        Pixel.Testing.assertImageGolden(ref image, "inplace.copy-menu.papier")
        inspected = host.clickPopupMenuItem(ActionInPlace.CopyAndQuit)
    }

    host.clickWnd(unwrap editor.bar.childById("capture.inPlace.copyMenuButton"))
    host.app.sigFrame.clear()
    Swag.require(inspected)
    host.pump()
    Swag.require(editor.clipboard == .CopiedAndQuit and Clipboard.hasImage())
}
