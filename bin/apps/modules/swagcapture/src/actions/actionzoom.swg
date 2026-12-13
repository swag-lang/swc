using Gui

// The commands that zoom the editor.
struct ActionZoom {}

impl ActionZoom
{
    const CommandPrefix = "capture.zoom."

    const Zoom1   = "capture.zoom.zoom1"
    const ZoomFit = "capture.zoom.zoomFit"
    const ZoomIn  = "capture.zoom.zoomIn"
    const ZoomOut = "capture.zoom.zoomOut"
}

impl IActionUI for ActionZoom
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let main    = mainWndOf(cxt)
        let capture = editorCaptureOf(main)

        switch cxt.id
        {
        case .Zoom1:
            evt.updatedFields |= .Name | .Disabled | .Icon
            evt.name          = appStrings().act_ActualSize
            evt.disabled      = not capture
            evt.icon          = main.theme().icon(.ActualSize)

        case .ZoomFit:
            evt.updatedFields |= .Name | .Disabled | .Icon
            evt.name          = appStrings().act_FitToView
            evt.disabled      = not capture
            evt.icon          = main.theme().icon(.FitView)

        case .ZoomIn:
            evt.updatedFields |= .Name | .Disabled | .Icon
            evt.name          = appStrings().act_ZoomIn
            evt.disabled      = not capture or not main.editWnd.editView.canZoomIn()
            evt.icon          = main.theme().icon(.ZoomIn)

        case .ZoomOut:
            evt.updatedFields |= .Name | .Disabled | .Icon
            evt.name          = appStrings().act_ZoomOut
            evt.disabled      = not capture or not main.editWnd.editView.canZoomOut()
            evt.icon          = main.theme().icon(.ZoomOut)
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main = mainWndOf(cxt)
        let view = main.editWnd.editView

        switch cxt.id
        {
        case .Zoom1:   view.setZoom(1)
        case .ZoomFit: view.zoomToFit()
        case .ZoomIn:  view.zoomIn()
        case .ZoomOut: view.zoomOut()
        }

        return true
    }
}
