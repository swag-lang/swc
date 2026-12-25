using Gui, Core

// The commands that size the thumbnails of the recent strip and of the library.
struct ActionRecentSize {}

impl ActionRecentSize
{
    const CommandPrefix = "capture.recentSize."

    const RecentSmall  = "capture.recentSize.recentSmall"
    const RecentMedium = "capture.recentSize.recentMedium"
    const RecentBig    = "capture.recentSize.recentBig"
    const LibSmall     = "capture.recentSize.libSmall"
    const LibMedium    = "capture.recentSize.libMedium"
    const LibBig       = "capture.recentSize.libBig"
}

impl IActionUI for ActionRecentSize
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let main = mainWndOf(cxt)

        switch cxt.id
        {
        // These choices still size the recent-capture strip. The complete lens keeps them
        // under Recent, while the general View menu stays focused on the current surface.
        case .RecentSmall:
            evt.updatedFields |= .Icon
            evt.icon          = mainWndOf(cxt).icon(.ViewSmall)
            evt.updatedFields |= .Name | .ToolTip | .Checked | .RenderingHint
            evt.renderingHint = .ExclusiveGroup
            evt.name          = appStrings().act_SmallView
            evt.toolTip       = appStrings().tip_SmallRecent
            evt.checked       = main.bottomSize == .Small

        case .RecentMedium:
            evt.updatedFields |= .Icon
            evt.icon          = mainWndOf(cxt).icon(.ViewMedium)
            evt.updatedFields |= .Name | .ToolTip | .Checked | .RenderingHint
            evt.renderingHint = .ExclusiveGroup
            evt.name          = appStrings().act_MediumView
            evt.toolTip       = appStrings().tip_MediumRecent
            evt.checked       = main.bottomSize == .Medium

        case .RecentBig:
            evt.updatedFields |= .Icon
            evt.icon          = mainWndOf(cxt).icon(.ViewBig)
            evt.updatedFields |= .Name | .ToolTip | .Checked | .RenderingHint
            evt.renderingHint = .ExclusiveGroup
            evt.name          = appStrings().act_BigView
            evt.toolTip       = appStrings().tip_BigRecent
            evt.checked       = main.bottomSize == .Big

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
        case .RecentSmall:  main.setBottomSize(.Small)
        case .RecentMedium: main.setBottomSize(.Medium)
        case .RecentBig:    main.setBottomSize(.Big)
        case .LibSmall:     main.libWnd.setPreviewSize(PreviewSize.Small)
        case .LibMedium:    main.libWnd.setPreviewSize(PreviewSize.Medium)
        case .LibBig:       main.libWnd.setPreviewSize(PreviewSize.Big)
        }

        return true
    }
}

impl MainWnd
{
    // Returns the height of the recent strip at the preview size in force.
    mtd bottomHeight()->f32
    {
        let controls = .themeMetrics().miniBar_ButtonSize
        switch #complete .bottomSize
        {
        case .Small:  return 88 + controls
        case .Medium: return 136 + controls
        case .Big:    return 232 + controls
        }
    }

    // Sets the height of the recent strip, sliding to it when `animated`.
    mtd setBottomSize(bottomSize: BottomSize, animated = true)
        where ends any Application.animator
    {
        .bottomSize = bottomSize
        let height = .bottomHeight()

        if animated
        {
            discard .app().animator.animateLayoutHeight(.recentBar, height)
        }
        else
        {
            .recentBar.resize(0, height)
            .applyLayout(Math.Point{.position.width, .position.height})
        }

        .updateCommandState()
    }
}
