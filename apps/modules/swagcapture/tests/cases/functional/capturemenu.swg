#global private

using Swag, Core

// The capture menu centers its compact delay choices and gives each wait its own glyph.
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupSurfaceMain(ref host)
    defer
    {
        host.shutdown()
        g_Main = null
    }

    host.theme.setLight()
    host.notify(.ThemeChanged)
    main.captureOptions.delay = 3
    main.applyLayout()
    host.finishAnimations()

    var captured: bool
    host.app.sigFrame += func|host = ref host, captured = ref captured|(_)
    {
        if deref captured
        {
            return
        }

        let menu = unwrap host.capturedPopupMenu()
        Swag.require(menu.children.count == 1)
        let choices = testDelayChoice(menu.children[0])
        Swag.require(choices.items.count == CaptureDelays.count and choices.selectedIndex == 1)
        Swag.require(not choices.segmentBounds(cast(u32, CaptureDelays.count - 1)).isEmpty())

        deref captured = true
        Swag.require(host.dismissPopupMenu())
    }

    host.click(main.taskStrip.captureChoice.surfaceRect().center())
    Swag.require(captured)
    host.pump()
}
