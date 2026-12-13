using Gui

// The commands that choose what the window shows: the lens, the inspector, the strip of recent
// captures, and what lies outside the capture box.
struct ActionView {}

impl ActionView
{
    const CommandPrefix = "capture.view."

    const Clip      = "capture.view.clip"
    const Lens      = "capture.view.lens"
    const Inspector = "capture.view.inspector"
    const Recent    = "capture.view.recent"
}

impl IActionUI for ActionView
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let main    = mainWndOf(cxt)
        let capture = editorCaptureOf(main)
        switch cxt.id
        {
        case .Clip:
            evt.updatedFields |= .Icon
            evt.icon          = mainWndOf(cxt).icon(.Crop)
            evt.updatedFields |= .Name | .Disabled | .Checked
            evt.name          = appStrings().act_HideOutsideBox
            evt.checked       = main.editorOptions.clipToSelection

            // We advertise .Disabled, so provide the state: clipping to the
            // selection is meaningless without a capture.
            evt.disabled = not capture

        // The lens does not list itself: the key that opens it is already in the reader's hand.
        case .Lens:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Search)
            evt.updatedFields |= .Name | .Hidden
            evt.name          = appStrings().act_OpenLens
            evt.hidden        = true

        case .Inspector:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Options)
            evt.updatedFields |= .Name | .Checked | .Disabled
            evt.name          = appStrings().act_ShowInspector
            evt.checked       = not main.inspector.folded
            evt.disabled      = main.libraryMode

        case .Recent:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.History)
            evt.updatedFields |= .Name | .Checked | .Disabled
            evt.name          = appStrings().act_ShowRecent
            evt.checked       = main.showRecent
            evt.disabled      = main.libraryMode
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main = mainWndOf(cxt)
        switch cxt.id
        {
        case .Clip:      main.editorOptions.clipToSelection = not main.editorOptions.clipToSelection
        case .Lens:      main.lens.open()
        case .Inspector: main.inspector.toggleFolded()
        case .Recent:    main.showRecentBar(not main.showRecent)
        }

        return true
    }
}
