#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

func test-addMonitor(main: *MainWnd, idx: u32)
{
    test-addMonitorAt(main, Math.Rectangle{cast(f32, idx) * 320, 0, 320, 240})
}

// The capture arrow offers modes and settings before opening any capture overlay.
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupSurfaceMain(ref host)
    defer
    {
        host.shutdown()
        g_Main = null
    }

    main.monitors.clear()
    test-addMonitor(main, 0)
    test-addMonitor(main, 1)

    var inspected: bool
    host.app.sigFrame += func|host = ref host, main, inspected = ref inspected|(_)
    {
        if deref inspected
        {
            return
        }

        let menu = unwrap host.capturedPopupMenu()
        Swag.require(menu.items.count == 20)
        Swag.require(menu.items[0]!.id == ActionCapture.Area)
        Swag.require(menu.items[1]!.id == ActionCapture.ActiveWnd)
        Swag.require(menu.items[2]!.id == ActionCapture.FullScreen)
        Swag.require(menu.items[3]!.id == ActionCapture.LastArea)
        Swag.require(menu.items[4]!.id == ActionCapture.screenId(0))
        Swag.require(menu.items[5]!.id == ActionCapture.screenId(1))
        Swag.require(menu.items[6]!.separator)
        Swag.require(menu.items[7]!.id == ActionCapture.RecordVideo)
        Swag.require(menu.items[7]!.icon.isValid())
        Swag.require(menu.items[8]!.id == ActionCapture.RecordActiveWindow)
        Swag.require(menu.items[9]!.id == ActionCapture.RecordScreen)
        Swag.require(menu.items[10]!.id == ActionCapture.recordScreenId(0))
        Swag.require(menu.items[11]!.id == ActionCapture.recordScreenId(1))
        Swag.require(menu.items[12]!.separator)
        Swag.require(menu.items[13]!.id == ActionCapture.Record)
        Swag.require(menu.items[13]!.icon.isValid())
        Swag.require(menu.items[14]!.separator)
        Swag.require(menu.items[15]!.id == ActionCapture.CaptureCursor)
        Swag.require(menu.items[16]!.separator)
        let setup = menu.items.back()!.popup
        Swag.require(setup.items[0]!.id == ActionCapture.ToInPlace)
        Swag.require(setup.items[1]!.id == ActionCapture.ToEditor)
        Swag.require(setup.items[2]!.id == ActionCapture.ToClipboard)
        Swag.require(setup.items.back()!.id == ActionCapture.HideEditor)
        Swag.require(menu.children.count == 1)
        let delays = assume cast(*Gui.StackLayoutCtrl, menu.children[0])
        Swag.require(delays.children.count == CaptureDelays.count)
        let delay3 = assume cast(*Gui.IconButton, delays.children[1])
        Swag.require(delay3.name.text == "3 s" and delay3.checkIndicator == .Frame)
        deref inspected = true
        host.clickWnd(delay3)
        Swag.require(delay3.name.text == "3 s" and delay3.isChecked)
        Swag.require(host.capturedPopupMenu() == menu and not menu.isModalEnded())
        Swag.require(main.captureOptions.delay == 3)
        Swag.require(host.dismissPopupMenu())
    }

    host.click(main.taskStrip.captureChoice.surfaceRect().center())
    Swag.require(inspected)
    Swag.require(not main.taskStrip.captureChoice.hasFocus())
}

// Releasing the left button fixes the rectangle. Right click restarts a drag, while Escape
// leaves the capture; right click before starting a rectangle still leaves it.
#test
{
    var f: HeadlessFixture
    f.setup(320, 240)
    defer f.shutdown()

    g_DesktopX, g_DesktopY   = 0
    g_Exit, g_GrabDone       = false
    g_StartGrabX, g_EndGrabX = 0
    g_StartGrabY, g_EndGrabY = 0
    let wnd = Wnd.create!{CaptureRectWnd}(ref f.gui.root, {0, 0, 320, 240})
    wnd.main        = f.main
    wnd.focusPolicy = .Click
    wnd.setFocus()
    Swag.require(wnd.hasFocus())

    var move = Gui.MouseEvent{kind: .Move, surfacePos: {40, 50}}
    wnd.sendEvent(ref move)
    Swag.require(not wnd.autoGrab and getGrabRect().isEmpty())

    var attach = Gui.KeyEvent{kind: .Pressed, key: .A, modifiers: .None}
    wnd.sendEvent(ref attach)
    Swag.require(wnd.attachArea)
    wnd.sendEvent(ref attach)
    Swag.require(not wnd.attachArea)

    var evt = Gui.MouseEvent{kind: .Pressed, button: .Left, surfacePos: {80, 100}}
    wnd.sendEvent(ref evt)
    evt.kind       = .Move
    evt.surfacePos = {180, 90}
    wnd.sendEvent(ref evt)
    Swag.require(wnd.startGrab and not g_Exit)

    evt.kind       = .Released
    evt.surfacePos = {200, 20}
    wnd.sendEvent(ref evt)
    Swag.require(g_Exit and g_GrabDone)
    Swag.require(getGrabRect() == {80, 20, 120, 80})

    g_Exit, g_GrabDone = false
    wnd.startGrab      = false
    wnd.tryStartGrab   = false
    evt.kind           = .Pressed
    evt.button         = .Left
    evt.surfacePos     = {30, 40}
    wnd.sendEvent(ref evt)
    evt.kind       = .Move
    evt.surfacePos = {100, 120}
    wnd.sendEvent(ref evt)
    Swag.require(wnd.startGrab)

    evt.kind   = .Pressed
    evt.button = .Right
    wnd.sendEvent(ref evt)
    Swag.require(not g_Exit and not g_GrabDone)
    Swag.require(not wnd.startGrab and not wnd.tryStartGrab and not wnd.autoGrab)

    evt.kind   = .Released
    evt.button = .Left
    wnd.sendEvent(ref evt)
    Swag.require(not g_Exit and not g_GrabDone)

    evt.kind       = .Pressed
    evt.surfacePos = {50, 60}
    wnd.sendEvent(ref evt)
    evt.kind       = .Move
    evt.surfacePos = {150, 160}
    wnd.sendEvent(ref evt)
    evt.kind       = .Released
    evt.surfacePos = {170, 180}
    wnd.sendEvent(ref evt)
    Swag.require(g_Exit and g_GrabDone)
    Swag.require(getGrabRect() == {50, 60, 120, 120})

    g_Exit, g_GrabDone = false
    wnd.startGrab      = false
    wnd.tryStartGrab   = false
    evt.kind           = .Pressed
    evt.button         = .Right
    wnd.sendEvent(ref evt)
    Swag.require(g_Exit and not g_GrabDone)

    g_Exit, g_GrabDone = false
    evt.button         = .Left
    wnd.sendEvent(ref evt)
    evt.kind       = .Move
    evt.surfacePos = {200, 200}
    wnd.sendEvent(ref evt)
    Swag.require(wnd.startGrab)
    var key = Gui.KeyEvent{kind: .Pressed, key: .Escape, modifiers: .Control}
    wnd.sendEvent(ref key)
    Swag.require(not g_Exit)
    key.modifiers = .None
    wnd.sendEvent(ref key)
    Swag.require(g_Exit and not g_GrabDone)
}

// Capture command states cover every toolbar/menu entry, including monitor
// entries, without starting the interactive capture overlay.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    f.main.monitors.clear()
    test-addMonitor(f.main, 0)
    test-addMonitor(f.main, 1)
    test-addMonitor(f.main, 2)
    test-addMonitor(f.main, 3)

    var evt = Gui.Testing.commandState(ActionCapture.DoIt)
    Swag.require(Gui.Testing.actionUpdate!{ActionCapture}(f.main, ActionCapture.DoIt, ref evt))
    Swag.require(not evt.name.isEmpty())

    evt = Gui.Testing.commandState(ActionCapture.Area)
    Swag.require(Gui.Testing.actionUpdate!{ActionCapture}(f.main, ActionCapture.Area, ref evt))
    Swag.require(not evt.name.isEmpty())

    evt = Gui.Testing.commandState(ActionCapture.LastArea)
    Swag.require(Gui.Testing.actionUpdate!{ActionCapture}(f.main, ActionCapture.LastArea, ref evt))
    Swag.require(not evt.name.isEmpty())

    evt = Gui.Testing.commandState(ActionCapture.FullScreen)
    Swag.require(Gui.Testing.actionUpdate!{ActionCapture}(f.main, ActionCapture.FullScreen, ref evt))
    Swag.require(not evt.name.isEmpty())

    evt = Gui.Testing.commandState(ActionCapture.RecordScreen)
    Swag.require(Gui.Testing.actionUpdate!{ActionCapture}(f.main, ActionCapture.RecordScreen, ref evt))
    Swag.require(evt.name == appStrings().act_RecordScreen and evt.icon.isValid())

    evt = Gui.Testing.commandState(ActionCapture.RecordActiveWindow)
    Swag.require(Gui.Testing.actionUpdate!{ActionCapture}(f.main, ActionCapture.RecordActiveWindow, ref evt))
    Swag.require(evt.name == appStrings().act_RecordActiveWindow and evt.icon.isValid())

    evt = Gui.Testing.commandState(ActionCapture.ActiveWnd)
    Swag.require(Gui.Testing.actionUpdate!{ActionCapture}(f.main, ActionCapture.ActiveWnd, ref evt))
    Swag.require(not evt.name.isEmpty())

    // One command per connected monitor, minted on demand: the sixth is reachable
    // exactly like the first, and each carries a distinct id and an enabled state.
    for idx in f.main.monitors.count
    {
        let id       = ActionCapture.screenId(idx)
        let recordId = ActionCapture.recordScreenId(idx)

        // A minted id must still carry the owning scope: `acceptOwnCmdIds` routes a
        // command to its action by that prefix alone.
        Swag.require(Utf8.startsWith(id, "ActionCapture."))
        Swag.require(ActionCapture.screenIndex(id) == idx)
        evt = Gui.Testing.commandState(id)
        Swag.require(Gui.Testing.actionUpdate!{ActionCapture}(f.main, id, ref evt))
        Swag.require(not evt.name.isEmpty())
        Swag.require(not evt.disabled)

        Swag.require(Utf8.startsWith(recordId, "ActionCapture."))
        Swag.require(ActionCapture.recordScreenIndex(recordId) == idx)
        evt = Gui.Testing.commandState(recordId)
        Swag.require(Gui.Testing.actionUpdate!{ActionCapture}(f.main, recordId, ref evt))
        Swag.require(not evt.name.isEmpty() and evt.icon.isValid())
        Swag.require(not evt.disabled)
    }

    // A command whose monitor is gone stays answerable and reports itself disabled.
    let goneId = ActionCapture.screenId(f.main.monitors.count)
    evt = Gui.Testing.commandState(goneId)
    Swag.require(Gui.Testing.actionUpdate!{ActionCapture}(f.main, goneId, ref evt))
    Swag.require(not evt.name.isEmpty())
    Swag.require(evt.disabled)

    let goneRecordId = ActionCapture.recordScreenId(f.main.monitors.count)
    evt = Gui.Testing.commandState(goneRecordId)
    Swag.require(Gui.Testing.actionUpdate!{ActionCapture}(f.main, goneRecordId, ref evt))
    Swag.require(not evt.name.isEmpty() and evt.disabled)
}

// The capture control of the top strip names the last capture taken, the area capture before the
// first one and when the last one names a monitor no longer connected.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    f.main.registerAction!{ActionCapture}()

    func repeatName(main: *MainWnd)->String
    {
        var evt = Gui.Testing.commandState(ActionCapture.Repeat)
        Swag.require(Gui.Testing.actionUpdate!{ActionCapture}(main, ActionCapture.Repeat, ref evt))
        return evt.name
    }

    Swag.require(f.main.lastCaptureCommand() == ActionCapture.Area)
    Swag.require(repeatName(f.main) == appStrings().act_CaptureArea)

    f.main.lastCapture = ActionCapture.Record
    Swag.require(repeatName(f.main) == appStrings().act_RecordAnimation)

    f.main.monitors.clear()
    test-addMonitor(f.main, 0)
    f.main.lastCapture = ActionCapture.screenId(0)
    Swag.require(f.main.lastCaptureCommand() == ActionCapture.screenId(0))
    f.main.lastCapture = ActionCapture.recordScreenId(0)
    Swag.require(f.main.lastCaptureCommand() == ActionCapture.recordScreenId(0))
    f.main.lastCapture = "ActionCapture.Screen7"
    Swag.require(f.main.lastCaptureCommand() == ActionCapture.Area)
}

// A zone resized or moved after its selection is pinned where it stands now, at its new size:
// the pin follows the zone, not the rectangle first drawn on the desktop.
#test
{
    g_DesktopX = -1920
    g_DesktopY = 0
    defer g_DesktopX = 0
    g_StartGrabX, g_StartGrabY = 10
    g_EndGrabX = 110
    g_EndGrabY = 70

    var capture: Capture
    capture.backImagePos = {-30, -40}
    capture.width        = 160
    capture.height       = 90
    let zone = capture.zoneScreenRect()
    Swag.require(zone == Math.Rectangle{-1890, 40, 160, 90})
}
