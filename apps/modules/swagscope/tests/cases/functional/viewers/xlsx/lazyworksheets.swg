#global private

using Core, Gui, Gui.Testing, Viewers

// Render linked values from a sparse projection of Inputs. The charts and validation lists
// of the two owners keep their own values while Inputs waits for a full open.
#test
{
    let parts = [
        {part: "xl/workbook.xml",                     source: """

            <workbook><bookViews><workbookView activeTab='0'/></bookViews><sheets>
            <sheet name='Home' id='h'/><sheet name='Inputs' id='i'/>
            <sheet name='Large' id='l'/><sheet name='Broken' id='b'/><sheet name='Report' id='r'/>
            </sheets><definedNames><definedName name='Result'>Large!$A$2</definedName></definedNames></workbook>
            """},
        {part: "xl/_rels/workbook.xml.rels",          source: """

            <Relationships><Relationship Id='h' Type='local/worksheet' Target='worksheets/home.xml'/>
            <Relationship Id='i' Type='local/worksheet' Target='worksheets/inputs.xml'/>
            <Relationship Id='l' Type='local/worksheet' Target='worksheets/large.xml'/>
            <Relationship Id='b' Type='local/worksheet' Target='worksheets/broken.xml'/>
            <Relationship Id='r' Type='local/worksheet' Target='worksheets/report.xml'/></Relationships>
            """},
        {part: "xl/worksheets/home.xml",              source: """

            <worksheet><sheetData><row r='1'><c r='A1' t='inlineStr'><is><t>Opening</t></is></c></row></sheetData>
            <dataValidations>
            <dataValidation type='list' sqref='B1'><formula1>Inputs!$B$1:$B$3</formula1></dataValidation>
            <dataValidation type='list' sqref='C1'><formula1>Inputs!$A$1:$A$1048576</formula1></dataValidation>
            </dataValidations>
            <drawing id='d'/></worksheet>
            """},
        {part: "xl/worksheets/report.xml",            source: """

            <worksheet><sheetData/><dataValidations>
            <dataValidation type='list' sqref='B1'><formula1>ReportChoices[Title]</formula1></dataValidation>
            </dataValidations></worksheet>
            """},
        {part: "xl/worksheets/broken.xml",            source: "<worksheet><sheetData>"},
        {part: "xl/worksheets/_rels/inputs.xml.rels", source: """

            <Relationships><Relationship Id='t' Type='local/table' Target='../tables/table1.xml'/></Relationships>
            """},
        {part: "xl/tables/table1.xml",                source: """

            <table name='ReportChoices' ref='B4900:B4902'><tableColumns>
            <tableColumn id='1' name='Title'/></tableColumns></table>
            """},
        {part: "xl/worksheets/_rels/home.xml.rels",   source: """

            <Relationships><Relationship Id='d' Type='local/drawing' Target='../drawings/drawing.xml'/></Relationships>
            """},
        {part: "xl/drawings/drawing.xml",             source: """

            <wsDr><oneCellAnchor><from><col>0</col><row>2</row></from><ext cx='3810000' cy='1905000'/>
            <graphicFrame><graphic><graphicData><chart id='c'/></graphicData></graphic></graphicFrame>
            </oneCellAnchor></wsDr>
            """},
        {part: "xl/drawings/_rels/drawing.xml.rels",  source: """

            <Relationships><Relationship Id='c' Type='local/chart' Target='../charts/chart.xml'/></Relationships>
            """},
        {part: "xl/charts/chart.xml",                 source: """

            <chartSpace><chart><plotArea><lineChart><ser>
            <tx><strRef><f>Inputs!$D$1</f></strRef></tx>
            <cat><strRef><f>Inputs!$C$1:$C$2</f></strRef></cat>
            <val><numRef><f>Inputs!$A$1:$A$2</f></numRef></val>
            </ser><ser><val><numRef><f>Broken!$A$1:$A$2</f><numCache><ptCount val='2'/>
            <pt idx='0'><v>31</v></pt><pt idx='1'><v>43</v></pt>
            </numCache></numRef></val></ser></lineChart></plotArea></chart></chartSpace>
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

    var inputs: ZipFixtureEntry
    inputs.name = "xl/worksheets/inputs.xml"
    inputs.plain.add("""

        <worksheet><sheetData>
        <row r='1'><c r='A1'><v>2</v></c><c r='B1' t='inlineStr'><is><t>Draft</t></is></c>
        <c r='C1' t='inlineStr'><is><t>January</t></is></c><c r='D1' t='inlineStr'><is><t>Linked total</t></is></c></row>
        <row r='2'><c r='A2'><v>7</v></c><c r='B2' t='inlineStr'><is><t>Covered</t></is></c>
        <c r='C2' t='inlineStr'><is><t>February</t></is></c></row>
        <row r='3'><c r='B3' t='inlineStr'><is><t>Final</t></is></c></row>

        """)
    for row in 4 until 4_900
    {
        inputs.plain.add(Format.toString("<row r='%'><c t='inlineStr'><is><t>Unrequested input</t></is></c></row>", row))
    }

    inputs.plain.add("""

        <row r='4900'><c r='B4900' t='inlineStr'><is><t>Title</t></is></c></row>
        <row r='4901'><c r='B4901' t='inlineStr'><is><t>North</t></is></c></row>
        <row r='4902'><c r='B4902' t='inlineStr'><is><t>South</t></is></c></row>
        </sheetData><mergeCells><mergeCell ref='B1:B2'/></mergeCells><tableParts><tablePart id='t'/></tableParts></worksheet>

        """)
    inputs.packed = inputs.plain
    entries.add(#move inputs)

    var large: ZipFixtureEntry
    large.name = "xl/worksheets/large.xml"
    large.plain.add("<worksheet><sheetData><row r='2'><c r='A2' t='inlineStr'><is><t>Deferred result</t></is></c></row>")
    for _ in 20_000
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
    Swag.require(panel.workbook.loads[0] == .Ready and panel.workbook.loads[1] == .Deferred)
    Swag.require(panel.workbook.sheets[1].rows.isEmpty())
    Swag.require(panel.workbook.loads[2] == .Deferred and panel.workbook.loads[3] == .Deferred)
    let chart  = ref panel.workbook.sheets[0].pictures[0].chart
    let values = ref chart.series[0].values
    Swag.require(values.count == 2 and values[0] == 2 and values[1] == 7)
    let cached = ref chart.series[1].values
    Swag.require(cached.count == 2 and cached[0] == 31 and cached[1] == 43)
    let mainChoices = unwrap panel.workbook.sheets[0].validationAt({0, 1})
    Swag.require(mainChoices.savedRange and
                 mainChoices.savedValues.count == 2 and
                 mainChoices.savedValues[0] == "Draft" and
                 mainChoices.savedValues[1] == "Final")
    let tooLarge = unwrap panel.workbook.sheets[0].validationAt({0, 2})
    Swag.require(not tooLarge.savedRange and tooLarge.vector.sheet == Swag.U64.Max)

    panel.showSheet(4)
    completeViewerBackgroundLoad(ref host, ref panel.sheetLoad)
    Swag.require(panel.sheet == 4 and
                 panel.workbook.loads[1] == .Deferred and
                 panel.workbook.sheets[1].rows.isEmpty())
    let reportChoices = unwrap panel.workbook.sheets[4].validationAt({0, 1})
    Swag.require(reportChoices.savedRange and
                 reportChoices.savedValues.count == 2 and
                 reportChoices.savedValues[0] == "North" and
                 reportChoices.savedValues[1] == "South")
    panel.showSheet(0)
    Swag.require(panel.sheet == 0 and
                 mainChoices.savedValues[0] == "Draft" and
                 mainChoices.savedValues[1] == "Final")
    Swag.require(chart.series[0].name == "Linked total" and
                 chart.categories.count == 2 and
                 chart.categories[0] == "January" and
                 chart.categories[1] == "February")

    // The named range resolves using workbook metadata and selects its cell after publication.
    let target = expect panel.definedCellDestination("Result")
    Swag.require(target.sheet == 2 and target.first.label() == "A2")
    window.sendCommandEvent(Xlsx.WorkbookCommands.Cell, ["address: Result"])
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
    Threading.waitUntil("the workbook search to end", func|host = ref host, window, panel|()->bool
    {
        if not window.searchTimer
        {
            return true
        }

        host.fireTimer(window.searchTimer)
        if panel.sheetLoad.started
        {
            completeViewerBackgroundLoad(host, ref panel.sheetLoad)
        }

        return not window.searchTimer
    })

    Swag.require(window.searchTimer == null and window.searchMatches.count == 1)
    Swag.require(panel.sheet == 0 and panel.grid.selectedText() == "Opening")
    Swag.require(panel.workbook.loads[1] == .Ready and panel.workbook.loads[3] == .Unavailable)
    let input = ref panel.workbook.sheets[1]
    Swag.require(input.rowCount == 4_902 and input.cellAt({4_000, 0})!.text == "Unrequested input")
}
