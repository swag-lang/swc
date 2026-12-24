using Gui

// The undo and redo commands.
struct ActionUndo {}

impl ActionUndo
{
    const CommandPrefix = "capture.history."

    const DoUndo = "capture.history.doUndo"
    const DoRedo = "capture.history.doRedo"
}

impl IActionUI for ActionUndo
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let main    = mainWndOf(cxt)
        let capture = editorCaptureOf(main)

        switch cxt.id
        {
        case .DoUndo:
            evt.updatedFields |= .Disabled | .Name | .Icon
            evt.name          = appStrings().act_Undo
            evt.disabled      = not capture or not capture.canUndo()
            evt.icon          = main.theme().icon(.Undo)

        case .DoRedo:
            evt.updatedFields |= .Disabled | .Name | .Icon
            evt.name          = appStrings().act_Redo
            evt.disabled      = not capture or not capture.canRedo()
            evt.icon          = main.theme().icon(.Redo)
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main    = mainWndOf(cxt)
        let capture = unwrap main.getCapture()
        main.timeline?.stop()

        switch cxt.id
        {
        case .DoUndo:
            if capture.isTracingPolygon()
            {
                capture.stopDrag(main.editWnd.editView)
                capture.endInteractiveMove()
            }

            capture.undo()

        case .DoRedo:
            capture.redo()
        }

        capture.selectionHasChanged()
        return true
    }
}
