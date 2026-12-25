using Core, Gui, Pixel

// Commands of the in-place editor that prepares a capture before sending it elsewhere.
struct ActionInPlace {}

impl ActionInPlace
{
    const CommandPrefix = "capture.inPlace."

    const Lens         = "capture.inPlace.lens"
    const Tool         = "capture.inPlace.tool"
    const Color        = "capture.inPlace.color"
    const Kind         = "capture.inPlace.kind"
    const Pin          = "capture.inPlace.pin"
    const Editor       = "capture.inPlace.editor"
    const Save         = "capture.inPlace.save"
    const Copy         = "capture.inPlace.copy"
    const CopyAndQuit  = "capture.inPlace.copyAndQuit"
    const Record       = "capture.inPlace.record"
    const Cancel       = "capture.inPlace.cancel"
    const FollowTarget = "capture.inPlace.followTarget"

    const PictureOutputs = [Copy, Pin, Editor, CopyAndQuit]
    const OutputIds      = [Color, Pin, Editor, Save, Copy, CopyAndQuit, Record, FollowTarget, Cancel]
}

struct InPlaceColorOptions { argb: u32 }
struct InPlaceToolOptions { tool: InPlaceEditMode }
private struct InPlaceKindOptions { kind: CaptureMedia }
struct InPlaceTargetOptions { follow: bool }

impl IActionUI for ActionInPlace
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let editor    = assume cast(*InPlaceEditWnd, cxt.wnd)
        let texts     = appStrings()
        let recording = g_CaptureMedia != .Picture
        var icon: ThemeIcons
        switch cxt.id
        {
        case .Color:
            evt.argumentType = #typeof(InPlaceColorOptions)
            evt.name         = texts.act_SetColor
            icon             = .Edit
            evt.hidden       = recording

        case .Tool:
            evt.argumentType = #typeof(InPlaceToolOptions)
            evt.name         = texts.lens_Tools
            icon             = .Edit
            evt.hidden       = recording

        case .Kind:
            evt.argumentType = #typeof(InPlaceKindOptions)
            evt.name         = kindName(g_CaptureMedia)
            icon             = .Options

        case .Pin:
            evt.name   = texts.act_Pin
            icon       = .Link
            evt.hidden = recording

        case .Editor:
            evt.name   = texts.act_InpEditor
            icon       = .Edit
            evt.hidden = recording

        case .Save:
            evt.name   = texts.act_InpSave
            icon       = .SaveAs
            evt.hidden = recording

        case .Copy:
            evt.name   = texts.act_InpCopy
            icon       = ThemeIcons.Copy
            evt.hidden = recording

        case .CopyAndQuit:
            evt.name   = texts.act_InpCopyAndQuit
            icon       = .Quit
            evt.hidden = not editor.canCopyAndQuit()

        case .Record:
            evt.name   = texts.ui_AimRecord
            icon       = .Play
            evt.hidden = not recording

        case .FollowTarget:
            evt.argumentType = #typeof(InPlaceTargetOptions)
            evt.name         = captureTargetLabel()
            icon             = .Link
            evt.hidden       = not recording or g_CaptureWindow.nativeWindow == 0
            evt.checked      = g_CaptureAnchored
            evt.updatedFields.add(.Checked)

        case .Cancel:
            evt.name = texts.tip_InpClose
            icon     = .WndClose

        default:
            return false
        }

        evt.icon          = editor.theme().icon(icon)
        evt.disabled      = evt.hidden
        evt.updatedFields |= .Name | .Icon | .Disabled | .Hidden
        if Slice.contains(ActionInPlace.PictureOutputs, cxt.id)
        {
            evt.checked       = cxt.id == editor.source.inPlaceOutputCommand()
            evt.renderingHint = .ExclusiveGroup
            evt.updatedFields |= .Checked | .RenderingHint
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let editor    = assume cast(*InPlaceEditWnd, cxt.wnd)
        let recording = g_CaptureMedia != .Picture
        switch cxt.id
        {
        case .Lens:
            editor.lens?.open()

        case .Color where not recording:
            var options: InPlaceColorOptions
            let parsed = catch Commands.parse(ref options, cxt.arguments) { return true; }
            if parsed.isSet(ref options.argb)
            {
                editor.setToolColor(Pixel.Color.fromArgb(options.argb))
            }

        case .Tool where not recording:
            var options: InPlaceToolOptions
            let parsed = catch Commands.parse(ref options, cxt.arguments) { return true; }
            if parsed.isSet(ref options.tool)
            {
                editor.editMode = options.tool
                editor.updateEditMode()
            }

        case .Kind:
            if not cxt.arguments.count
            {
                if let button = editor.kindButton
                {
                    editor.showKindMenu(button)
                }

                return true
            }

            var options: InPlaceKindOptions
            let parsed = catch Commands.parse(ref options, cxt.arguments) { return true; }
            if parsed.isSet(ref options.kind) and Slice.contains(KindMedia, options.kind)
            {
                editor.setMedia(options.kind)
            }

        case .FollowTarget where recording and g_CaptureWindow.nativeWindow != 0:
            var options: InPlaceTargetOptions
            let parsed = catch Commands.parse(ref options, cxt.arguments) { return true; }
            editor.followTarget(parsed.isSet(ref options.follow) ? options.follow : not g_CaptureAnchored)

        case .Pin where not recording:
            editor.pin()

        case .Editor where not recording:
            editor.toEditor()

        case .Save where not recording:
            editor.save()

        case .Copy where not recording:
            editor.copy()

        case .CopyAndQuit where editor.canCopyAndQuit():
            editor.copy(quitAfterCopy: true)

        case .Record where recording:
            editor.record()

        case .Cancel:
            InPlaceEditWnd.exitWithResult(false)
        }

        return true
    }
}

impl MainWnd
{
    mtd const canCopyAndQuitInPlace()->bool
        => ClipboardSurvivesExit and .workspace != .Resident

    // Older settings and unavailable commands fall back to Copy.
    mtd const inPlaceOutputCommand()->WndId
    {
        if .lastInPlaceOutput == ActionInPlace.CopyAndQuit and not .canCopyAndQuitInPlace()
        {
            return ActionInPlace.Copy
        }

        for id in ActionInPlace.PictureOutputs where .lastInPlaceOutput == id
        {
            return id
        }

        return ActionInPlace.Copy
    }

    mtd rememberInPlaceOutput(id: WndId)
    {
        if .lastInPlaceOutput != id
        {
            .lastInPlaceOutput = id
            .saveAppState()
        }
    }
}
