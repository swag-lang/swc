#global private

using Core, Gui, Gui.Testing, Viewers

// Workbook view state and hidden sheets stay separate from readable sheet content.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/navigation.xlsx"))
    Swag.require(workbook.sheets.count == 3 and workbook.activeSheet == 2 and workbook.hiddenSheets == 1)
    Swag.require(workbook.cells == 6 and workbook.sheets[1].hidden)
    Swag.require(workbook.sheets[2].name == "Notes & plans" and workbook.sheets[2].cells == 2)
    Swag.require(not Utf8.contains(workbook.sheets[0].readingHtml(), "Intermediate result"))
}

// Arrows, keyboard and outline switch only visible sheets; ordinary page keys still scroll.
#test
{
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("xlsx/navigation.xlsx"), false)
    let view   = assume cast(*Xlsx.Panel, window.currentView)

    // The reading line names the two visible sheets; the details no longer repeat the one in view.
    Swag.require(view.sheet == 2 and view.visible.count == 2 and view.sheetStrip.active == 2)
    Swag.require(view.sheetStrip.sheets.count == 2 and view.sheetStrip.names[1].text() == "Notes & plans")
    Swag.require(view.gridHost!.children.count == 1 and not Utf8.contains(window.readingLine.details.text(), "Notes & plans"))
    Swag.require(not view.nextButton.isEnabled() and view.previousButton.isEnabled())
    var page = KeyEvent{kind: .Pressed, key: .PageUp}
    Swag.require(not view.hookOnChildEvent!(unwrap view.grid, ref page) and view.sheet == 2)
    page.modifiers = .Control
    Swag.require(view.hookOnChildEvent(view.grid, ref page) and view.sheet == 0)
    view.turn(-1)
    view.showSheet(999)
    view.showSheet(1)
    Swag.require(view.sheet == 0 and not view.previousButton.isEnabled())
    view.outline.list.selectLine(1)
    Swag.require(view.sheet == 2)
    view.setShowHidden(true)
    Swag.require(view.visible.count == 3 and view.sheet == 2)
    view.turn(-1)
    Swag.require(view.sheet == 1 and view.sheetStrip.active == 1 and view.sheetStrip.sheets.count == 3)
    Swag.require(view.outline.rowTitles[1] == "Calculations (hidden)" and view.sheetStrip.names[1].text() == "Calculations (hidden)")
    view.setShowHidden(false)
    Swag.require(view.sheet == 0 and view.visible.count == 2)
}

// A workbook with no visible sheet waits for an explicit reveal, including veryHidden sheets.
#test
{
    let path = formattedWorkbookVariant("xl/workbook.xml", " sheetId=", " state=\"veryHidden\" sheetId=")
    defer discard catch File.delete(path)
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, path, true)
    let view   = assume cast(*Xlsx.Panel, window.currentView)
    Swag.require(not window.viewerBar.isLocallyVisible() and window.documentPanel.margin.w == 0)
    Swag.require(view.grid == null and view.visible.isEmpty() and view.status.text() == Xlsx.texts().ui_AllHidden)
    Swag.require(not view.previousButton.isEnabled() and not view.nextButton.isEnabled())
    view.setShowHidden(true)
    Swag.require(view.grid != null and view.sheet == 0 and view.visible.count == 2)
    Swag.require(window.viewerBar.isLocallyVisible() and view.gridHost!.margin.w == view.themeMetrics().floating_Inset)
    view.setShowHidden(false)
    Swag.require(view.grid == null and view.sheet == Swag.U64.Max)
}

// Sheet labels and translated details fit the minimum reading window in every shipped language.
#test
{
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("xlsx/navigation.xlsx"), true, 560, 400)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    let view = assume cast(*Xlsx.Panel, window.currentView)
    view.setShowHidden(true)
    view.showSheet(1)
    for language in Gui.languages()
    {
        expect host.app.setLanguage(language.tag)
        window.applyLayout()
        Swag.require(view.sheet == 1 and
                     view.sheetStrip.active == 1 and
                     view.sheetStrip.names[1].isLocallyVisible())
        Swag.require(not Utf8.startsWith(Xlsx.texts().ui_Cells, "="))
        Swag.require(view.previousButton.toolTip == Xlsx.texts().ui_Previous)
        Testing.assertContentFits(view)
    }
}

// The reading line names the sheets the reader can visit, the one in view in the label ink and the
// others faint; a click on a name shows that sheet. Without room for every name, the first ones
// stay, the sheet in view always among them, and `+N` holds the others.
#test
{
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("xlsx/navigation.xlsx"), false)
    let view   = assume cast(*Xlsx.Panel, window.currentView)
    let strip  = view.sheetStrip
    let colors = view.themeColors()
    Swag.require(strip.isLocallyVisible() and
                 strip.parent == window.currentInfo and
                 not strip.more.isLocallyVisible())
    Swag.require(strip.names[0].surfaceRect().right() <= strip.names[1].surfaceRect().x)
    Swag.require(strip.names[1].themeColors().btnIcon_Text == colors.label_Text)
    Swag.require(strip.names[0].themeColors().btnIcon_Text == colors.label_TextFaint)

    host.clickWnd(strip.names[0])
    Swag.require(view.sheet == 0 and strip.active == 0)
    Swag.require(strip.names[0].themeColors().btnIcon_Text == colors.label_Text)

    window.sendCommandEvent(Xlsx.WorkbookCommands.Sheet, ["sheet:", "2"])
    Swag.require(view.sheet == 0)
    view.setShowHidden(true)
    window.sendCommandEvent(Xlsx.WorkbookCommands.Sheet, ["sheet:", "2"])
    Swag.require(view.sheet == 1 and strip.active == 1)
    window.sendCommandEvent(Xlsx.WorkbookCommands.Sheet, ["sheet: 3"])
    Swag.require(view.sheet == 2 and strip.active == 2)
    strip.resize(strip.names[0].position.width + strip.names[2].position.width, strip.position.height)
    let others = strip.overflowSheets()
    Swag.require(strip.more.isLocallyVisible() and strip.names[2].isLocallyVisible())
    Swag.require(others.count and not others.contains(2_u64))
    Swag.require(strip.more.text() == Format.toString(appStrings().ui_MoreSheets, others.count))
    Swag.require(strip.more.surfaceRect().right() <= strip.surfaceRect().right() + 1)
    var chosen: bool
    host.app.sigFrame += func|host = ref host, others = others.toSlice(), strip, ref chosen|(_)
    {
        if let sheet = host.capturedOptionSheet() where not chosen
        {
            chosen = true
            Swag.require(sheet.page.rows.count == others.count)
            for ref row, index in sheet.page.rows
            {
                let name = Slice.findLinear(strip.sheets.toSlice(), others[index])
                Swag.require(row.kind == .Choice and row.label == strip.names[name].text())
            }

            Swag.require(sheet.activateRow(sheet.page.rows[0].label.text))
        }
    }
    window.sendCommandEvent(Xlsx.WorkbookCommands.MoreSheets)
    host.app.sigFrame.clear()
    host.pumpPostedEvents()
    Swag.require(chosen and view.sheet == others[0] and strip.active == others[0])
}

// The overflow control can reach the last sheet even when the list is taller than the window.
#test
{
    var extra: String
    for index in 48
    {
        extra += Format.toString("<sheet name='Review %' sheetId='%' r:id='one'/>", index + 1, index + 3)
    }

    extra += "</sheets>"
    let path = formattedWorkbookVariant("xl/workbook.xml", "</sheets>", extra)
    defer discard catch File.delete(path)
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, path, false, width: ViewerWindow.MinWidth, height: 420)
    let view   = assume cast(*Xlsx.Panel, window.currentView)
    let strip  = view.sheetStrip
    Swag.require(strip.more.isVisible() and strip.overflowSheets().count > 30)

    var checked: bool
    host.app.sigFrame += func|host = ref host, ref checked|(_)
    {
        if let sheet = host.capturedOptionSheet() where not checked
        {
            checked = true
            host.finishAnimations()
            let area   = host.surfaceWnd.surfaceRect()
            let rect   = sheet.surfaceRect()
            let shadow = sheet.themeMetrics().menuPopup_ShadowSize
            Swag.require(rect.y >= area.y - shadow and rect.bottom() <= area.bottom() + shadow,
                         Format.toString("Sheet % lies outside the window %", rect, area))
            host.keyPress(.End)
            host.keyPress(.Return)
        }
    }

    host.clickWnd(strip.more)
    host.app.sigFrame.clear()
    Swag.require(checked and view.sheet == 49 and strip.active == 49)
}

// A colon and a cell address in the lens select that cell of the sheet in view, from the reading
// text too, and an address that is not one offers nothing.
#test
{
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("xlsx/monthly-budget.xlsx"), true)
    let view   = assume cast(*Xlsx.Panel, window.currentView)
    view.setTextMode(true)

    window.lens.open(":c5")
    host.finishAnimations()
    let section = unwrap window.lens.results.sections[0]
    Swag.require(section.entries[0].title == Format.toString(Xlsx.texts().ui_GoToCell, "C5"))
    let arguments = CommandLine.argumentViews(section.entries[0].arguments.toSlice())
    window.sendCommandEvent(section.entries[0].commandId(), arguments.toSlice())
    window.lens.close()
    host.finishAnimations()
    let grid = unwrap view.grid
    Swag.require(not view.textMode and grid.hasSelection and grid.selected.row == 4 and grid.selected.column == 2)

    // An OpenDocument spreadsheet is read by the same workbook panel and answers alike.
    var odsHost: HeadlessHost
    let odsWindow = openFramedViewerWindow(ref odsHost, scopeTestFixturePath("ods/sample.ods"), true)
    odsWindow.lens.open(":a1")
    odsHost.finishAnimations()
    Swag.require((unwrap odsWindow.lens.results.sections[0]).entries[0].title == Format.toString(Xlsx.texts().ui_GoToCell, "A1"))
    odsWindow.lens.close()
    odsHost.finishAnimations()

    window.lens.open(":5c")
    host.finishAnimations()
    Swag.require(window.lens.results.sections.isEmpty())
    window.lens.close()
    host.finishAnimations()
}

// Stored cell links follow another sheet's address via both the keyboard and the mouse.
#test
{
    let parts = [
        {part: "xl/workbook.xml",                   source: "<workbook><sheets><sheet name='Home' id='h'/><sheet name='Reference Sheet' id='r'/></sheets></workbook>"},
        {part: "xl/_rels/workbook.xml.rels",        source: """

            <Relationships>
            <Relationship Id='h' Type='local/worksheet' Target='worksheets/home.xml'/>
            <Relationship Id='r' Type='local/worksheet' Target='worksheets/reference.xml'/>
            </Relationships>
            """},
        {part: "xl/worksheets/home.xml",            source: """

            <worksheet><sheetData>
            <row r='1'><c r='A1' t='inlineStr'><is><t>Reference</t></is></c></row>
            <row r='2'><c r='A2' t='inlineStr'><is><t>Website</t></is></c></row>
            </sheetData><hyperlinks>
            <hyperlink ref='$A$1:$B$1' location="'Reference Sheet'!$C$5"/>
            <hyperlink ref='A2' id='site'/>
            <hyperlink ref='A3' id='file'/>
            </hyperlinks></worksheet>
            """},
        {part: "xl/worksheets/reference.xml",       source: """

            <worksheet><cols><col min='16383' max='16384' width='12' style='2'/></cols><sheetData>
            <row r='5'><c r='C5' t='inlineStr'><is><t>Stored destination</t></is></c>
            <c r='XFC5' t='inlineStr'><is><t>Last pair</t></is></c></row>
            <row r='6'><c r='XFD6' t='inlineStr'><is><t>Last column</t></is></c></row>
            </sheetData><mergeCells><mergeCell ref='XFC5:XFD5'/></mergeCells></worksheet>
            """},
        {part: "xl/worksheets/_rels/home.xml.rels", source: """

            <Relationships>
            <Relationship Id='site' Type='local/hyperlink' Target='https://example.invalid/help' TargetMode='External'/>
            <Relationship Id='file' Type='local/hyperlink' Target='file:///tmp/other.xlsx' TargetMode='External'/>
            </Relationships>
            """}]
    var entries: Array!{ZipFixtureEntry}
    for ref part in parts
    {
        var entry: ZipFixtureEntry
        entry.name = part.part
        entry.plain.add(part.source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = tempFilePath("scope-worksheet-links-", ".xlsx")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())

    let workbook = expect Xlsx.Workbook.load(path)
    let sheet    = ref workbook.sheets[0]
    Swag.require(sheet.hyperlinks.count == 2 and sheet.hyperlinkAt({0, 1})!.target == "'Reference Sheet'!$C$5")
    Swag.require(sheet.hyperlinkAt({1, 0})!.external and not sheet.hyperlinkAt({2, 0}))
    let wide = ref workbook.sheets[1]
    let last = expect Xlsx.Address.parse("XFD6")
    Swag.require(wide.columns.count == Xlsx.WorksheetColumnCount and wide.styleAt(last) == 2)
    Swag.require(wide.cellAt(last)!.text == "Last column" and wide.merges[0].last.column == last.column)
    let invalid = catch Xlsx.Address.parse("XFE1") orelse Xlsx.Address{Swag.U32.Max, 0}
    Swag.require(invalid.row == Swag.U32.Max)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, width: 640, height: 420)
    let view   = assume cast(*Xlsx.Panel, window.currentView)
    let first  = unwrap view.grid
    first.setFocus()
    host.keyPress(.Return, .Control)
    Swag.require(view.sheet == 1 and
                 view.grid.selected.label() == "C5" and
                 view.grid.selectedText() == "Stored destination")

    view.showSheet(0)
    let returned = view.grid
    var cell     = returned.localToSurface(returned.cellRect({0, 0}, {0, 0}).center())
    host.surface.surfaceToScreen(ref cell)
    host.click(cell, .Left, .Control)
    Swag.require(view.sheet == 1 and view.grid.selected.label() == "C5")
}

// A long ODS tab used to overlap Next File and put the overflow button in the adjacent cell.
#test
{
    var host: HeadlessHost
    let workspace = testWorkspace(ref host, width: 640, height: 520)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("ods/sample.ods"), scopeTestFixturePath("txt/comprehensive.txt")], .SideBySide)
    openViews(ref host, workspace)
    let window = unwrap workspace.scene()!.views[0].document
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let strip  = panel.sheetStrip
    for layout in [SceneLayout.SideBySide, .Grid2]
    {
        workspace.setLayout(layout)
        host.finishAnimations()
        Swag.require(strip.more.isVisible())
        for child in strip.children where child.isLocallyVisible()
        {
            let rect = child.surfaceRect()
            let point = rect.center()
            Swag.require(strip.surfaceRect().contains(rect))
            Swag.require(host.surfaceWnd.windowAt(point.x, point.y) == child)
        }

        let others = strip.overflowSheets()
        Swag.require(not others.isEmpty())
        let first = Slice.findLinear(strip.sheets.toSlice(), others[0])
        host.activateOptionRowWhenShown(strip.names[first].text())
        host.clickWnd(strip.more)
        host.pumpPostedEvents()
        Swag.require(host.autoHandled and panel.sheet == others[0])
    }

    host.surfaceWnd.resize(1440, 900)
    host.surfaceWnd.applyLayout()
    host.finishAnimations()
    Swag.require(not strip.more.isLocallyVisible() and strip.overflowSheets().isEmpty())
}

// A reload and a resume bring back the worksheet in view, not the one the file was saved on.
#test
{
    for fixture in ["xlsx/navigation.xlsx", "ods/navigation.ods"]
    {
        let fileName = scopeTestFixturePath(fixture)
        var saved:  String
        var chosen: u64
        scope
        {
            var host: HeadlessHost
            let window = openFramedViewerWindow(ref host, fileName, true)
            var view   = assume cast(*Xlsx.Panel, window.currentView)
            view.turn(view.sheet == view.visible[0] ? 1 : -1)
            chosen = view.sheet
            Swag.require(chosen != view.workbook.activeSheet, fixture)

            window.reloadCurrentFile()
            completeQueuedViewerFile(ref host, window)
            view = assume cast(*Xlsx.Panel, window.currentView)
            Swag.require(not window.readingState.restoring and view.sheet == chosen, fixture)

            window.captureResume()
            saved = saveViewerState(window)
        }

        var host: HeadlessHost
        host.setup(960, 640)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        loadViewerState(window, saved.toSlice())
        window.resumeFile(fileName)
        completeQueuedViewerFile(ref host, window)
        let view = assume cast(*Xlsx.Panel, window.currentView)
        Swag.require(view.sheet == chosen, fixture)
    }
}
