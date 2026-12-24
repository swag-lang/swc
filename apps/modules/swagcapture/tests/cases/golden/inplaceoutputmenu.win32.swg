#global if #os == Swag.TargetOs.Windows
#global private

using Swag, Core, Gui, Pixel

// The Papier destination menu marks the saved primary action and leaves Copy and Quit separate.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let editor      = testSetupInPlace(ref host, dark: false, lastOutput: ActionInPlace.Editor)
    let wasExit     = g_Exit
    let wasGrabDone = g_GrabDone
    defer
    {
        g_Exit     = wasExit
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
        Swag.require(menu.items.count == 5)
        Swag.require(menu.itemAt(0).id == ActionInPlace.Copy and not menu.itemAt(0).checked)
        Swag.require(menu.itemAt(1).id == ActionInPlace.Pin and not menu.itemAt(1).checked)
        Swag.require(menu.itemAt(2).id == ActionInPlace.Editor and menu.itemAt(2).checked)
        Swag.require(menu.itemAt(3).separator and
                     menu.itemAt(4).id == ActionInPlace.CopyAndQuit and
                     not menu.itemAt(4).checked)
        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        Pixel.Testing.assertImageGolden(ref image, "inplace.output-menu.papier")
        inspected = host.clickPopupMenuItem(ActionInPlace.CopyAndQuit)
    }

    host.clickWnd(unwrap editor.bar.childById("capture.inPlace.outputMenuButton"))
    host.app.sigFrame.clear()
    Swag.require(inspected)
    host.pump()
    Swag.require(editor.clipboard == .CopiedAndQuit and Clipboard.hasImage())
    Swag.require(editor.source.inPlaceOutputCommand() == ActionInPlace.CopyAndQuit)

    editor.fillBar()
    host.pump()     // The previous buttons leave the bar on the next event pass.
    let primary = assume cast(*PushButton, editor.bar.childById("capture.inPlace.outputButton"))
    Swag.require(primary.text() == appStrings().act_InpCopyAndQuit)
    Swag.require(editor.sendComputeCommandStateEvent(ActionInPlace.CopyAndQuit).checked)
}
