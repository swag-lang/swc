#global if #os == Swag.TargetOs.Linux
#global private

using Core

// A control can leave its parent, or be destroyed, as soon as the pointer enters it. The next
// motion must go to the window that is there now, and not to the one that left.
#[Swag.TestTag("integration.desktop.input")]
#test
{
    for destroyed in [false, true]
    {
        var app: Application
        app.setMotionPreference(.Reduced)
        let surface = expect app.createSurface(60, 50, 320, 240, surfaceId: "linux-hovered-window")
        surface.show()
        let view = surface.wnd.view
        view.focusPolicy = .Click
        view.setFocus()

        var watch: Time.Stopwatch
        watch.start()
        while app.nativeFocusSurface != surface
        {
            app.runFrame()
            Swag.require(watch.elapsedMilliseconds() < 10_000, "the window did not take the keyboard focus")
        }

        var input = Testing.DesktopInput.create(ref app, surface)
        input.moveTo(view, {200, 150})
        Swag.require(app.mouseEnterWnd == view)

        let child   = Wnd.create!{Wnd}(view, {40, 40, 80, 60}, "hovered")
        var entered = 0_u32
        child.hookOnEvent = func|ref entered, destroyed|(wnd, event)->bool
        {
            if event is MouseEvent as mouse where mouse.kind == .Enter
            {
                entered += 1
                if destroyed
                {
                    wnd.destroyNow()
                }
                else
                {
                    discard wnd.parent!.detachChild(wnd)
                }
            }

            return false
        }

        var point = Math.Point{60, 60}
        surface.surfaceToScreen(ref point)
        input.sendNativeMotion(point)
        app.runFrame()
        Swag.require(entered == 1)
        Swag.require(app.mouseEnterWnd == null, "the application still holds the window that left")

        input.moveTo(view, {210, 160})
        Swag.require(app.mouseEnterWnd == view)
        if not destroyed
        {
            child.setParent(view)
        }
    }
}
