using Gui

// Opens the menus attached to the capture control and to the editor readings.
struct ActionMenus {}

impl ActionMenus
{
    const CommandPrefix = "capture.menu."

    const Capture = "capture.menu.capture"
    const Size    = "capture.menu.size"
    const Zoom    = "capture.menu.zoom"
    const UnavailableShortcuts = "capture.menu.unavailableShortcuts"
}

impl IActionUI for ActionMenus
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let main  = mainWndOf(cxt)
        let texts = appStrings()
        switch cxt.id
        {
        case .Capture:
            evt.name   = texts.tip_CaptureModes
            evt.icon   = main.theme().icon(.ChevronDown)
            evt.hidden = main.taskStrip == null

        case .Size:
            evt.name   = texts.act_SizeMenu
            evt.icon   = main.theme().icon(.ActualSize)
            evt.hidden = main.sizeReading == null or not editorCaptureOf(main)

        case .UnavailableShortcuts:
            evt.name   = texts.ui_ShortcutsUnavailable
            evt.icon   = main.theme().icon(.Warning)
            evt.hidden = main.taskStrip == null or main.takenHotKeys.isEmpty()

        case .Zoom:
            evt.name   = texts.act_ZoomMenu
            evt.icon   = main.theme().icon(.ZoomLevels)
            evt.hidden = main.zoomReading == null or not editorCaptureOf(main)
        }

        evt.disabled      = evt.hidden
        evt.updatedFields |= .Name | .Icon | .Disabled | .Hidden
        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main = mainWndOf(cxt)
        switch cxt.id
        {
        case .Capture: main.showCaptureMenu(main.taskStrip.captureChoice)
        case .Size:    main.showSizeMenu(main.sizeReading)
        case .Zoom:    main.showZoomMenu(main.zoomReading)
        case .UnavailableShortcuts: main.showUnavailableShortcuts(main.taskStrip.shortcutWarning)
        }

        return true
    }
}
