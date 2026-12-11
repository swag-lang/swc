#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Page navigation still works while Find owns focus, and never navigates to another file.
#test
{
    let fileName = createPdfFixture()
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    let pdf    = assume cast(*PdfDocument.Panel, window.currentView)
    Swag.require(pdf.pageLabel.text() == Viewer.pageReading(.Page, 0, 2))
    Swag.require(not pdf.previousButton.isEnabled() and pdf.nextButton.isEnabled())
    Swag.require(window.viewerBar.isLocallyVisible())

    // The page controls float over the foot of the document rather than under it.
    Swag.require(window.documentPanel.margin.w == 0 and window.documentArea().contains(window.viewerBar.position))
    Swag.require(pdf.zoomLabel.surfaceRect().y >= window.readingLine.surfaceRect().y)
    window.showSearch()
    host.keyPress(.PageDown, .Control)
    Swag.require(pdf.pdfView.pageIndex == 1 and pdf.pageLabel.text() == Viewer.pageReading(.Page, 1, 2))
    Swag.require(not pdf.nextButton.isEnabled() and window.searchBox.hasFocus())
    host.keyPress(.PageDown, .Control)
    Swag.require(pdf.pdfView.pageIndex == 1 and window.currentFile == fileName)
    host.keyPress(.PageUp, .Control)
    Swag.require(pdf.pdfView.pageIndex == 0 and pdf.pageLabel.text() == Viewer.pageReading(.Page, 0, 2))
    window.searchNext.setFocus()
    host.keyPress(.Escape)
    Swag.require(not window.searchBar.isLocallyVisible())
}

// A font's total and ordinal remain valid after a jump, including both endpoints.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fontFixturePath(), true)
    let font   = assume cast(*Typeface.Panel, window.currentView)
    font.document.setFocus()
    let total = font.document.pageStarts.count
    Swag.require(total > 1 and font.pageLabel.text() == Viewer.pageText(0, total))
    host.keyPress(.PageDown, .Control)
    Swag.require(font.document.pageIndex == 1 and font.pageLabel.text() == Viewer.pageText(1, total))
    font.document.goToCharacterPage(font.document.pageStarts.back())
    host.keyPress(.PageDown, .Control)
    Swag.require(not font.nextButton.isEnabled() and font.previousButton.isEnabled())
    Swag.require(font.pageLabel.text() == Viewer.pageText(total - 1, total))
    font.document.goToCharacterPage(0x20)
    host.keyPress(.PageUp, .Control)
    Swag.require(not font.previousButton.isEnabled() and font.pageLabel.text() == Viewer.pageText(0, total))
}

// Search keeps room for typing beside the information sheet, without covering the document.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("txt/comprehensive.txt"), true, width: ViewerWindow.MinWidth)

    window.toggleInformation()
    window.showSearch()
    window.applyLayout()
    Swag.require(window.searchBox.position.width >= 120)
    Swag.require(window.searchBar.position.right() <= window.infoSheet.position.x)
    Swag.require(window.searchBox.surfaceRect().right() <= window.searchCloseButton.surfaceRect().x)
    Swag.require(window.searchNavigation.position.y == window.searchBox.position.y)
    Swag.require(window.searchOptionsButton.position.y == window.searchNavigation.position.y)
    Swag.require(window.searchBar.position.bottom() <= window.documentArea().y)
    window.searchBox.setText("the")
    host.clickWnd(window.searchCloseButton)
    Swag.require(not window.searchBar.isLocallyVisible() and window.searchBox.text() == "the")
    window.showSearch()
    Swag.require(window.searchBox.text() == "the" and window.searchBox.hasFocus())
}

// Image sets keep page arrows, total and endpoint behavior alongside the shared zoom readout.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("tiff/imageset-pages-raw.tiff"), false)
    let image  = assume cast(*Picture.Panel, window.currentView)
    image.imageView.setFocus()
    let count = cast(u64, image.imageView.movie.frameCount)
    Swag.require(count > 1 and image.frameLabel.text() == Viewer.pageText(0, count))
    host.keyPress(.PageDown, .Control)
    Swag.require(image.imageView.movie.frameIndex == 1 and image.frameLabel.text() == Viewer.pageText(1, count))
    image.imageView.setFrameIndex(cast(s32, count) - 1)
    Swag.require(not image.frameSteps.nextButton.isEnabled())
    host.keyPress(.PageDown, .Control)
    Swag.require(image.imageView.movie.frameIndex == cast(s32, count) - 1)
    window.currentCommands!.resize(240, window.currentCommands.position.height)
    window.currentCommands.applyLayout()
    Swag.require(image.frameSteps.previousButton.isLocallyVisible() and image.frameSteps.nextButton.isLocallyVisible())
    Swag.require(image.frameSteps.nextButton.position.right() <= 240)
}

// Packaged reading surfaces share one footer and the same page controls as PDF and images.
#test
{
    for fileName in ["cbz/comic.cbz", "epub/sample.epub"]
    {
        var host: Testing.HeadlessHost
        let window = framedViewerWindow(ref host, scopeTestFixturePath(fileName), true)
        let view   = window.currentView
        if view is Comic.Panel as comic
        {
            let embedded = assume cast(*EmbeddedViewer, comic.embedded)
            Swag.require(embedded.externalReadings and embedded.header.parent == window.currentInfo)
            Swag.require(not embedded.titleLabel.isLocallyVisible())
            Swag.require(embedded.header.position.width > 0 and embedded.currentInfo!.position.width > 0)
            Swag.require(embedded.currentInfo!.surfaceRect().right() <= window.readingLine.surfaceRect().right())
        }
        else
        {
            let epub = assume cast(*Epub.Panel, view)
            Swag.require(epub.view != null and epub.zoomLabel.parent == window.currentInfo)
            Swag.require(epub.zoomLabel.surfaceRect().right() <= window.readingLine.surfaceRect().right())
        }

        Swag.require(window.viewerBar.isLocallyVisible() and window.readingLine.isLocallyVisible())
        window.viewerFocusTarget()?.setFocus()
        host.keyPress(.PageDown, .Control)
        completeQueuedViewerFile(ref host, window)
        if view is Comic.Panel as comic
        {
            Swag.require(comic.activePage == 1 and comic.pageLabel.text() == Viewer.pageReading(.Page, 1, 2), Format.toString("active % · pending % · readout %", comic.activePage, comic.pendingPage, comic.pageLabel.text()))
        }
        else
        {
            let epub = assume cast(*Epub.Panel, view)
            Swag.require(epub.chapter == 1 and epub.chapterLabel.text() == Viewer.pageReading(.Chapter, 1, 2))
        }
    }
}

// The same address control accepts numbers, rejects out-of-range input and navigates the reader.
// A sheet number counts only the sheets the reader can currently visit.
#test
{
    for file in ["pptx/geometry.pptx", "odp/sample.odp", "xlsx/navigation.xlsx", "ods/sample.ods", "epub/sample.epub", "cbz/comic.cbz", "tiff/imageset-pages-raw.tiff"]
    {
        var host:  Testing.HeadlessHost
        let window = framedViewerWindow(ref host, scopeTestFixturePath(file), false)
        var steps: maybe *Viewer.PageSteps
        switch window.currentView
        {
        case Pptx.Panel as deck:       steps = ref deck.steps
        case Xlsx.Panel as book:       steps = ref book.steps
        case Epub.Panel as book:       steps = ref book.steps
        case Comic.Panel as book:      steps = ref book.steps
        case Picture.Panel as picture: steps = ref picture.frameSteps
        }

        // A paged document reads its position on the reading line, fitted to its words; a workbook
        // names its sheets there instead, and an image set keeps its counter between the arrows.
        Swag.require(steps != null and steps.totalSteps > 1, file)
        if let control = steps.counter
        {
            Swag.require(control.arrowPosition == .None and
                         control.focusPolicy == .Tab and
                         control.wndFlags.has(.ActivatesOnKey))
            Swag.require((steps.reading or control.position.width == Viewer.PageReadoutWidth) and control.toolTip.count)
        }
        else
        {
            Swag.require(window.currentView is Xlsx.Panel, file)
        }

        let dialog   = steps.createPageDialog()
        let validate = unwrap dialog.validateResult
        let next     = steps.ordinal == 0 ? 1_u64 : 0_u64
        dialog.setText("0")
        Swag.require(dialog.edit!.revalidate() == .InvalidVisible and not validate(dialog, Dialog.BtnOk))
        dialog.setText(Format.toString("%", next + 1))
        Swag.require(dialog.edit.revalidate() == .Valid and validate(dialog, Dialog.BtnOk))
        dialog.surface!.destroy()
        completeQueuedViewerFile(ref host, window)
        let expected = steps.reading ? Viewer.pageReading(steps.unit, next, steps.totalSteps) : Viewer.pageText(next, steps.totalSteps)
        Swag.require(steps.ordinal == next and (steps.counter == null or steps.counter.text() == expected), file)
    }
}
