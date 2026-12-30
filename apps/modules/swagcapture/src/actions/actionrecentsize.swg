using Gui, Core

// The commands that size the thumbnails of the library.
struct ActionRecentSize {}

impl ActionRecentSize
{
    const CommandPrefix = "capture.recentSize."

    const LibSmall  = "capture.recentSize.libSmall"
    const LibMedium = "capture.recentSize.libMedium"
    const LibBig    = "capture.recentSize.libBig"
}

impl IActionUI for ActionRecentSize
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let main = mainWndOf(cxt)

        switch cxt.id
        {
        case .LibSmall:
            evt.updatedFields |= .Icon
            evt.icon          = mainWndOf(cxt).icon(.ViewSmall)
            evt.updatedFields |= .Name | .Checked | .RenderingHint
            evt.renderingHint = .ExclusiveGroup
            evt.name          = appStrings().act_SmallView
            evt.checked       = main.libWnd.previewSize == PreviewSize.Small

        case .LibMedium:
            evt.updatedFields |= .Icon
            evt.icon          = mainWndOf(cxt).icon(.ViewMedium)
            evt.updatedFields |= .Name | .Checked | .RenderingHint
            evt.renderingHint = .ExclusiveGroup
            evt.name          = appStrings().act_MediumView
            evt.checked       = main.libWnd.previewSize == PreviewSize.Medium

        case .LibBig:
            evt.updatedFields |= .Icon
            evt.icon          = mainWndOf(cxt).icon(.ViewBig)
            evt.updatedFields |= .Name | .Checked | .RenderingHint
            evt.renderingHint = .ExclusiveGroup
            evt.name          = appStrings().act_BigView
            evt.checked       = main.libWnd.previewSize == PreviewSize.Big
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main = mainWndOf(cxt)

        switch cxt.id
        {
        case .LibSmall:     main.libWnd.setPreviewSize(PreviewSize.Small)
        case .LibMedium:    main.libWnd.setPreviewSize(PreviewSize.Medium)
        case .LibBig:       main.libWnd.setPreviewSize(PreviewSize.Big)
        }

        return true
    }
}
