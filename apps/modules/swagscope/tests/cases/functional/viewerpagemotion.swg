#global private

using Core, Gui

func isAtRest(page: *Wnd)->bool => page.presentationOpacity == 1 and page.presentationOffset == {}

// A page is replaced at once for the hand and the keyboard, while its picture fades. Forward and
// back come from opposite sides.
#test
{
    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false)
    let home   = window.home
    completeHomePreviews(ref host, home)
    host.setReducedMotion(false)
    discard host.render(window)
    host.finishAnimations()
    Swag.require(home.painted and isAtRest(home))

    let text   = scopeTestFixturePath("txt/comprehensive.txt")
    let folder = Path.directoryName(text) orelse ""
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    Swag.require(explorer.isLocallyVisible() and not home.isLocallyVisible())
    Swag.require(explorer.presentationOpacity == 0 and explorer.presentationOffset.x > 0)
    Swag.require(home.presentationOpacity == 1)
    host.advanceAnimations(window.themeMetrics().motion_LeaveSeconds * 0.5)
    Swag.require(home.presentationOpacity < 1 and explorer.presentationOpacity > 0)
    host.finishAnimations()
    Swag.require(isAtRest(explorer) and isAtRest(home))
    settleExplorer(ref host, window, explorer)

    // A file takes the place of the folder, and the folder comes back from the other side.
    let place = explorer.surfaceRect()
    window.queueFile(text)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView != null and not explorer.isLocallyVisible())

    // The bar of the file moves the document, not the picture of the folder that leaves.
    Swag.require(explorer.surfaceRect().y != place.y)
    Swag.require(explorer.surfaceRect().y + explorer.presentationOffset.y == place.y)
    host.finishAnimations()
    Swag.require(isAtRest(window.currentView))
    window.openExplorer(folder)
    completeViewerRetirement(ref host, window)
    Swag.require(explorer.isLocallyVisible() and explorer.presentationOffset.x < 0)
    host.finishAnimations()
    Swag.require(isAtRest(explorer))

    // Changes that follow each other before the end leave one whole page.
    window.closeFile()
    host.advanceAnimations(0.03)
    Swag.require(home.isLocallyVisible() and home.presentationOffset.x < 0)
    window.openExplorer(folder)
    host.advanceAnimations(0.03)
    window.closeFile()
    host.finishAnimations()
    discard host.render(window)
    Swag.require(home.isLocallyVisible() and not explorer.isLocallyVisible() and isAtRest(home) and isAtRest(explorer))
}

// A window that opens on a file never shows the home, and a file that follows another one
// replaces it without the movement of a page.
#test
{
    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false)
    host.setReducedMotion(false)
    Swag.require(not window.home.painted)
    window.queueFile(scopeTestFixturePath("txt/comprehensive.txt"))
    Swag.require(not window.home.isLocallyVisible() and isAtRest(window.home) and not window.pageLeft)
    completeQueuedViewerFile(ref host, window)
    Swag.require(isAtRest(unwrap window.currentView))
    window.queueFile(scopeTestFixturePath("md/comprehensive.md"))
    completeQueuedViewerFile(ref host, window)
    Swag.require(isAtRest(window.currentView))
}

// The ground under the pointer comes in, and only a picture that arrives on a page already shown
// fades. Reduced motion shows both at once.
#test
{
    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false)
    let home   = window.home
    completeHomePreviews(ref host, home)
    for ref row in home.rows
    {
        Swag.require(row.arrival < 0)
    }

    discard host.render(window)
    for reduced in [false, true]
    {
        host.setReducedMotion(reduced)
        host.moveMouse({1, 1})
        host.moveMouse(home.localToSurface(home.pictureRect(1).center()))
        Swag.require(home.hovered == 1 and home.hoverOpacity == (reduced ? 1.0 : 0.0))
        host.finishAnimations()
        Swag.require(home.hoverOpacity == 1)

        host.app.renderer.removeTexture(ref home.rows[0].texture)
        home.rows[0].texture   = {}
        home.rows[0].attempted = false
        home.requestPreview()
        completeHomePreviews(ref host, home)
        Swag.require(home.rows[0].texture.isValid() and (home.rows[0].arrival >= 0) == not reduced)
        host.finishAnimations()
    }
}
