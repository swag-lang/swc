#global private

using Core, Gui, Gui.Testing, Viewers

// The active sheet's uncached chart needs Inputs. An unrelated large sheet and a broken sheet
// remain unread until a link or a search reaches them.
#test
{
    let parts = [
        {part: "xl/workbook.xml", source: """
            <workbook><bookViews><workbookView activeTab='0'/></bookViews><sheets>
              <sheet name='Home' id='h'/><sheet name='Inputs' id='i'/>
              <sheet name='Large' id='l'/><sheet name='Broken' id='b'/>
            </sheets><definedNames><definedName name='Result'>Large!$A$2</definedName></definedNames></workbook>"""},
        {part: "xl/_rels/workbook.xml.rels", source: """
            <Relationships><Relationship Id='h' Type='local/worksheet' Target='worksheets/home.xml'/>
              <Relationship Id='i' Type='local/worksheet' Target='worksheets/inputs.xml'/>
              <Relationship Id='l' Type='local/worksheet' Target='worksheets/large.xml'/>
              <Relationship Id='b' Type='local/worksheet' Target='worksheets/broken.xml'/></Relationships>"""},
        {part: "xl/worksheets/home.xml", source: """
            <worksheet><sheetData><row r='1'><c r='A1' t='inlineStr'><is><t>Opening</t></is></c></row></sheetData>
              <drawing id='d'/></worksheet>"""},
        {part: "xl/worksheets/inputs.xml", source: """
            <worksheet><sheetData><row r='1'><c r='A1'><v>2</v></c></row>
              <row r='2'><c r='A2'><v>7</v></c></row></sheetData></worksheet>"""},
        {part: "xl/worksheets/broken.xml", source: "<worksheet><sheetData>"},
        {part: "xl/worksheets/_rels/home.xml.rels", source: """
            <Relationships><Relationship Id='d' Type='local/drawing' Target='../drawings/drawing.xml'/></Relationships>"""},
        {part: "xl/drawings/drawing.xml", source: """
            <wsDr><oneCellAnchor><from><col>0</col><row>2</row></from><ext cx='3810000' cy='1905000'/>
              <graphicFrame><graphic><graphicData><chart id='c'/></graphicData></graphic></graphicFrame>
            </oneCellAnchor></wsDr>"""},
        {part: "xl/drawings/_rels/drawing.xml.rels", source: """
            <Relationships><Relationship Id='c' Type='local/chart' Target='../charts/chart.xml'/></Relationships>"""},
        {part: "xl/charts/chart.xml", source: """
            <chartSpace><chart><plotArea><lineChart><ser>
              <val><numRef><f>Inputs!$A$1:$A$2</f></numRef></val>
            </ser></lineChart></plotArea></chart></chartSpace>"""}]
    var entries: Array!{ZipFixtureEntry}
    for ref part in parts
    {
        var entry: ZipFixtureEntry
        entry.name = part.part
        entry.plain.add(part.source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    var large: ZipFixtureEntry
    large.name = "xl/worksheets/large.xml"
    large.plain.add("<worksheet><sheetData><row r='2'><c r='A2' t='inlineStr'><is><t>Deferred result</t></is></c></row>")
    for 20_000
    {
        large.plain.add("<!-- retained whitespace -->")
    }

    large.plain.add("</sheetData></worksheet>")
    large.packed = large.plain
    entries.add(#move large)

    let path = tempFilePath("scope-lazy-worksheets-", ".xlsx")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())

    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, path, true)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    Swag.require(panel.sheet == 0 and panel.grid!.selectedText() == "Opening")
    Swag.require(panel.workbook.loads[0] == .Ready and panel.workbook.loads[1] == .Reference)
    Swag.require(panel.workbook.loads[2] == .Deferred and panel.workbook.loads[3] == .Deferred)
    let values = ref panel.workbook.sheets[0].pictures[0].chart.series[0].values
    Swag.require(values.count == 2 and values[0] == 2 and values[1] == 7)

    // The named range resolves using workbook metadata and selects its cell after publication.
    let target = expect panel.definedCellDestination("Result")
    Swag.require(target.sheet == 2 and target.first.label() == "A2")
    window.sendCommandEvent(Xlsx.WorkbookCommands.Cell, ["--address=Result"])
    host.pump()
    if panel.sheetLoad.started
    {
        completeViewerBackgroundLoad(ref host, ref panel.sheetLoad)
    }

    Swag.require(panel.workbook.loads[2] == .Ready, Format.toString("Sheet state %", panel.workbook.loads[2]))
    Swag.require(panel.sheet == 2, Format.toString("Active sheet %", panel.sheet))
    Swag.require(panel.grid!.selectedText() == "Deferred result", panel.grid.selected.label())
    Swag.require(panel.workbook.loads[3] == .Deferred)

    // Searching loads pending sheets, skips a damaged sheet, and preserves the earlier results.
    window.showSearch()
    window.searchBox.setText("Opening")
    for 64 where window.searchTimer
    {
        host.fireTimer(window.searchTimer)
        if panel.sheetLoad.started
        {
            completeViewerBackgroundLoad(ref host, ref panel.sheetLoad)
        }
    }

    Swag.require(window.searchTimer == null and window.searchMatches.count == 1)
    Swag.require(panel.sheet == 0 and panel.grid.selectedText() == "Opening")
    Swag.require(panel.workbook.loads[1] == .Ready and panel.workbook.loads[3] == .Unavailable)
}
