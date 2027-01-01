#global private

using Core, Gui, Viewers

// A long deck names every slide but holds the content of a bounded part of them. A distant slide is
// read when it opens, and the slides far from it leave memory once the budget is spent.
#test
{
    for drawing in [false, true]
    {
        let file = drawing ? longDrawing() : longDeck()
        defer discard catch File.delete(file)
        var host: Testing.HeadlessHost
        let window = framedViewerWindow(ref host, file, false)
        let view   = assume cast(*Pptx.Panel, window.currentView)
        Swag.require(view.presentation.slides.count == LongDeckSlides and view.slide == 0)
        finishDecoding(ref host, view)
        Swag.require(decodedSlides(view) <= Pptx.OpeningSlides + 1)
        Swag.require(Utf8.contains(view.presentation.slides[299].title, "Slide") and view.presentation.slides[299].deferred)

        // The budget is already spent, so the opening slides go away when the last one arrives.
        view.decodedBytes = Pptx.decodedSlidesByteLimit() * 4
        view.sendCommandEvent("scope.pptx.last")
        Swag.require(view.slide == 299 and view.isLoading())
        finishDecoding(ref host, view)
        Swag.require(not view.isLoading() and view.view != null)
        Swag.require(view.view.findText("Slide number 300"))
        Swag.require(view.presentation.slides[0].deferred and decodedSlides(view) <= 3)

        view.turn(-1)
        finishDecoding(ref host, view)
        Swag.require(view.slide == 298 and view.view.findText("Slide number 299"))

        // The printer reads the slides that left memory from the same package.
        var printed = Pptx.PrintPages.capture(ref view.presentation)
        let pages: Gui.Print.IPageSource = ref printed
        Swag.require(pages.pageCount() == LongDeckSlides)
        let size = expect pages.pageSize(150)
        Swag.require((expect pages.renderPage(150, 0.25, {0, 0, size.x, size.y})).isValid())
    }
}

// A slide whose package changed says so and leaves the rest of the deck readable.
#test
{
    let file = longDeck()
    defer discard catch File.delete(file)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    window.stopTimer(ref window.fileWatchTimer)
    finishDecoding(ref host, view)
    discard expect File.writeAllText(file, "replaced")

    view.showSlide(200)
    finishDecoding(ref host, view)
    Swag.require(view.presentation.slides[200].failure.count and Utf8.contains(view.presentation.slides[200].failure, Pptx.texts().err_Changed))
    Swag.require(view.view!.findText("This presentation changed"))
    view.showSlide(1)
    Swag.require(view.view.findText("Slide number 2"))
}
