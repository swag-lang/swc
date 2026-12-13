using Gui

// The commands that burn the selected forms, or all of them, into the capture image.
struct ActionFlatten {}

impl ActionFlatten
{
    const CommandPrefix = "capture.flatten."

    const Flatten    = "capture.flatten.flatten"
    const FlattenAll = "capture.flatten.flattenAll"
}

impl IActionUI for ActionFlatten
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        return updateFromTable(cxt, evt, [
            CmdDesc{Flatten, appStrings().act_Flatten, .Selection, hideDisabled: false, icon: mainWndOf(cxt).icon(.Flatten)},
            CmdDesc{FlattenAll, appStrings().act_FlattenAll, .Forms, hideDisabled: false, icon: mainWndOf(cxt).icon(.Flatten)}])
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main    = mainWndOf(cxt)
        let capture = unwrap main.getCapture()
        main.timeline?.stop()

        var undo: *Undo
        switch cxt.id
        {
        case .Flatten:    undo = capture.newUndo(.Flatten)
        case .FlattenAll: undo = capture.newUndo(.FlattenAll)
        default:          return false
        }

        Swag.assert(undo != null)
        capture.pushUndo(undo)
        return true
    }
}
