using Gui

// The commands that group the selected forms and break a group apart.
struct ActionGroup {}

impl ActionGroup
{
    const CommandPrefix = "capture.group."

    const Group   = "capture.group.group"
    const Ungroup = "capture.group.ungroup"
}

impl IActionUI for ActionGroup
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let main    = mainWndOf(cxt)
        let capture = editorCaptureOf(main)
        let isLib   = main.libraryMode

        switch cxt.id
        {
        case .Group:
            evt.updatedFields |= .Icon
            evt.icon          = mainWndOf(cxt).icon(.Group)
            evt.updatedFields |= .Disabled | .Name
            evt.name          = appStrings().act_Group
            evt.disabled      = isLib or not capture or not capture.canGroup()

        case .Ungroup:
            evt.updatedFields |= .Icon
            evt.icon          = mainWndOf(cxt).icon(.Ungroup)
            evt.updatedFields |= .Disabled | .Name
            evt.name          = appStrings().act_Ungroup
            evt.disabled      = isLib or not capture or not capture.canUngroup()
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main    = mainWndOf(cxt)
        let capture = unwrap main.getCapture()

        switch cxt.id
        {
        case .Group:
            if capture.canGroup()
            {
                capture.pushUndo(capture.newUndo(.Group))
            }

        case .Ungroup:
            if capture.canUngroup()
            {
                capture.pushUndo(capture.newUndo(.Ungroup))
            }
        }

        return true
    }
}
