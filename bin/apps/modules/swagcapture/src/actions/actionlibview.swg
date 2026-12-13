using Gui

// The commands that show or hide the ratings and link markers on library thumbnails.
struct ActionLibView {}

impl ActionLibView
{
    const Menu        = "capture.library.view.menu"
    const Ratings     = "capture.library.view.ratings"
    const LinkMarkers = "capture.library.view.linkMarkers"
}

impl IActionUI for ActionLibView
{
    mtd impl accept(cxt: ActionContext)->bool => acceptsCommandFamily(cxt.id, "capture.library.view.") and libraryWndOf(cxt) != null

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let libWnd = unwrap libraryWndOf(cxt)

        if cxt.id == .Menu
        {
            evt.name = appStrings().ui_BarView
            evt.icon = libWnd.theme().icon(.Appearance)
            evt.updatedFields |= .Name | .Icon
            return true
        }

        evt.updatedFields |= .Name | .Checked
        switch cxt.id
        {
        case .Ratings:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Star)
            evt.name          = appStrings().act_ShowRatings
            evt.checked       = libWnd.showRatingOverlay

        case .LinkMarkers:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Link)
            evt.name          = appStrings().act_ShowLinkMarkers
            evt.checked       = libWnd.showLinkOverlay
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let libWnd = unwrap libraryWndOf(cxt)

        switch cxt.id
        {
        case .Menu:
            libWnd.showViewOptions(libWnd.viewBtn)
            return true

        case .Ratings:
            libWnd.showRatingOverlay = not libWnd.showRatingOverlay

        case .LinkMarkers:
            libWnd.showLinkOverlay = not libWnd.showLinkOverlay
        }

        libWnd.view.invalidate()
        return true
    }
}
