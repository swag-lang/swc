using Gui, Core

// The commands on the form selection: select, invert, delete, and the snap and freeze toggles.
struct ActionSelection {}

impl ActionSelection
{
    const CommandPrefix = "capture.selection."

    const SelectAll       = "capture.selection.selectAll"
    const SelectSameAll   = "capture.selection.selectSameAll"
    const DeSelectAll     = "capture.selection.deSelectAll"
    const InvertSelection = "capture.selection.invertSelection"
    const DeleteSelection = "capture.selection.deleteSelection"
    const Snap            = "capture.selection.snap"
    const Freeze          = "capture.selection.freeze"
}

impl IActionUI for ActionSelection
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        if cxt.id == .DeleteSelection
        {
            evt.updatedFields |= .RenderingHint
            evt.renderingHint |= .Critical
        }

        let main    = mainWndOf(cxt)
        let capture = editorCaptureOf(main)
        let hasSel  = capture and capture.selection.count
        let isLib   = main.libraryMode

        switch cxt.id
        {
        case .SelectAll:
            evt.updatedFields |= .Icon
            evt.icon          = mainWndOf(cxt).icon(.Select)
            evt.updatedFields |= .Disabled | .Name
            evt.disabled      = not capture or not capture.forms.count or isLib
            evt.name          = appStrings().act_SelectAll

        case .SelectSameAll:
            evt.updatedFields |= .Icon
            evt.icon          = mainWndOf(cxt).icon(.Group)
            evt.updatedFields |= .Disabled | .Name
            evt.disabled      = not capture or not capture.forms.count or not hasSel or isLib
            evt.name          = appStrings().act_SelectSimilar

        case .DeSelectAll:
            evt.updatedFields |= .Icon
            evt.icon          = mainWndOf(cxt).icon(.Select)
            evt.updatedFields |= .Disabled | .Name
            evt.disabled      = not capture or not hasSel or isLib
            evt.name          = appStrings().act_DeselectAll

        case .InvertSelection:
            evt.updatedFields |= .Icon
            evt.icon = mainWndOf(cxt).icon(.InvertSelection)
            evt.updatedFields |= .Disabled | .Name

            // Nothing to invert when there are no forms (matches SelectAll).
            evt.disabled = not capture or not capture.forms.count or isLib
            evt.name     = appStrings().act_InvertSelection

        case .DeleteSelection:
            evt.updatedFields |= .Disabled | .Name | .Icon
            evt.disabled      = not hasSel
            evt.name          = appStrings().act_Delete
            evt.icon          = main.theme().icon(.Remove)

        case .Snap:
            evt.updatedFields |= .Icon
            evt.icon          = mainWndOf(cxt).icon(.Snap)
            evt.updatedFields |= .Name | .Checked
            evt.name          = appStrings().act_SnapToForms
            evt.checked       = main.snap

        case .Freeze:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Lock)
            evt.updatedFields |= .Name | .Checked | .Disabled
            evt.name          = appStrings().act_FreezeSelection
            evt.checked       = main.freezeSel
            evt.disabled      = not capture or isLib
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main    = mainWndOf(cxt)
        let capture = unwrap main.getCapture()

        switch cxt.id
        {
        case .SelectAll:
            capture.selection.clear()
            for i in capture.forms.count
            {
                capture.selection.add(i)
            }

            capture.selectionHasChanged()

        case .SelectSameAll:
            let firstType = capture.getSelectedFormType()
            capture.selection.clear()
            for form, i in capture.forms
            {
                if Swag.kindOf(form) == firstType
                {
                    capture.selection.add(i)
                }
            }

            capture.selectionHasChanged()

        case .DeSelectAll:
            capture.selection.clear()
            capture.selectionHasChanged()

        case .InvertSelection:
            var newSel: Array!{u64}
            for i in capture.forms.count where not capture.selection.contains(i)
            {
                newSel.add(i)
            }

            capture.selection = newSel
            capture.selectionHasChanged()

        case .DeleteSelection:
            capture.pushUndo(capture.newUndo(.DeleteSelection))

        case .Snap:
            main.snap = not main.snap

        case .Freeze:
            main.freezeSelection(not main.freezeSel)
        }

        return true
    }
}
