#global private

using Core, Gui, Pixel

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    Swag.require(workspace.activeDocument().sendComputeCommandStateEvent(ViewerCommands.Print).hidden)

    workspace.openScene([scopeTestFixturePath("pdf/sample.pdf"), scopeTestFixturePath("srt/sample.srt")], .SideBySide)
    openViews(ref host, workspace)

    for index in 2_u64
    {
        workspace.selectView(index)
        let document = workspace.activeDocument()
        let state    = document.sendComputeCommandStateEvent(ViewerCommands.Print)
        Swag.require(not state.hidden and not state.disabled)
        Swag.require(state.shortcut == Input.formatKeyShortcut(.Control, .P))
        document.lens.open(">")
        var count = 0_u64
        for section in document.lens.results.sections
        {
            for ref entry in section!.entries where entry.title == Gui.strings().print_Command
            {
                count += 1
            }
        }

        Swag.require(count == 1)
        document.lens.close()
    }

    let document = workspace.activeDocument()
    Swag.require(document.currentView is Viewers.Captions.Panel)
    let view  = unwrap document.currentView
    let image = expect renderViewerForPrint(view, ref host.surface)
    let scale = view.deviceScale()
    Swag.require(image.width == cast(s32, Math.ceil(view.position.width * scale)))
    Swag.require(image.height == cast(s32, Math.ceil(view.position.height * scale)))

    var sawPrint = false
    host.app.sigFrame += func|host = ref host, ref sawPrint|(app)
    {
        let surface = app.surfaces.back()
        if surface.isHidden or surface.isDisabled
        {
            return
        }

        if surface.view() is Dialog as dialog
        {
            if dialog.title.text == Gui.strings().print_Title
            {
                sawPrint = true
                Swag.require(host.clickModalButton(Dialog.BtnCancel))
            }
        }
    }

    host.shortcut(.P, .Control)
    host.app.sigFrame.clear()
    Swag.require(sawPrint and workspace.activeDocument() == document)
}

#test
{
    let fileName = writeStreamedFile(64 * 1024)
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    defer host.shutdown()
    for choice, index in window.choices where choice.key == "hex" and index != window.activeChoiceIndex
    {
        window.selectViewer(cast(u32, index))
    }

    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is Viewers.Hex.Panel)
    let hex = assume cast(*Viewers.Hex.Panel, window.currentView)
    hex.grid.moveCaret(hex.grid.lastOffset(), false)

    requirePrintPreview(ref host)
}

func requirePrintPreview(host: *Testing.HeadlessHost, multiplePages = true)
{
    var previewed = false
    host.app.sigFrame += func|host, multiplePages, ref previewed|(app)
    {
        if not app.isInModalLoop()
        {
            return
        }

        let surface = app.surfaces.back()
        if surface.isHidden or surface.isDisabled
        {
            return
        }

        if surface.view() is Dialog as dlg
        {
            let tr    = Gui.strings()
            let title = dlg.title.text.toString()
            switch
            {
            case title == tr.print_FindingPrinters or title == tr.print_Preparing:
                break

            case title == tr.print_Title:
                Swag.require(host.clickModalButton("gui.print.preview"))

            case title == tr.print_Preview:
                if not previewed
                {
                    previewed = true
                    let next = dlg.childById("gui.print.preview.next")
                    Swag.require((next != null) == multiplePages)
                    if next
                    {
                        let count  = expect cast(*Label, unwrap dlg.childById("gui.print.preview.count"))
                        let before = String.from(count.text())
                        Swag.require(next.isEnabled())
                        host.clickWnd(next)
                        Swag.require(count.text() != before)
                    }

                    Swag.require(host.clickModalButton(Dialog.BtnCancel))
                }

            default:
                Swag.require(false, title)
            }
        }
    }

    host.shortcut(.P, .Control)
    host.app.sigFrame.clear()
    Swag.require(previewed)
}

func selectPdfPrintDestination(host: *Testing.HeadlessHost)
{
    host.app.sigFrame += func|host|(_)
    {
        if not host.setModalComboSelection("gui.print.destination", 0)
        {
            return
        }
    }
}

// Page boundaries follow absolute file offsets and include the short final row.
#test
{
    let path = Testing.tempFilePath("scope-print-hex-", ".bin")
    defer discard catch File.delete(path)
    var bytes: [803] u8
    bytes[800] = 'A'_u8
    bytes[802] = 'Z'_u8
    discard expect File.writeAllBytes(path, bytes)

    var input = Viewers.Hex.PrintPages{fileName: path, fileSize: bytes.count}
    let pages: Gui.Print.IPageSource = ref input
    Swag.require(pages.pageCount() == 2)
    let first = expect input.readPage(0)
    let last  = expect input.readPage(1)
    Swag.require(first.items.count == 50 and last.items.count == 1)
    let line = last.items[0].textValue()
    Swag.require(Utf8.startsWith(line, "00000320  41 00 5A ") and Utf8.endsWith(line, "A.Z"), line)
}

// The monthly budget fits on one sheet with the workbook's saved landscape orientation.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/monthly-budget.xlsx"), false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is Viewers.Xlsx.Panel)
    requirePrintPreview(ref host, multiplePages: false)
}

// The workbook's saved print area supplies both Ctrl+P preview and PDF export.
#test
{
    let path = worksheetPrintTestPackage()
    defer discard catch File.delete(path)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is Viewers.Xlsx.Panel)

    let baseName = unwrap Path.fileNameWithoutExtension(unwrap Path.fileName(path))
    let target   = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("%.pdf", baseName))
    discard catch File.delete(target)
    defer discard catch File.delete(target)
    selectPdfPrintDestination(ref host)
    host.clickModalButtonWhenShown("gui.print.preview", maxFrames: 600)
    host.thenClickModalButton(Dialog.BtnOk)
    host.thenAcceptModalFileDialog(target)
    host.shortcut(.P, .Control)
    host.pump()
    Swag.require(host.autoHandled, host.autoFailure)

    let pdf = expect Pdf.Reader.open(target)
    Swag.require(pdf.pageCount() == 3)
}

// The workbook's saved paper and margins reach the PDF produced by the print preview.
#test
{
    let path = worksheetPrintLayoutTestPackage()
    defer discard catch File.delete(path)
    let target = Testing.tempFilePath("scope-print-worksheet-paper-", ".pdf")
    defer discard catch File.delete(target)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is Viewers.Xlsx.Panel)

    selectPdfPrintDestination(ref host)
    host.clickModalButtonWhenShown("gui.print.preview", maxFrames: 600)
    host.thenClickModalButton(Dialog.BtnOk)
    host.thenAcceptModalFileDialog(target)
    host.shortcut(.P, .Control)
    host.pump()
    Swag.require(host.autoHandled, host.autoFailure)

    var pdf = expect Pdf.Reader.open(target)
    for index in pdf.pageCount()
    {
        let size = expect pdf.pageSize(index)
        Swag.require(size.x == 792 and size.y == 612, Format.toString("Expected Letter landscape, got % × % pt", size.x, size.y))
    }

    Swag.require(pdf.pageCount() == 4)
    let first = expect pdf.renderPage(0)
    let white = first.pixelColor(0, 0)
    Swag.require(first.pixelColor(30, 95) == white and first.pixelColor(120, 73) == white)
    var horizontalLine = false
    for y in 77 until 80 where first.pixelColor(120, y) != white
    {
        horizontalLine = true
    }

    var verticalLine = false
    for x in 35 until 38 where first.pixelColor(x, 95) != white
    {
        verticalLine = true
    }

    Swag.require(horizontalLine and verticalLine)
}

// Snapshot the rows and columns the common XLSX/ODS grid actually shows. The print workers can
// render any tile using an owned copy, even after the sheet and its borrowed cell text disappear.
#test
{
    func capture()->Viewers.Xlsx.PrintPages
    {
        var host: Testing.HeadlessHost
        host.setup(480, 320)
        defer host.shutdown()
        var sheet = Viewers.Xlsx.Sheet{name: "Budget", rowCount: 43}
        for column in 0 until 8
        {
            sheet.columns.add({hidden: column == 2})
        }

        var hidden = Viewers.Xlsx.Row{index: 1, hidden: true}
        hidden.cells.add({text: sheet.storeCellString("Hidden row")})
        sheet.rows.add(#move hidden)
        var last = Viewers.Xlsx.Row{index: 42}
        last.cells.add({column: 2, text: sheet.storeCellString("Hidden column")})
        last.cells.add({column: 7, text: sheet.storeCellString("Écart fin de mois")})
        sheet.rows.add(#move last)
        var styles:  Viewers.Xlsx.CellStyles
        var formats: Viewers.Xlsx.CellFormats
        let grid = Viewers.Xlsx.Grid.create(ref host.root, ref sheet, ref styles, ref formats, false)
        return expect Viewers.Xlsx.PrintPages.capture(grid)
    }

    var source = capture()
    let pages: Gui.Print.IPageSource = ref source
    Swag.require(pages.pageCount() == 4 and source.rows.count == 42 and source.columns.count == 7)
    Swag.require(source.rows[1].index == 2 and source.columns[2] == 3)
    let last = ref source.rows[source.rows.count - 1]
    Swag.require(last.index == 42 and last.cells.count == 1 and last.cells[0].column == 6)
    Swag.require(last.cells[0].text == "Écart fin de mois")

    let size = expect pages.pageSize(3)
    let full = expect pages.renderPage(3, 1, {0, 0, size.x, size.y})
    let crop = expect pages.renderPage(3, 1, {38, 40, 80, 32})
    Swag.require(crop.width == 80 and crop.height == 32)
    Swag.require(crop.pixelColor(0, 0) == full.pixelColor(38, 40))
    Swag.require(crop.pixelColor(0, 0) != crop.pixelColor(79, 31))
}

// Print the complete deck or drawing from its authored page model, regardless of the visible slide.
#test
{
    for fixture in ["pptx/geometry.pptx", "odg/shapes.odg"]
    {
        var host: Testing.HeadlessHost
        let window = framedViewerWindow(ref host, scopeTestFixturePath(fixture), false)
        defer host.shutdown()
        completeQueuedViewerFile(ref host, window)
        let panel = expect cast(*Viewers.Pptx.Panel, window.currentView)
        panel.showSlide(1)
        Swag.require(panel.slide == 1)
        requirePrintPreview(ref host)
        Swag.require(panel.slide == 1)
    }
}

#test
{
    var deck = Viewers.Pptx.Presentation{width: 240, height: 120}
    deck.slides.add({background: "263746"})
    deck.slides.add({background: "81AC8E"})
    deck.hiddenSlides.add({background: "A02160", hidden: true})
    var source = Viewers.Pptx.PrintPages.capture(ref deck)
    deck = {}

    let pages: Gui.Print.IPageSource = ref source
    Swag.require(pages.pageCount() == 2)
    let size = expect pages.pageSize(1)
    Swag.require(size.x == 180 and size.y == 90)
    let first = expect pages.renderPage(0, 1, {0, 0, size.x, size.y})
    let last  = expect pages.renderPage(1, 2, {5, 10, 40, 30})
    Swag.require(first.width == 180 and first.height == 90 and last.width == 80 and last.height == 60)
    Swag.require(first.pixelColor(90, 45) == Color.fromRgb(38, 55, 70))
    Swag.require(last.pixelColor(40, 30) == Color.fromRgb(129, 172, 142))
}

// Print looks beyond the viewport in a real Word or Writer document.
#test
{
    var word = String.from(#raw """

        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>

        """)
    var writer: String
    for row in 100
    {
        word   += Format.toString("<w:p><w:r><w:t>Word paragraph %</w:t></w:r></w:p>", row + 1)
        writer += Format.toString("<text:p>Writer paragraph %</text:p>", row + 1)
    }

    word += "</w:body></w:document>"
    const Types = #raw """

        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        </Types>

        """
    let bytes = storedZipBytes([{name: "[Content_Types].xml", bytes: cast([..] const u8, Types)},
                                {name: "word/document.xml", bytes: word.toSlice()}])
    let docx = Testing.tempFilePath("scope-print-word-", ".docx")
    defer discard catch File.delete(docx)
    discard expect File.writeAllBytes(docx, bytes.toSlice())
    let odt = odtTestPackage(writer)
    defer discard catch File.delete(odt)

    for fixture, index in [docx.toString(), odt.toString()]
    {
        var host: Testing.HeadlessHost
        let window = framedViewerWindow(ref host, fixture, false, width: 640, height: 480)
        defer host.shutdown()
        Swag.require(window.choices[window.activeChoiceIndex].key == (index == 0 ? "docx" : "odt"))
        requirePrintPreview(ref host)
    }
}

// Print follows the local document the HTML reader is displaying.
#test
{
    let initial = Testing.tempFilePath("scope-print-html-link-", ".html")
    let target  = Testing.tempFilePath("scope-print-html-page-", ".html")
    defer discard catch File.delete(initial)
    defer discard catch File.delete(target)

    let link = unwrap Path.fileName(target)
    discard expect File.writeAllText(initial, Format.toString(#raw "<a href='%' >Read the article</a>", link))
    var article = String.from("<article>")
    for row in 100
    {
        article += Format.toString("<p>Article paragraph %</p>", row + 1)
    }

    article += "</article>"
    discard expect File.writeAllText(target, article)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, initial, false, width: 720, height: 540)
    defer host.shutdown()
    let panel = expect cast(*Viewers.Html.Panel, window.currentView)
    Swag.require(panel.view.findText("Read the article"))
    var bounds: Math.Rectangle
    Swag.require(panel.view.searchMatchRect(ref bounds))
    panel.view.clearSearch()
    host.click(bounds.center())
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(panel.view.sourceFileName(), target))
    requirePrintPreview(ref host)
}

// Ctrl+P paginates the Markdown source independently of the current reading viewport.
#test
{
    let path = Testing.tempFilePath("scope-print-markdown-", ".md")
    defer discard catch File.delete(path)
    var source = String.from("# North Basin survey\n\n")
    for index in 100
    {
        source += Format.toString("## Record %\n\nThe reader keeps **field observations** and context.\n\n", index + 1)
    }

    discard expect File.writeAllText(path, source, .Utf8, includeBom: true)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false, width: 640, height: 480)
    defer host.shutdown()
    Swag.require(window.choices[window.activeChoiceIndex].key == "markdown")
    requirePrintPreview(ref host)
}

// Prints decoded cue times and words beyond the selected cue, and exports only the chosen page.
#test
{
    let path = Testing.tempFilePath("scope-print-captions-", ".srt")
    defer discard catch File.delete(path)
    var source: String
    for index in 96_u64
    {
        source.appendFormat("%\n00:%{02}:%{02},000 --> 00:%{02}:%{02},750\nLine one & notes\nCaptions %\n\n",
                            index + 1,
                            index / 60,
                            index % 60,
                            index / 60,
                            index % 60,
                            index + 1)
    }

    discard expect File.writeAllText(path, source.toString())
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)
    let panel = expect cast(*Viewers.Captions.Panel, window.currentView)
    panel.setCurrentCue(2)
    let transcript = expect panel.printTranscript()
    Swag.require(Utf8.contains(transcript, "00:00:00,000–00:00:00,750"))
    Swag.require(Utf8.contains(transcript, "00:01:35,000–00:01:35,750"))
    Swag.require(Utf8.contains(transcript, "Line one &amp; notes\nCaptions 96"))
    requirePrintPreview(ref host)

    let sourceName = unwrap Path.fileName(path)
    let fileName   = Format.toString("%.pdf", unwrap Path.fileNameWithoutExtension(sourceName))
    let target     = Path.combine(Env.getSpecialDirectory(.Temp), fileName)
    discard catch File.delete(target)
    defer discard catch File.delete(target)
    selectPdfPrintDestination(ref host)
    host.clickModalButtonWhenShown("gui.print.preview", maxFrames: 600)
    host.thenClickModalButton(Dialog.BtnOk)
    host.withModalEdit(Gui.strings().print_Range, "2")
    host.thenAcceptModalFileDialog(target)
    host.shortcut(.P, .Control)
    host.pump()
    Swag.require(host.autoHandled, host.autoFailure)
    let pdf = expect Pdf.Reader.open(target)
    Swag.require(pdf.pageCount() == 1 and panel.currentCue == 2)
    Swag.require((expect File.readAllText(path)) == source)
}

// Reflow the loaded RTF across paper pages, preserving supported formatting in a selected export.
#test
{
    let path = Testing.tempFilePath("scope-print-rtf-", ".rtf")
    defer discard catch File.delete(path)
    var source: Array!{u8}
    source.add(#raw "{\rtf1\ansi{\colortbl;\red28\green129\blue64;}")
    for index in 120_u64
    {
        source.add(Format.toString(#raw "{\b\fs38\cf1 Styled paragraph %.}\par", index + 1))
    }

    let picture = expect File.readAllBytes(scopeTestFixturePath("png/sample.png"))
    source.add(Format.toString(#raw "{\pict\pngblip\picwgoal720\pichgoal720\bin% ", picture.count))
    source.add(picture.toSlice())
    source.add(#raw "}\par}")
    discard expect File.writeAllBytes(path, source.toSlice())

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)
    let panel = expect cast(*Viewers.Rtf.Panel, window.currentView)
    Swag.require(panel.view != null and panel.document.images == 1)
    Swag.require(Utf8.contains(panel.document.html, "<b>") and Utf8.contains(panel.document.html, "color:#1C8140"))
    Swag.require(Utf8.contains(panel.document.html, "Styled paragraph 120"))

    let sourceName = unwrap Path.fileName(path)
    let fileName   = Format.toString("%.pdf", unwrap Path.fileNameWithoutExtension(sourceName))
    let target     = Path.combine(Env.getSpecialDirectory(.Temp), fileName)
    discard catch File.delete(target)
    defer discard catch File.delete(target)
    selectPdfPrintDestination(ref host)
    host.clickModalButtonWhenShown("gui.print.preview", maxFrames: 600)
    host.thenClickModalButton(Dialog.BtnOk)
    host.withModalEdit(Gui.strings().print_Range, "2")
    host.thenAcceptModalFileDialog(target)

    const Replacement = #raw "{\rtf1\ansi Replacement text on one page.}"
    discard expect File.writeAllText(path, Replacement)
    window.printCurrentView()
    host.pump()
    Swag.require(host.autoHandled, host.autoFailure)
    Swag.require((expect File.readAllText(path)) == Replacement)

    var pdf = expect Pdf.Reader.open(target)
    Swag.require(pdf.pageCount() == 1)
    var page         = expect pdf.loadPage(0)
    let image        = expect page.render()
    var hasStyledInk = false
    for y in image.height where not hasStyledInk
    {
        for x in image.width
        {
            let colour = image.pixelColor(x, y)
            if cast(u32, colour.g) > cast(u32, colour.r) + 50 and cast(u32, colour.g) > cast(u32, colour.b) + 32
            {
                hasStyledInk = true
                break
            }
        }
    }

    Swag.require(hasStyledInk)
}
