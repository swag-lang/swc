using Core, Gui

// Commands that apply and manage the quick styles of the current tool.
struct ActionQuickStyle {}

struct QuickStyleCommandOptions
{
    preset:      u64
    name:        String
    fromPopover: bool
}

impl ActionQuickStyle
{
    const CommandPrefix = "capture.quickStyle."

    const Reset   = "capture.quickStyle.reset"
    const Keep    = "capture.quickStyle.keep"
    const Apply   = "capture.quickStyle.apply"
    const Rename  = "capture.quickStyle.rename"
    const Replace = "capture.quickStyle.replace"
    const Remove  = "capture.quickStyle.remove"

    const PresetIds = [Apply, Rename, Replace, Remove]
}

impl IActionUI for ActionQuickStyle
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let quick = quickStylesOf(cxt)
        let main  = quick?.main orelse mainWndOf(cxt)
        let texts = appStrings()

        var icon: ThemeIcons
        switch cxt.id
        {
        case .Keep:
            evt.name = texts.ui_KeepCurrentQuickStyle
            icon     = .Plus

        case .Apply:
            evt.name = texts.ui_ApplyQuickStyle
            icon     = .Play

        case .Rename:
            evt.name = texts.ui_RenameQuickStyle
            icon     = .Edit

        case .Replace:
            evt.name = texts.ui_ReplaceQuickStyle
            icon     = .Update

        case .Remove:
            evt.name = texts.ui_RemoveQuickStyle
            icon     = .Remove

        case .Reset:
            evt.name = texts.act_RestoreDefaultStyles
            icon     = .Undo
        }

        if Slice.contains(ActionQuickStyle.PresetIds, cxt.id)
        {
            evt.argumentType = #typeof(QuickStyleCommandOptions)
        }

        evt.icon = main.theme().icon(icon)
        evt.updatedFields |= .Name | .Icon
        if cxt.id != .Reset
        {
            evt.disabled = not quick or not editorCaptureOf(main)
            if quick and cxt.id == .Keep
            {
                evt.disabled = evt.disabled or not quick.canAddCurrentStyle()
            }

            evt.updatedFields.add(.Disabled)
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let quick = quickStylesOf(cxt)
        if not quick
        {
            return true
        }

        switch cxt.id
        {
        case .Reset:
            quick.resetQuickStyles()

        case .Keep:
            quick.addCurrentStyle()

        case .Apply, .Rename, .Replace, .Remove:
            if editorCaptureOf(quick.main)
            {
                var options: QuickStyleCommandOptions
                discard catch Commands.parse(ref options, cxt.arguments) { return true; }
                quick.editPreset(cxt.id, options)
            }
        }

        return true
    }
}

private func quickStylesOf(cxt: ActionContext)->maybe *QuickWnd
{
    if cxt.wnd is QuickWnd as quick
    {
        return quick
    }

    return mainWndOf(cxt).quickWnd
}
