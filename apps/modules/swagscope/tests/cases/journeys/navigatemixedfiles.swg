#global private

using Audio, Core, Gui, Viewers

// Read a mixed library from the linked Explorer, then return to the last file in an in-place listing.
#[Swag.TestTag("integration.application.journey")]
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var journey: ScopeJourney
    journey.setup(withWorkspace: true)
    let workspace = unwrap journey.window.workspace
    let paths     = [
        journey.copyData("pdf/openmp-reference.pdf", "Library/01-Reference.pdf"),
        journey.copyData("docx/poi-sample.docx", "Library/02-Report.docx"),
        journey.copyData("xlsx/navigation.xlsx", "Library/03-Workbook.xlsx"),
        journey.copyData("pptx/poi-sample.pptx", "Library/04-Briefing.pptx"),
        journey.copyData("png/appicon.png", "Library/05-Picture.png"),
        journey.copyData("y4m/sample.y4m", "Library/06-Film.y4m")]
    let keys = ["pdf", "docx", "xlsx", "pptx", "image", "video"]

    workspace.openScene([Path.combine(journey.root, "Library"), paths[0]], .SideBySide, manual: true)
    let scene  = unwrap workspace.scene()
    let source = unwrap scene.views[0].document
    let reader = unwrap scene.views[1].document
    journey.waitFor("linked folder ready", func|source|()->bool => source.isExploring() and not source.explorer!.load.started)
    journey.waitForFile(paths[0], reader)
    let explorer = unwrap source.explorer
    workspace.setSceneLink(MediaCommands.Explorer, true)
    workspace.selectView(1)
    var input = Testing.DesktopInput.create(ref journey.app, journey.surface)

    let steps = reader.readingLine.fileSteps
    Swag.require(not steps.previous.isEnabled() and steps.next.isEnabled())
    let sourceInfo = Accessibility.source(steps)
    Swag.require(sourceInfo != null)
    let names = sourceInfo.snapshot()
    Swag.require(names[1].name == "Previous File" and names[2].name == "Next File")
    steps.next.setFocus()
    input.shortcut(.Tab, .Shift)
    Swag.require(reader.focusedWindow() != steps.previous)

    for index in 6
    {
        let path = paths[index]
        if index != 0
        {
            var watch: Time.Stopwatch
            watch.start()
            if index == 1
            {
                input.click(steps.next)
            }
            else
            {
                input.shortcut(.F8, .None)
            }

            journey.waitFor("first presentable file", func|reader, path = path.toString()|()->bool => reader.currentFile == path and reader.currentView != null)
            Console.println("First visit ", keys[index], ": ", watch.elapsedMilliseconds(), " ms")
            journey.waitForFile(path, reader)
            Swag.require(explorer.selected < explorer.entries.count and explorer.entries[explorer.selected].path == path)
        }

        Swag.require(workspace.activeDocument() == reader and reader.choices[reader.activeChoiceIndex].key == keys[index])
        reader.viewerFocusTarget()?.setFocus()
        switch reader.currentView
        {
        case PdfDocument.Panel as pdf:
            let previous = pdf.pdfView.pageIndex
            input.shortcut(.PageDown, .Control)
            journey.waitFor("PDF next page", func|pdf, previous|()->bool => pdf.pdfView.pageIndex == previous + 1)

        case Xlsx.Panel as workbook:
            let previous = workbook.sheet
            input.shortcut(.PageUp, .Control)
            journey.waitFor("workbook previous visible sheet", func|workbook, previous|()->bool => workbook.sheet != previous)

        case Pptx.Panel as slides:
            input.shortcut(.PageDown, .Control)
            journey.waitFor("presentation next slide", func|slides|()->bool => slides.slide == 1)

        case Picture.Panel:

            // There is just one picture. Its own arrow stays in the image sequence.
            input.shortcut(.Right, .None)

        case Film.Panel as film:

            // This three-frame fixture can finish before the native shortcut is delivered.
            // The timer of the view stays: it is what brings back the picture of the seek asked below.
            settleVideo(film)
            Swag.require(film.showFrame(0))
            settleVideo(film)
            input.shortcut(.Right, .None)
            journey.waitFor("video seek", func|film|()->bool => not film.awaitingFrame and film.frameIndex > 0)
        }

        Swag.require(reader.currentFile == path)
    }

    Swag.require(not steps.next.isEnabled())
    input.shortcut(.F8, .None)
    Swag.require(not reader.hasFileRequest())
    reader.setFullScreen(true)
    Swag.require(not steps.isLocallyVisible())
    reader.setFullScreen(false)

    for index in reversed(5)
    {
        let path = paths[index]
        var watch: Time.Stopwatch
        watch.start()
        input.shortcut(.F8, .Shift)
        journey.waitFor("first presentable file", func|reader, path = path.toString()|()->bool => reader.currentFile == path and reader.currentView != null)
        Console.println("Return visit ", keys[index], ": ", watch.elapsedMilliseconds(), " ms")
        journey.waitForFile(path, reader)
        Swag.require(explorer.entries[explorer.selected].path == path and workspace.activeDocument() == reader)
    }

    workspace.setSceneLink(MediaCommands.Explorer, false)
    workspace.selectView(0)
    explorer.revealReader(paths[0])
    explorer.activate(explorer.selected)
    journey.waitForFile(paths[0], source)
    source.sendCommandEvent(ViewerCommands.NextFile)
    journey.waitForFile(paths[1], source)
    source.sendCommandEvent(ViewerCommands.ReturnToExplorer)
    journey.waitFor("in-place Explorer returns to the last file", func|source, explorer, last = paths[1].toString()|()->bool =>
                    source.isExploring() and
                    explorer.selected < explorer.entries.count and
                    explorer.entries[explorer.selected].path == last)
}
