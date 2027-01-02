#global internal

using Core, Gui

// The movement of the pages of a document: the home, the Explorer, a file, a location. A page is
// shown or hidden at once for the hand and the keyboard, and only its picture moves.
impl ViewerWindow
{
    // Lets `page` arrive, from the left when the reader comes back to it.
    mtd enterPage(page: *Wnd, back = false)
    {
        .pageLeft = false
        if .thumbnailMode
        {
            .showPageStill(page)
            return
        }

        let travel = .themeMetrics().motion_PageOffset
        discard .app().animator.arrive(page, {back ? -travel : travel, 0})
    }

    // Shows `page` whole, even when it was still leaving or arriving.
    mtd showPageStill(page: *Wnd)
    {
        discard .app().animator.fadeIn(page, {})
        page.resetPresentation()
    }

    // Lets `page` fade out. One that was never `painted` goes without a picture: a window that
    // opens on a file must not show the home first.
    mtd leavePage(page: *Wnd, painted = true)
    {
        if not page.isLocallyVisible()
        {
            return
        }

        if .thumbnailMode or not painted
        {
            page.hide(keepActivities: true)
            page.resetPresentation()
            return
        }

        .pageLeft    = true
        .leavingPage = page
        discard .app().animator.leave(page, keepActivities: true)
    }

    // Keeps the picture of the page that fades out where it was, when the bar of the page that takes
    // its place moves the document by the opposite of `travel`.
    mtd holdLeavingPage(travel: Math.Point)
    {
        for child in .documentPanel.children where child == .leavingPage and
                                                   not child.isLocallyVisible() and
                                                   .app().animator.isActive(child, AnimationChannel.from("Gui.Float.Opacity"))
        {
            child.setPresentationOffset(child.presentationOffset + travel)
        }
    }

    // Shows the file just opened. It arrives when it takes the place of another page; a file that
    // follows another one replaces it at once, and so does a picture that is costly to fade.
    mtd enterFile(view: *Wnd, key: string)
    {
        let arrives = .pageLeft and key != "model" and key != "video"
        .pageLeft = false
        if arrives
        {
            .enterPage(view)
        }
        else
        {
            view.show()
        }
    }
}
