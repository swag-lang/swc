using Gui

// The commands that align the selected forms and move them through the stacking order.
struct ActionAlign {}

impl ActionAlign
{
    const CommandPrefix = "capture.align."

    const AlignLeft    = "capture.align.alignLeft"
    const AlignCenter  = "capture.align.alignCenter"
    const AlignRight   = "capture.align.alignRight"
    const AlignTop     = "capture.align.alignTop"
    const AlignMiddle  = "capture.align.alignMiddle"
    const AlignBottom  = "capture.align.alignBottom"
    const SendToFront  = "capture.align.sendToFront"
    const SendToBack   = "capture.align.sendToBack"
    const MoveForward  = "capture.align.moveForward"
    const MoveBackward = "capture.align.moveBackward"
}

impl IActionUI for ActionAlign
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let main = mainWndOf(cxt)

        if updateFromTable(cxt, evt, [
            CmdDesc{AlignLeft, appStrings().act_AlignLeft, .MultiSel, hideDisabled: false, icon: mainWndOf(cxt).icon(.TextAlignLeft)},
            CmdDesc{AlignCenter, appStrings().act_AlignCenter, .MultiSel, hideDisabled: false, icon: mainWndOf(cxt).icon(.TextAlignCenter)},
            CmdDesc{AlignRight, appStrings().act_AlignRight, .MultiSel, hideDisabled: false, icon: mainWndOf(cxt).icon(.TextAlignRight)},
            CmdDesc{AlignTop, appStrings().act_AlignTop, .MultiSel, hideDisabled: false, icon: mainWndOf(cxt).icon(.AlignTop)},
            CmdDesc{AlignMiddle, appStrings().act_AlignMiddle, .MultiSel, hideDisabled: false, icon: mainWndOf(cxt).icon(.AlignMiddle)},
            CmdDesc{AlignBottom, appStrings().act_AlignBottom, .MultiSel, hideDisabled: false, icon: mainWndOf(cxt).icon(.AlignBottom)}])
        {
            return true
        }

        let capture = editorCaptureOf(main)
        let hasSel  = capture and capture.selection.count

        switch cxt.id
        {
        case .SendToFront:
            evt.updatedFields |= .Disabled | .Icon | .Name
            evt.name          = appStrings().act_SendToFront
            evt.disabled      = not hasSel or capture!.selection.contains(capture.forms.count - 1)
            evt.icon          = main.theme().icon(.BringToFront)

        case .SendToBack:
            evt.updatedFields |= .Disabled | .Icon | .Name
            evt.name          = appStrings().act_SendToBack
            evt.disabled      = not hasSel or capture!.selection.contains(0_u64)
            evt.icon          = main.theme().icon(.SendToBack)

        case .MoveForward:
            evt.updatedFields |= .Disabled | .Icon | .Name
            evt.name          = appStrings().act_MoveForward
            evt.disabled      = not hasSel or capture!.selection.contains(capture.forms.count - 1)
            evt.icon          = main.theme().icon(.BringForward)

        case .MoveBackward:
            evt.updatedFields |= .Disabled | .Icon | .Name
            evt.name          = appStrings().act_MoveBackward
            evt.disabled      = not hasSel or capture!.selection.contains(0_u64)
            evt.icon          = main.theme().icon(.SendBackward)
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main    = mainWndOf(cxt)
        let capture = unwrap main.getCapture()

        var undo: *Undo
        switch cxt.id
        {
        case .AlignLeft:    undo = capture.newUndo(.AlignLeft)
        case .AlignCenter:  undo = capture.newUndo(.AlignCenter)
        case .AlignRight:   undo = capture.newUndo(.AlignRight)
        case .AlignTop:     undo = capture.newUndo(.AlignTop)
        case .AlignMiddle:  undo = capture.newUndo(.AlignMiddle)
        case .AlignBottom:  undo = capture.newUndo(.AlignBottom)
        case .SendToFront:  undo = capture.newUndo(.MoveToFront)
        case .SendToBack:   undo = capture.newUndo(.MoveToBack)
        case .MoveForward:  undo = capture.newUndo(.MoveForward)
        case .MoveBackward: undo = capture.newUndo(.MoveBackward)
        default:            return false
        }

        Swag.assert(undo != null)
        capture.pushUndo(undo)
        main.invalidate()

        return true
    }
}
