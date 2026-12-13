using Gui

// The commands on the library trash: show it, empty it, restore from it, delete for good.
struct ActionLibTrash {}

impl ActionLibTrash
{
    const Toggle        = "capture.library.trash.toggle"
    const Empty         = "capture.library.trash.empty"
    const Restore       = "capture.library.trash.restore"
    const DeleteForever = "capture.library.trash.deleteForever"
}

impl IActionUI for ActionLibTrash
{
    mtd impl accept(cxt: ActionContext)->bool => acceptsCommandFamily(cxt.id, "capture.library.trash.") and libraryWndOf(cxt) != null

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        if cxt.id == .Empty or cxt.id == .DeleteForever
        {
            evt.updatedFields |= .RenderingHint
            evt.renderingHint |= .Critical
        }

        let libWnd = unwrap libraryWndOf(cxt)
        let hasSel = libWnd.hasSelected()

        switch cxt.id
        {
        case .Toggle:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Remove)
            evt.updatedFields |= .Name | .Checked
            evt.name          = appStrings().act_RecycleBin
            evt.checked       = libWnd.trashMode

        case .Empty:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.RemoveAll)
            evt.updatedFields |= .Name
            evt.name          = appStrings().act_EmptyRecycleBin

        case .Restore:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Undo)
            evt.updatedFields |= .Name | .Disabled
            evt.name          = appStrings().act_Restore
            evt.disabled      = not hasSel

        case .DeleteForever:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Remove)
            evt.updatedFields |= .Name | .Disabled
            evt.name          = appStrings().act_DeletePermanently
            evt.disabled      = not hasSel
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let libWnd = unwrap libraryWndOf(cxt)

        switch cxt.id
        {
        case .Toggle:
            libWnd.setTrashMode(not libWnd.trashMode)

        case .Empty:
            let result = MessageDlg.confirm(unwrap libWnd.main.surface, appStrings().msg_EraseTrash)
            if result == MessageDlg.BtnYes
            {
                Library.emptyTrash()
                if libWnd.trashMode
                {
                    catch libWnd.view.fill()
                }

                libWnd.invalidate()
            }

        case .Restore:
            libWnd.restoreSelected()

        case .DeleteForever:
            let result = MessageDlg.confirm(unwrap libWnd.main.surface, appStrings().msg_EraseSelected)
            if result == MessageDlg.BtnYes
            {
                libWnd.deleteForeverSelected()
            }
        }

        return true
    }
}
