#global private

using Core, Gui, Gui.Testing, Viewers

#test
{
    let cache      = "<pivotCacheDefinition><cacheFields><cacheField name='Project'/><cacheField name='Region'/><cacheField name='Status'/></cacheFields></pivotCacheDefinition>"
    let fields     = Xlsx.readPivotFields(cache)
    let definition = "<pivotTableDefinition name='Project Summary'><location ref='A1:O31'/><rowFields><field x='1'/><field x='2'/><field x='99'/></rowFields><dataFields><dataField name='Count of Project'/></dataFields><extLst><ext><x14:pivotTableDefinition hideValuesRow='1'/></ext></extLst></pivotTableDefinition>"
    let pivot      = expect Xlsx.readSavedPivot(definition, fields.toSlice())
    Swag.require(pivot.name == "Project Summary")
    Swag.require(pivot.range.first.label() == "A1" and pivot.range.last.label() == "O31")
    Swag.require(pivot.rows.count == 2 and pivot.rows[0] == "Region" and pivot.rows[1] == "Status")
    Swag.require(pivot.values.count == 1 and pivot.values[0] == "Count of Project")

    var error: Swag.Error
    discard catch Xlsx.readSavedPivot("<pivotTableDefinition name='Missing range'/>", fields.toSlice()) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

struct PivotFixturePart
{
    part:   string
    source: string
}

func writePivotFixture(parts: [..] const PivotFixturePart)->String
{
    var entries: Array!{ZipFixtureEntry}
    for member in parts
    {
        var entry: ZipFixtureEntry
        entry.name = member.part
        entry.plain.add(member.source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = Gui.Testing.tempFilePath("scope-pivot-groups-", ".xlsx")
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    return path
}

// A cross-tabulated pivot keeps the saved column headings and narrows to a whole row group.
#test
{
    let parts: [7] PivotFixturePart = [
        {part: "xl/workbook.xml",                      source: "<workbook><sheets><sheet name='Analysis' id='s'/></sheets><pivotCaches><pivotCache cacheId='1'/></pivotCaches></workbook>"},
        {part: "xl/_rels/workbook.xml.rels",           source: "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/summary.xml'/></Relationships>"},
        {part: "xl/worksheets/summary.xml",            source: """

            <worksheet><sheetData>
            <row r='1'><c r='A1' t='inlineStr'><is><t>Count</t></is></c><c r='B1' t='inlineStr'><is><t>Quarter</t></is></c></row>
            <row r='2'><c r='A2' t='inlineStr'><is><t>Row Labels</t></is></c><c r='B2' t='inlineStr'><is><t>Q1</t></is></c><c r='C2' t='inlineStr'><is><t>Q2</t></is></c><c r='D2' t='inlineStr'><is><t>Total</t></is></c></row>
            <row r='3'><c r='A3' t='inlineStr'><is><t>North</t></is></c><c r='B3'><v>2</v></c><c r='D3'><v>2</v></c><c r='E3'><v>100</v></c></row>
            <row r='4'><c r='A4' t='inlineStr'><is><t>South</t></is></c></row>
            <row r='5'><c r='A5' t='inlineStr'><is><t>Complete</t></is></c><c r='B5'><v>3</v></c><c r='C5'><v>7</v></c><c r='D5'><v>10</v></c></row>
            <row r='6'><c r='A6' t='inlineStr'><is><t>South Total</t></is></c><c r='B6'><v>3</v></c><c r='C6'><v>7</v></c><c r='D6'><v>10</v></c></row>
            <row r='7'><c r='A7' t='inlineStr'><is><t>Grand Total</t></is></c><c r='B7'><v>5</v></c><c r='C7'><v>7</v></c><c r='D7'><v>12</v></c><c r='E7'><v>200</v></c></row>
            </sheetData></worksheet>
            """},
        {part: "xl/worksheets/_rels/summary.xml.rels", source: "<Relationships><Relationship Id='p' Type='local/pivotTable' Target='../pivotTables/pivot.xml'/></Relationships>"},
        {part: "xl/pivotTables/pivot.xml",             source: """

            <pivotTableDefinition name='Summary'>
            <location ref='A1:D7' firstDataRow='2' firstDataCol='1'/>
            <rowFields><field x='0'/><field x='1'/></rowFields>
            <rowItems><i><x/></i><i><x v='1'/></i><i r='1'><x/></i><i t='default'><x v='1'/></i><i t='grand'><x/></i></rowItems>
            <colFields><field x='3'/></colFields><colItems><i/><i/><i t='grand'/></colItems>
            <dataFields><dataField name='Count' fld='2' subtotal='count'/></dataFields>
            </pivotTableDefinition>
            """},
        {part: "xl/pivotTables/_rels/pivot.xml.rels",  source: "<Relationships><Relationship Id='c' Type='local/pivotCacheDefinition' Target='../pivotCache/cache.xml'/></Relationships>"},
        {part: "xl/pivotCache/cache.xml",              source: "<pivotCacheDefinition><cacheFields><cacheField name='Region'/><cacheField name='Status'/><cacheField name='Project'/><cacheField name='Quarter'/></cacheFields></pivotCacheDefinition>"}]

    let path = writePivotFixture(parts)
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let sheet  = ref panel.workbook.sheets[0]
    let pivot  = ref sheet.pivots[0]
    Swag.require(pivot.groups.count == 2 and pivot.groupLabel(sheet, 1) == "South")
    Swag.require(sheet.cellAt({6, 1})!.number == 5)
    host.keyPress(.Space, .Control)
    Swag.require(window.lens.isOpen())
    window.lens.setQuery(">Filter Region to South")
    host.finishAnimations()
    Swag.require(window.lens.results.sections.count == 1)
    host.keyPress(.Return)
    host.finishAnimations()
    host.pumpPostedEvents()
    Swag.require(not window.lens.isOpen() and pivot.selected == 1)
    window.sendCommandEvent(Xlsx.WorkbookCommands.PivotGroup, ["sheet:", "1", "pivot: 1", "value: 0"])
    Swag.require(pivot.selected == 0)
    window.sendCommandEvent(Xlsx.WorkbookCommands.PivotGroup, ["sheet: 1", "pivot:", "1", "value:", "1"])
    Swag.require(pivot.selected == 1)
    Swag.require(sheet.cellAt({2, 0})!.text == "South" and sheet.cellAt({3, 0})!.text == "Complete")
    Swag.require(sheet.cellAt({4, 0})!.text == "South Total" and sheet.cellAt({5, 0})!.text == "Grand Total")
    Swag.require(sheet.cellAt({5, 1})!.number == 3 and
                 sheet.cellAt({5, 2})!.number == 7 and
                 not sheet.cellAt({6, 1}))
    Swag.require(sheet.cellAt({2, 4})!.number == 100 and sheet.cellAt({6, 4})!.number == 200)
    Swag.require(sheet.cellAt({1, 1})!.text == "Q1" and sheet.cellAt({1, 2})!.text == "Q2")
    Swag.require(pivot.groupLabel(sheet, 0) == "North")

    let grid   = unwrap panel.grid
    let button = grid.filterButtonRect({1, 0})
    Swag.require(button.width > 0 and
                 not grid.filterButtonRect({0, 0}).width and
                 not grid.filterButtonRect({1, 1}).width)
    Swag.require(pivot.columns.field == "Quarter" and grid.filterButtonRect({0, 1}).width > 0)
    var choseGroup = false
    host.app.sigFrame += func|host = ref host, choseGroup = ref choseGroup|(_)
    {
        if deref choseGroup
        {
            return
        }

        if let options = host.capturedOptionSheet()
        {
            deref choseGroup = true
            Swag.require(options.page.rows.count == 4 and
                         options.page.rows[3].kind == .Choice and
                         options.page.rows[3].label == "South" and options.page.rows[3].checked)
            host.keyPress(.Home)
            host.keyPress(.Down)
            host.keyPress(.Return)
        }
    }

    host.click(grid.localToSurface(button.center()))
    host.app.sigFrame.clear()
    host.pumpPostedEvents()
    Swag.require(choseGroup and pivot.selected == 0)
    Swag.require(sheet.cellAt({2, 0})!.text == "North" and sheet.cellAt({3, 1})!.number == 2)
    Swag.require(not sheet.cellAt({3, 2})!.text.count)
    panel.setPivotGroup(0, 0, Swag.U32.Max)
    Swag.require(sheet.cellAt({2, 0})!.text == "North" and sheet.cellAt({3, 0})!.text == "South")
    Swag.require(sheet.cellAt({6, 0})!.text == "Grand Total" and sheet.cellAt({6, 1})!.number == 5)
    host.activateOptionRowWhenShown("Q2")
    host.click(grid.localToSurface(grid.filterButtonRect({0, 1}).center()))
    host.pumpPostedEvents()
    Swag.require(host.autoHandled and pivot.columns.selected == 2, host.autoFailure)
    Swag.require(sheet.cellAt({2, 0})!.text == "South" and sheet.cellAt({3, 0})!.text == "Complete")
    Swag.require(sheet.cellAt({5, 0})!.text == "Grand Total" and sheet.cellAt({5, 3})!.text == "7")
    Swag.require(not sheet.cellAt({5, 1})!.text.count and sheet.cellAt({5, 2})!.text == "7")
    Swag.require(sheet.cellAt({1, 1})!.text == "Q1" and sheet.cellAt({1, 2})!.text == "Q2")
    panel.setPivotGroup(0, 0, 0)
    Swag.require(sheet.cellAt({2, 0})!.text == "Grand Total" and not sheet.cellAt({2, 3})!.text.count)
    panel.setPivotGroup(0, 0, Swag.U32.Max)
    panel.setPivotColumn(0, 0, Swag.U32.Max)
    Swag.require(sheet.cellAt({2, 0})!.text == "North" and sheet.cellAt({6, 3})!.text == "12")
}

// A nested filter reads the saved record cache once and updates the projected subtotals.
#test
{
    let parts: [9] PivotFixturePart = [
        {part: "xl/workbook.xml",                      source: "<workbook><sheets><sheet name='Analysis' id='s'/></sheets><pivotCaches><pivotCache cacheId='1'/></pivotCaches></workbook>"},
        {part: "xl/_rels/workbook.xml.rels",           source: "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/summary.xml'/></Relationships>"},
        {part: "xl/worksheets/summary.xml",            source: """

            <worksheet><sheetData>
            <row r='1'><c r='A1' t='inlineStr'><is><t>Row Labels</t></is></c><c r='B1' t='inlineStr'><is><t>Count</t></is></c><c r='C1' t='inlineStr'><is><t>Effort</t></is></c></row>
            <row r='2'><c r='A2' t='inlineStr'><is><t>North</t></is></c><c r='B2'><v>2</v></c><c r='C2'><v>7</v></c></row>
            <row r='3'><c r='A3' t='inlineStr'><is><t>South</t></is></c></row>
            <row r='4'><c r='A4' t='inlineStr'><is><t>Closed</t></is></c><c r='B4'><v>2</v></c><c r='C4'><v>7</v></c></row>
            <row r='5'><c r='A5' t='inlineStr'><is><t>Open</t></is></c><c r='C5'><v>1</v></c></row>
            <row r='6'><c r='A6' t='inlineStr'><is><t>South Total</t></is></c><c r='B6'><v>2</v></c><c r='C6'><v>8</v></c></row>
            <row r='7'><c r='A7' t='inlineStr'><is><t>Grand Total</t></is></c><c r='B7'><v>4</v></c><c r='C7'><v>15</v></c></row>
            </sheetData></worksheet>
            """},
        {part: "xl/worksheets/_rels/summary.xml.rels", source: "<Relationships><Relationship Id='p' Type='local/pivotTable' Target='../pivotTables/pivot.xml'/></Relationships>"},
        {part: "xl/pivotTables/pivot.xml",             source: """

            <pivotTableDefinition name='Summary'>
            <location ref='A1:C7' firstDataRow='1' firstDataCol='1'/>
            <pivotFields>
            <pivotField><items><item x='1'/><item x='0'/></items></pivotField>
            <pivotField><items><item x='1'/><item x='0'/></items></pivotField>
            <pivotField/><pivotField/>
            </pivotFields>
            <rowFields><field x='0'/><field x='1'/></rowFields>
            <rowItems><i><x/></i><i><x v='1'/></i><i r='1'><x/></i><i r='1'><x v='1'/></i><i t='default'><x v='1'/></i><i t='grand'><x/></i></rowItems>
            <colFields><field x='-2'/></colFields><colItems><i/><i i='1'/></colItems>
            <dataFields><dataField name='Count' fld='2' subtotal='count'/><dataField name='Effort' fld='3'/></dataFields>
            </pivotTableDefinition>
            """},
        {part: "xl/pivotTables/_rels/pivot.xml.rels",  source: "<Relationships><Relationship Id='c' Type='local/pivotCacheDefinition' Target='../pivotCache/cache.xml'/></Relationships>"},
        {part: "xl/pivotCache/cache.xml",              source: """

            <pivotCacheDefinition><cacheFields>
            <cacheField name='Region'><sharedItems><s v='South'/><s v='North'/></sharedItems></cacheField>
            <cacheField name='Status'><sharedItems><s v='Open'/><s v='Closed'/></sharedItems></cacheField>
            <cacheField name='Project'/><cacheField name='Effort'/>
            </cacheFields></pivotCacheDefinition>
            """},
        {part: "xl/pivotCache/_rels/cache.xml.rels",   source: "<Relationships><Relationship Id='r' Type='local/pivotCacheRecords' Target='records.xml'/></Relationships>"},
        {part: "xl/pivotCache/records.xml",            source: """

            <pivotCacheRecords>
            <r><x v='1'/><x v='1'/><s v=''/><n v='4'/></r>
            <r><x v='1'/><x v='0'/><s v='p'/><n v='3'/></r>
            <r><x v='0'/><x v='1'/><s v='q'/><n v='5'/></r>
            <r><x v='0'/><x v='1'/><s v='r'/><n v='2'/></r>
            <r><x v='0'/><x v='0'/><m/><n v='1'/></r>
            </pivotCacheRecords>
            """}]
    let path = writePivotFixture(parts)
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let sheet  = ref panel.workbook.sheets[0]
    let pivot  = ref sheet.pivots[0]
    Swag.require(pivot.cache.choices.count == 2 and
                 pivot.cache.choices[0].label == "Closed" and
                 pivot.totals.present.isEmpty())
    host.keyPress(.Space, .Control)
    window.lens.setQuery(">Filter Status to Closed")
    host.finishAnimations()
    Swag.require(window.lens.results.sections.count == 1)
    host.keyPress(.Return)
    panel.pivotLoad.task.wait()
    host.pump()
    host.finishAnimations()
    Swag.require(not panel.pivotLoad.started and pivot.status == 0)
    Swag.require(sheet.cellAt({1, 0})!.text == "North" and sheet.cellAt({1, 1})!.text == "1")
    Swag.require(sheet.cellAt({3, 0})!.text == "Closed" and sheet.cellAt({3, 2})!.text == "7")
    Swag.require(sheet.cellAt({5, 0})!.text == "Grand Total" and
                 sheet.cellAt({5, 1})!.text == "3" and
                 sheet.cellAt({5, 2})!.text == "11")

    panel.setPivotGroup(0, 0, 1)
    Swag.require(sheet.cellAt({1, 0})!.text == "South" and sheet.cellAt({4, 1})!.text == "2")
    let grid = unwrap panel.grid
    host.activateOptionRowWhenShown(pivot.cache.fieldName)
    host.thenActivateOptionRow("Open")
    host.click(grid.localToSurface(grid.filterButtonRect(pivot.filterHeader).center()))
    host.pumpPostedEvents()
    Swag.require(host.autoHandled and pivot.status == 1, host.autoFailure)
    Swag.require(not panel.pivotLoad.started and
                 not sheet.cellAt({4, 1})!.text.count and
                 sheet.cellAt({4, 2})!.text == "1")
    panel.setPivotGroup(0, 0, Swag.U32.Max)
    panel.requestPivotStatus(0, 0, Swag.U32.Max)
    Swag.require(sheet.cellAt({6, 1})!.text == "4" and sheet.cellAt({6, 2})!.text == "15")
}

// A saved page can reveal a group absent from the worksheet cache and grow into empty rows.
#test
{
    var parts: [9] PivotFixturePart = [
        {part: "xl/workbook.xml",                      source: "<workbook><sheets><sheet name='Analysis' id='s'/></sheets><pivotCaches><pivotCache cacheId='1'/></pivotCaches></workbook>"},
        {part: "xl/_rels/workbook.xml.rels",           source: "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/summary.xml'/></Relationships>"},
        {part: "xl/worksheets/summary.xml",            source: """

            <worksheet><sheetData>
            <row r='1'><c r='A1' t='inlineStr'><is><t>Day</t></is></c><c r='B1' t='inlineStr'><is><t>13-Nov</t></is></c></row>
            <row r='3'><c r='A3' t='inlineStr'><is><t>Row Labels</t></is></c><c r='B3' t='inlineStr'><is><t>Effort</t></is></c></row>
            <row r='4'><c r='A4' t='inlineStr'><is><t>East</t></is></c><c r='B4'><v>33</v></c></row>
            <row r='5'><c r='A5' t='inlineStr'><is><t>Grand Total</t></is></c><c r='B5'><v>33</v></c></row>
            <row r='6'><c r='D6'><v>100</v></c></row>
            </sheetData></worksheet>
            """},
        {part: "xl/worksheets/_rels/summary.xml.rels", source: "<Relationships><Relationship Id='p' Type='local/pivotTable' Target='../pivotTables/pivot.xml'/></Relationships>"},
        {part: "xl/pivotTables/pivot.xml",             source: """

            <pivotTableDefinition name='Summary'>
            <location ref='A3:B5' rowPageCount='1' colPageCount='1' firstDataRow='1' firstDataCol='1'/>
            <pivotFields>
            <pivotField><items><item x='0'/><item x='1'/><item x='2'/></items></pivotField>
            <pivotField><items><item x='0' h='1'/><item x='1' h='1'/><item x='2'/></items></pivotField>
            <pivotField/>
            </pivotFields>
            <rowFields><field x='0'/></rowFields><rowItems><i><x/></i><i t='grand'><x/></i></rowItems>
            <colItems><i/></colItems><pageFields><pageField fld='1' item='2'/></pageFields>
            <dataFields><dataField name='Effort' fld='2'/></dataFields>
            </pivotTableDefinition>
            """},
        {part: "xl/pivotTables/_rels/pivot.xml.rels",  source: "<Relationships><Relationship Id='c' Type='local/pivotCacheDefinition' Target='../pivotCache/cache.xml'/></Relationships>"},
        {part: "xl/pivotCache/cache.xml",              source: """

            <pivotCacheDefinition><cacheFields>
            <cacheField name='Region'><sharedItems><s v='East'/><s v='West'/><s v='North'/></sharedItems></cacheField>
            <cacheField name='Day' numFmtId='16'><sharedItems><d v='2022-11-11T00:00:00'/><d v='2022-11-12T00:00:00'/><d v='2022-11-13T00:00:00'/></sharedItems></cacheField>
            <cacheField name='Effort'/>
            </cacheFields></pivotCacheDefinition>
            """},
        {part: "xl/pivotCache/_rels/cache.xml.rels",   source: "<Relationships><Relationship Id='r' Type='local/pivotCacheRecords' Target='records.xml'/></Relationships>"},
        {part: "xl/pivotCache/records.xml",            source: """

            <pivotCacheRecords>
            <r><x v='0'/><x v='0'/><n v='4'/></r>
            <r><x v='1'/><x v='0'/><n v='5'/></r>
            <r><x v='2'/><x v='0'/><n v='6'/></r>
            <r><x v='1'/><x v='1'/><n v='22'/></r>
            <r><x v='0'/><x v='2'/><n v='33'/></r>
            </pivotCacheRecords>
            """}]
    let path = writePivotFixture(parts)
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let sheet  = ref panel.workbook.sheets[0]
    let grid   = unwrap panel.grid
    let pivot  = ref sheet.pivots[0]
    Swag.require(pivot.cache.page and pivot.cache.choices.count == 3 and pivot.cache.choices[1].label == "12-Nov")
    Swag.require(not pivot.cache.choices[0].saved and
                 not pivot.cache.choices[1].saved and
                 pivot.cache.choices[2].saved)
    Swag.require(grid.filterButtonRect({0, 1}).width > 0 and not grid.filterButtonRect({2, 0}).width)
    host.keyPress(.Space, .Control)
    window.lens.setQuery(">Choose Values Day")
    host.finishAnimations()
    Swag.require(window.lens.results.sections.count == 1)
    window.lens.close()
    let pageControl = grid.localToSurface(grid.filterButtonRect({0, 1}).center())
    let chooseValues = Format.toString("%…", Xlsx.texts().ui_ChoosePivotValues)
    host.activateOptionRowWhenShown(chooseValues)
    host.thenClickModalButton(Dialog.BtnCancel)
    host.click(pageControl)
    Swag.require(host.autoHandled and not pivot.pageEdited, host.autoFailure)

    host.activateOptionRowWhenShown("11-Nov")
    host.click(pageControl)
    Swag.require(host.autoHandled, host.autoFailure)
    panel.pivotLoad.task.wait()
    host.pump()
    host.finishAnimations()
    Swag.require(sheet.cellAt({0, 1})!.text == "11-Nov" and sheet.cellAt({4, 0})!.text == "West")
    Swag.require(sheet.cellAt({6, 0})!.text == "Grand Total" and sheet.cellAt({6, 1})!.text == "15")
    Swag.require(sheet.rowCount == 7 and grid.rowOffsets.count == 8 and sheet.cellAt({5, 3})!.text == "100")

    panel.requestPivotStatus(0, 0, 1)
    Swag.require(sheet.cellAt({0, 1})!.text == "12-Nov" and sheet.cellAt({3, 0})!.text == "West")
    Swag.require(sheet.cellAt({4, 1})!.text == "22" and sheet.rowCount == 6 and grid.rowOffsets.count == 7)

    window.sendCommandEvent(Xlsx.WorkbookCommands.PivotPage, ["pivot: 1", "choices:", "0", "1", "1"])
    Swag.require(pivot.pageChoices.count == 2 and sheet.cellAt({0, 1})!.text == "(Multiple Items)")
    Swag.require(sheet.cellAt({4, 1})!.text == "27" and
                 sheet.cellAt({6, 1})!.text == "37" and
                 grid.rowOffsets.count == 8)
    panel.requestPivotPage(0, 0, [], true)
    Swag.require(sheet.cellAt({0, 1})!.text == "(None)" and sheet.cellAt({3, 0})!.text == "Grand Total")
    Swag.require(not sheet.cellAt({3, 1})!.text.count)
    panel.requestPivotStatus(0, 0, Swag.U32.Max)
    Swag.require(sheet.cellAt({0, 1})!.text == "13-Nov" and
                 sheet.cellAt({3, 0})!.text == "East" and
                 sheet.cellAt({4, 1})!.text == "33")
    Swag.require(sheet.pivotExtraRows.isEmpty() and sheet.cellAt({5, 3})!.text == "100")

    var occupied = String.from(parts[2].source)
    occupied.replace("<row r='6'>", "<row r='6'><c r='A6' t='inlineStr'><is><t>Keep</t></is></c>")
    parts[2].source = occupied
    let occupiedPath = writePivotFixture(parts)
    defer discard catch File.delete(occupiedPath)
    var workbook = expect Xlsx.Workbook.load(occupiedPath)
    let blocked  = ref workbook.sheets[0]
    let cached   = ref blocked.pivots[0]
    cached.totals = expect Xlsx.loadPivotCacheTotals(occupiedPath, ref cached.cache)
    Swag.require(not blocked.setPivotStatus(0, 0, ref workbook.formats))
    Swag.require(blocked.cellAt({5, 0})!.text == "Keep" and blocked.cellAt({4, 1})!.text == "33")
}

// Named workbook pivot styles paint the authored regions even where a result cell is sparse.
#test
{
    let parts: [6] PivotFixturePart = [
        {part: "xl/workbook.xml",                      source: "<workbook><sheets><sheet name='Analysis' id='s'/></sheets><pivotCaches><pivotCache cacheId='1'/></pivotCaches></workbook>"},
        {part: "xl/_rels/workbook.xml.rels",           source: "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/summary.xml'/></Relationships>"},
        {part: "xl/styles.xml",                        source: """

            <styleSheet>
            <fonts><font><sz val='11'/></font></fonts>
            <fills><fill/><fill><patternFill patternType='solid'><fgColor rgb='FFDBF5D0'/></patternFill></fill></fills>
            <borders><border/></borders>
            <cellXfs><xf fontId='0' fillId='0' borderId='0'/><xf fontId='0' fillId='1' borderId='0' applyFill='1'/></cellXfs>
            <dxfs>
            <dxf><fill><patternFill><bgColor rgb='FFF2F6FB'/></patternFill></fill><border><left style='thin'><color rgb='FF103050'/></left><right style='thin'><color rgb='FF103050'/></right></border></dxf>
            <dxf><font><b/><color rgb='FFFFFFFF'/></font><fill><patternFill><bgColor rgb='FF204060'/></patternFill></fill></dxf>
            <dxf><fill><patternFill><bgColor rgb='FFFFE4C0'/></patternFill></fill></dxf>
            <dxf><fill><patternFill><bgColor rgb='FFD0E4EF'/></patternFill></fill></dxf>
            </dxfs>
            <tableStyles defaultPivotStyle='ProjectPivot'>
            <tableStyle name='ProjectPivot' pivot='1'>
            <tableStyleElement type='wholeTable' dxfId='0'/>
            <tableStyleElement type='headerRow' dxfId='1'/>
            <tableStyleElement type='firstRowStripe' size='1' dxfId='2'/>
            <tableStyleElement type='totalRow' dxfId='3'/>
            </tableStyle>
            </tableStyles>
            </styleSheet>
            """},
        {part: "xl/worksheets/summary.xml",            source: """

            <worksheet><sheetData>
            <row r='1'><c r='A1' t='inlineStr'><is><t>Region</t></is></c><c r='B1' t='inlineStr'><is><t>Total</t></is></c></row>
            <row r='2'><c r='A2' t='inlineStr'><is><t>East</t></is></c><c r='B2' s='1'><v>33</v></c></row>
            <row r='3'><c r='A3' t='inlineStr'><is><t>West</t></is></c></row>
            <row r='4'><c r='A4' t='inlineStr'><is><t>Grand Total</t></is></c><c r='B4'><v>33</v></c></row>
            <row r='5'><c r='C5'><v>7</v></c></row>
            </sheetData></worksheet>
            """},
        {part: "xl/worksheets/_rels/summary.xml.rels", source: "<Relationships><Relationship Id='p' Type='local/pivotTable' Target='../pivotTables/pivot.xml'/></Relationships>"},
        {part: "xl/pivotTables/pivot.xml",             source: """

            <pivotTableDefinition name='Summary'>
            <location ref='A1:B4' firstDataRow='1'/>
            <rowItems><i/><i/><i t='grand'/></rowItems>
            <pivotTableStyleInfo showRowStripes='1' showColHeaders='1'/>
            </pivotTableDefinition>
            """}]
    let path = writePivotFixture(parts)
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    let pivot  = ref sheet.pivots[0]
    Swag.require(sheet.hasNamedStyles and
                 pivot.appearance.style.name == "ProjectPivot" and
                 not pivot.appearance.style.limited)
    Swag.require(not sheet.cellAt({2, 1}))
    let header = sheet.namedLook({0, 0}, 0, grid.styles)
    Swag.require(header.font.bold and
                 header.font.color == 0xFFFFFFFF and
                 header.edges[0].width == 1 and
                 not header.edges[1].width)

    grid.selectAddress({4, 2}, reveal: false)
    let frame = host.render(window)
    struct Sample {address: Xlsx.Address, color: u32}
    let samples = [Sample{{0, 1}, 0xFF204060}, Sample{{1, 0}, 0xFFFFE4C0}, Sample{{1, 1}, 0xFFDBF5D0},
                   Sample{{2, 1}, 0xFFF2F6FB}, Sample{{3, 0}, 0xFFD0E4EF}, Sample{{4, 0}, 0xFFFFFFFF}]
    for sample in samples
    {
        let rect  = grid.cellRect(sample.address, sample.address)
        let point = grid.localToSurface(Math.Point{rect.right() - 3, rect.y + 3})
        Swag.require(frame.pixelColor(cast(s32, point.x), cast(s32, point.y)).argb == sample.color)
    }
}

// A built-in style resolves against each workbook's theme and is cached within that workbook.
#test
{
    var theme = Package.OfficeTheme.defaults()
    theme.colors[4] = "FF0000"
    let red = expect Xlsx.CellColors.parse("", ref theme)
    theme.colors[4] = "0000FF"
    let blue = expect Xlsx.CellColors.parse("", ref theme)
    var first:  Xlsx.TableStyleCatalog
    var second: Xlsx.TableStyleCatalog
    let warm = first.resolve("PivotStyleLight16", ref red)
    let cool = second.resolve("PivotStyleLight16", ref blue)
    Swag.require(warm.name == "PivotStyleLight16" and
                 warm.elements.count >= 6 and
                 cool.elements.count == warm.elements.count)
    var checked = false
    for ref item, index in warm.elements where item.part == .Header
    {
        Swag.require(item.format.fill == 0xFFFFCCCC and item.format.edges[3].color == 0xFFFF6666,
                     Format.toString("Header fill % and border %", item.format.fill, item.format.edges[3].color))
        Swag.require(cool.elements[index].format.fill == 0xFFCCCCFF and item.format.bold == 1)
        checked = true
    }

    discard first.resolve("PivotStyleLight16", ref red)
    Swag.require(checked and first.styles.count == 1 and second.styles.count == 1)
}

// A built-in regular table style needs no filter element and extends into sparse cells.
#test
{
    let parts: [5] PivotFixturePart = [
        {part: "xl/workbook.xml",                     source: "<workbook><sheets><sheet name='Report' id='s'/></sheets></workbook>"},
        {part: "xl/_rels/workbook.xml.rels",          source: "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/report.xml'/></Relationships>"},
        {part: "xl/worksheets/report.xml",            source: "<worksheet><sheetData><row r='2'><c r='A2' t='inlineStr'><is><t>FY</t></is></c></row></sheetData><tableParts><tablePart id='t'/></tableParts></worksheet>"},
        {part: "xl/worksheets/_rels/report.xml.rels", source: "<Relationships><Relationship Id='t' Type='local/table' Target='../tables/report.xml'/></Relationships>"},
        {part: "xl/tables/report.xml",                source: "<table ref='A2:B5' totalsRowCount='1'><tableStyleInfo name='TableStyleDark11' showRowStripes='1'/></table>"}]
    let path = writePivotFixture(parts)
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    Swag.require(sheet.hasNamedStyles and sheet.structuredTables.count == 1 and sheet.tableFilters.isEmpty())
    let style = ref sheet.structuredTables[0].style
    Swag.require(style.name == "TableStyleDark11" and style.elements.count == 7)
    let header = sheet.namedLook({1, 1}, 0, grid.styles)
    let stripe = sheet.namedLook({2, 1}, 0, grid.styles)
    let body   = sheet.namedLook({3, 1}, 0, grid.styles)
    let total  = sheet.namedLook({4, 1}, 0, grid.styles)
    Swag.require(header.font.color == 0xFFFFFFFF and header.fill != body.fill)
    Swag.require(stripe.fill != body.fill and total.fill == body.fill and total.edges[2].width > 0)

    grid.selectAddress({0, 0}, reveal: false)
    let frame = host.render(window)
    let rect  = grid.cellRect({1, 1}, {1, 1})
    let point = grid.localToSurface(Math.Point{rect.right() - 3, rect.y + 3})
    Swag.require(frame.pixelColor(cast(s32, point.x), cast(s32, point.y)).argb == header.fill)
}

// Calc stores the measure as references into shared numeric items. The grand average is weighted.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/pivot-average.xlsx"), false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let sheet  = ref panel.workbook.sheets[2]
    let pivot  = ref sheet.pivots[0]
    Swag.require(pivot.cache.page and pivot.cache.choices.count == 3 and pivot.cache.measures[0].kind == .Average)
    Swag.require(pivot.cache.choices[1].label == "2022-11-12")

    panel.requestPivotPage(2, 0, [0_u32, 1, 2], true)
    panel.pivotLoad.task.wait()
    host.pump()
    host.finishAnimations()
    Swag.require(not panel.pivotLoad.started and pivot.pageEdited and pivot.pageChoices.count == 3)
    Swag.require(sheet.cellAt({3, 0})!.text == "x" and sheet.cellAt({3, 1})!.number == 16.5)
    Swag.require(sheet.cellAt({4, 0})!.text == "z" and sheet.cellAt({4, 1})!.number == 33)
    Swag.require(sheet.cellAt({5, 1})!.number == 22)
}

// Numeric counts and extrema ignore text and missing values.
#test
{
    var plan: Xlsx.PivotCachePlan
    plan.fields    = 3
    plan.rowFields = [0_u32, 1]
    plan.groups.add(0)
    plan.choices.add({item: 0})
    plan.measures.add(Xlsx.PivotCacheMeasure{field: 2, kind: .CountNumbers})
    plan.measures.add(Xlsx.PivotCacheMeasure{field: 2, kind: .Minimum})
    plan.measures.add(Xlsx.PivotCacheMeasure{field: 2, kind: .Maximum})
    let records = """

        <pivotCacheRecords>
        <r><x v='0'/><x v='0'/><n v='12'/></r>
        <r><x v='0'/><x v='0'/><n v='5'/></r>
        <r><x v='0'/><x v='0'/><s v='123'/></r>
        <r><x v='0'/><x v='0'/><m/></r>
        </pivotCacheRecords>
        """
    let values  = expect Xlsx.readPivotCacheTotals(records, ref plan)
    Swag.require(values.values[0].number(.CountNumbers) == 2 and
                 values.values[1].number(.Minimum) == 5 and
                 values.values[2].number(.Maximum) == 12)
}

// Saved row items distinguish nested headings, subtotals and blank pivot rows.
#test
{
    let source       = """

        <pivotTableDefinition name='Departments'><location ref='A3:D9' firstDataRow='1' firstDataCol='1'/>
        <rowFields><field x='0'/><field x='1'/><field x='2'/></rowFields>
        <rowItems><i><x/></i><i r='1'><x/></i><i r='2'><x/></i>
        <i t='default' r='1'><x/></i><i t='blank'/><i t='grand'><x/></i></rowItems>
        <pivotTableStyleInfo name='DepartmentsStyle' showRowHeaders='1'/>
        </pivotTableDefinition>
        """
    let fields       = [String.from("Country"), String.from("Office"), String.from("Team")]
    var pivot        = expect Xlsx.readSavedPivot(source, fields)
    let styleSource  = """

        <styleSheet><dxfs>
        <dxf><fill><patternFill><bgColor rgb='FF6098BD'/></patternFill></fill></dxf>
        <dxf><fill><patternFill><bgColor rgb='FFCD9476'/></patternFill></fill></dxf>
        <dxf><fill><patternFill><bgColor rgb='FFDECE94'/></patternFill></fill></dxf>
        <dxf><fill><patternFill><bgColor rgb='FFD4D4D4'/></patternFill></fill></dxf>
        </dxfs><tableStyles><tableStyle name='DepartmentsStyle' table='0' pivot='1'>
        <tableStyleElement type='firstRowSubheading' dxfId='0'/>
        <tableStyleElement type='secondRowSubheading' dxfId='1'/>
        <tableStyleElement type='secondSubtotalRow' dxfId='2'/>
        <tableStyleElement type='blankRow' dxfId='3'/>
        </tableStyle></tableStyles></styleSheet>
        """
    let theme        = Package.OfficeTheme.defaults()
    let colors       = expect Xlsx.CellColors.parse(styleSource, ref theme)
    let differential = Xlsx.readDifferentialStyles(styleSource, ref colors)
    var catalog      = Xlsx.readTableStyles(styleSource, differential.toSlice())
    pivot.appearance.style = catalog.resolve(pivot.appearance.style.name, ref colors)
    Swag.require(not pivot.appearance.style.limited and pivot.appearance.rowStyles.count == 4)

    struct Mark {address: Xlsx.Address, fill: u32}
    let marks = [Mark{{3, 0}, 0xFF6098BD}, Mark{{3, 1}, 0}, Mark{{4, 0}, 0xFFCD9476},
                 Mark{{5, 0}, 0}, Mark{{6, 3}, 0xFFDECE94}, Mark{{7, 3}, 0xFFD4D4D4}]
    let base = Xlsx.CellLook{}
    for mark in marks
    {
        var look = base
        pivot.applyPivotLook(mark.address, ref base, ref look, true)
        Swag.require(look.fill == mark.fill)
    }
}
