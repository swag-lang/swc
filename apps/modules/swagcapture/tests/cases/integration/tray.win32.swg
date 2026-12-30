#global if #os == Swag.TargetOs.Windows
#global private

using Core, Gui, Pixel

// The notification icon belongs to explicit resident mode, and both gestures open a popup.
#[Swag.TestTag("integration.capture.tray")]
#test
{
    var journey: CaptureJourney
    journey.setup()
    let main    = journey.main
    let app     = journey.app
    let surface = journey.surface
    let handle  = surface.win32Handle()
    Swag.require(handle != null)
    main.showHub()
    let initial = main.residentPanel
    let hub     = unwrap initial
    Swag.require(hub.surface!.flags.has(.SmallCaption) and not surface.hasTrayIcon())

    let iconId = 1 << 16
    discard Win32.SendMessageW(handle, Win32.WM_USER, 0, iconId | Win32.WM_CONTEXTMENU)
    app.runFrame()
    Swag.require(main.residentPanel == hub and main.workspace == .Hub)

    hub.choose(ActionGlobal.Minimize)
    journey.waitFor("notification icon", func|main|()->bool => main.workspace == .Resident)
    Swag.require(surface.isHidden and surface.hasTrayIcon())
    let reminder = unwrap main.residentNotice
    Swag.require(not reminder.surface!.isHidden)

    discard Win32.SendMessageW(handle, Win32.WM_USER, 0, iconId | Win32.WM_CONTEXTMENU)
    journey.waitFor("context menu", func|main|()->bool => main.residentPanel != null)
    Swag.require(main.residentNotice == null)
    let contextMenu = main.residentPanel
    let menu        = unwrap contextMenu
    Swag.require(menu.placement == .AtPointer and testPanelOffers(menu, ActionGlobal.ShowHub))
    var escape = KeyEvent{kind: .Pressed, key: .Escape}
    menu.sendEvent(ref escape)
    Swag.require(escape.accepted and main.residentPanel == null and surface.hasTrayIcon())

    discard Win32.SendMessageW(handle, Win32.WM_USER, 0, iconId | Win32.WM_LBUTTONDBLCLK)
    journey.waitFor("activation menu", func|main|()->bool => main.residentPanel != null)
    let activationMenu = main.residentPanel
    Swag.require(activationMenu!.placement == .AtPointer)
    activationMenu.choose(ActionGlobal.ShowHub)
    journey.waitFor("capture window", func|main|()->bool => main.workspace == .Hub)
    Swag.require(not surface.hasTrayIcon() and surface.isHidden)

    main.sendCommandEvent(ActionGlobal.ShowEditor)
    Swag.require(main.workspace == .Editor and not surface.isHidden and main.residentPanel == null)
    var close = SysCommandEvent{kind: .Close}
    main.sendEvent(ref close)
    Swag.require(close.accepted and not surface.hasTrayIcon())
    journey.runUntilQuit()
    Swag.require(not surface.hasTrayIcon())
}

// Exercise the actual Shell icon with desktop input; the callback-only test above cannot
// observe Windows foreground changes or a missing notification-area registration.
#[Swag.TestTag("integration.capture.tray.desktop")]
#test
{
    var journey: CaptureJourney
    journey.setup()
    let main    = journey.main
    let surface = journey.surface
    main.sendCommandEvent(ActionGlobal.Minimize)
    Swag.require(main.workspace == .Resident and surface.hasTrayIcon())

    // The Shell can close its overflow flyout when the app menu takes focus. Reveal the
    // icon before either gesture, since a hidden icon reports the chevron's bounds.
    var revealIcon = func|app = journey.app, surface|()
    {
        // The overflow can still own the icon's rectangle while closing after Escape.
        // Let that transition finish before using the rectangle to reveal the icon again.
        var transition: Time.Stopwatch
        transition.start()
        while transition.elapsedMilliseconds() < 500
        {
            app.runFrame()
        }

        if not Gui.Testing.isTrayIconInOverflow(surface)
        {
            Gui.Testing.clickTrayIcon(app, surface, .Left)
            var opened: Time.Stopwatch
            opened.start()
            while not Gui.Testing.isTrayIconInOverflow(surface) and opened.elapsedMilliseconds() < 500
            {
                app.runFrame()
            }
        }

        // The Shell can expose the icon bounds before the flyout finishes opening.
        var settle: Time.Stopwatch
        settle.start()
        while settle.elapsedMilliseconds() < 500
        {
            app.runFrame()
        }
    }

    // The Shell drops a gesture that reaches its flyout while it opens or closes, so the gesture
    // is made again until the home answers it. The pauses only pace the attempts.
    let openHome = func|journey = ref journey, main, surface, ref revealIcon|(button: Input.MouseButton, clicks: u32)
    {
        var retry: Time.Stopwatch
        var tried = false
        Threading.waitUntil("the desktop gesture on the tray icon to open the home", func|journey, main, surface, ref revealIcon, button, clicks, ref retry, ref tried|()->bool
        {
            journey.app.runFrame()
            if main.residentPanel != null
            {
                return true
            }

            if not tried or retry.elapsedMilliseconds() > 3000
            {
                revealIcon()
                Gui.Testing.clickTrayIcon(journey.app, surface, button, clicks)
                tried = true
                retry.restart()
            }

            return false
        })
    }

    openHome(.Right, 1)
    let menu = unwrap main.residentPanel
    Swag.require(menu.placement == .AtPointer)
    for _ in 16
    {
        journey.app.runFrame()
        Swag.require(main.residentPanel == menu, "the desktop tray menu must stay open")
    }

    // Cursor and delay share one row and keep the pointer home open while they are chosen.
    scope
    {
        var input          = Gui.Testing.DesktopInput.create(journey.app, unwrap menu.surface)
        let choices        = assume cast(*StackLayoutCtrl, menu.menu.children[1])
        let cursor         = assume cast(*IconButton, choices.children[0])
        let previousCursor = main.captureOptions.captureCursor
        input.click(cursor)
        journey.waitFor("cursor toggle", func|main, previousCursor|()->bool =>
                        main.captureOptions.captureCursor != previousCursor)
        let delays = testDelayChoice(choices)
        var delay5 = testSegmentCenter(delays, 2)
        input.moveTo(delays, delay5)
        delays.surface!.surfaceToScreen(ref delay5)
        input.clickDesktopPoint(delay5)
        journey.waitFor("capture delay", func|main|()->bool => main.captureOptions.delay == 5)
        Swag.require(main.residentPanel == menu and cursor.isChecked != previousCursor)

        // The same home owns Escape when opened as a pointer menu.
        input.shortcut(.Escape, .None)
    }

    journey.waitFor("Escape dismisses the home", func|main|()->bool => main.residentPanel == null)
    Swag.require(surface.isHidden, "Escape must dismiss the home without opening the editor")
    journey.app.runFrame()

    openHome(.Left, 2)
    let home = main.residentPanel
    Swag.require(home.placement == .AtPointer)
    for _ in 16
    {
        journey.app.runFrame()
        Swag.require(main.residentPanel != null, "the desktop tray hub must stay open")
    }

    let shown = main.residentPanel
    shown.choose(ActionGlobal.ShowHub)
    journey.waitFor("capture window", func|main|()->bool => main.workspace == .Hub)
    let window = main.residentPanel
    Swag.require(not surface.hasTrayIcon() and window.surface!.flags.has(.SmallCaption))
    window.close()
}
