using Gui, Core

// The application commands that switch between the library and the editor, open the hub,
// minimize, and exit.
struct ActionGlobal {}

impl ActionGlobal
{
    const CommandPrefix = "capture.window."

    const ShowLibrary = "capture.window.showLibrary"
    const Exit        = "capture.window.exit"
    const Minimize    = "capture.window.minimize"
    const ShowEditor  = "capture.window.showEditor"
    const ShowHub     = "capture.window.showHub"
}

impl IActionUI for ActionGlobal
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let main = mainWndOf(cxt)

        switch cxt.id
        {
        case .ShowEditor:
            evt.updatedFields |= .Name | .Icon
            evt.name = appStrings().act_ShowEditor
            evt.icon = main.theme().icon(.Edit)

        case .ShowHub:
            evt.updatedFields |= .Name | .Icon
            evt.name = appStrings().act_ShowHub
            evt.icon = main.icon(.Capture)

        case .ShowLibrary:
            evt.updatedFields |= .Name | .Checked | .Icon
            evt.name          = appStrings().act_Library
            evt.checked       = main.libraryMode
            evt.icon          = main.icon(.Library)

        case .Exit:
            evt.updatedFields |= .Name | .Icon
            evt.name = appStrings().act_Quit
            evt.icon = main.theme().icon(.Quit)

        case .Minimize:
            evt.updatedFields |= .Name | .Icon
            evt.name = appStrings().act_Minimize
            evt.icon = main.icon(.Resident)
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main = mainWndOf(cxt)

        switch cxt.id
        {
        case .ShowEditor:
            if main.libraryMode
            {
                main.swapLibraryMode()
            }

            main.showWindow()

        case .ShowHub:
            main.showHub()

        case .ShowLibrary:
            if main.workspace == .Editor or not main.libraryMode
            {
                main.swapLibraryMode()
            }

            main.showWindow()

        case .Exit:
            main.closeResidentNotice()
            main.residentPanel?.close()
            main.saveAppState()

            // A deferred save that hasn't fired yet, and a background save still
            // writing, must both land before the process goes away.
            let capture = main.editWnd.getCapture()
            if capture and capture.changed
            {
                main.saveCapture(capture)
            }

            main.flushCaptureSave()

            if main.libWnd != null
            {
                main.libWnd.requestClose()
            }

            main.postQuitEvent()

        case .Minimize:
            main.enterResident()
        }

        return true
    }
}

impl MainWnd
{
    // Switches between the editor and the library.
    mtd swapLibraryMode()
    {
        if .libraryMode and .recentWnd.returnToEditor
        {
            .recentWnd.cancelRequestedSelection()
        }

        .libraryMode = not .libraryMode

        // The work area carries the dock, the inspector, the mini-bar and the hint line of the
        // editor: in library mode there is no form to draw and no form to style, so they leave
        // with it instead of standing empty. The recent strip is a strip of the editor too.
        .recentBar.show(.showRecent and not .libraryMode)
        .libWnd.view.imgSpin.show(.libraryMode and .libWnd.view.isBusy())

        let outgoing = .libraryMode ? .editArea : cast(*Wnd, .libWnd)
        let incoming = .libraryMode ? cast(*Wnd, .libWnd) : .editArea

        incoming.show()
        outgoing.hide()
        .surface?.clearFocus()
        outgoing.resetPresentation()

        // A newly shown window presents its destination on the first frame. Within a visible
        // window, slide without fading to avoid recording the whole page on every frame.
        if let surface = .surface where not surface.isHidden and not surface.isMinimized
        {
            let travel = Math.Point{0, .themeMetrics().motion_PageOffset}
            incoming.setPresentationOffset(travel)
            var options: AnimationOptions
            options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_PageSeconds)
            options.easing   = .EaseOut
            discard .app().animator.animatePoint(incoming,
                                                 AnimationChannel.from("Capture.Page.Offset"),
                                                 travel,
                                                 {},
                                                 func(wnd, value) { wnd.setPresentationOffset(value) },
                                                 options)
        }

        .applyLayout()
        if .libraryMode
        {
            .libWnd.fill()
            .libWnd.view.setFocus()
        }
        else
        {
            .editWnd.editView.setFocus()
        }

        .updateReading()
        .updateState()
    }
}
