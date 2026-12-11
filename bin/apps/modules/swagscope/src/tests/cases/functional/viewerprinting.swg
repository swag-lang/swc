#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    Swag.require(workspace.activeDocument().sendComputeCommandStateEvent(ViewerCommands.Print).hidden)

    workspace.openScene([scopeTestDataPath("viewer.pdf"), scopeTestDataPath("viewer.srt")], .SideBySide)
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

    requirePrintPreviewRange(ref host)
}

func requirePrintPreviewRange(host: *Testing.HeadlessHost)
{
    var previewed = false
    host.app.sigFrame += func|host, ref previewed|(app)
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
                    let next  = unwrap dlg.childById("gui.print.preview.next")
                    let count = assume cast(*Label, unwrap dlg.childById("gui.print.preview.count"))
                    Swag.require(next.isEnabled())
                    let before = String.from(count.text())
                    host.clickWnd(next)
                    Swag.require(count.text() != before)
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

// Ctrl+P on a decoded worksheet can preview a band beyond the active viewport.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestDataPath("viewer.monthly-budget.xlsx"), false)
    defer host.shutdown()
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is Viewers.Xlsx.Panel)
    requirePrintPreviewRange(ref host)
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
