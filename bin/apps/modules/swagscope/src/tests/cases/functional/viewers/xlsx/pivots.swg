#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Viewers

#test
{
    let cache = "<pivotCacheDefinition><cacheFields><cacheField name='Project'/><cacheField name='Region'/><cacheField name='Status'/></cacheFields></pivotCacheDefinition>"
    let fields = Xlsx.readPivotFields(cache)
    let definition = "<pivotTableDefinition name='Project Summary'><location ref='A1:O31'/><rowFields><field x='1'/><field x='2'/><field x='99'/></rowFields><dataFields><dataField name='Count of Project'/></dataFields><extLst><ext><x14:pivotTableDefinition hideValuesRow='1'/></ext></extLst></pivotTableDefinition>"
    let pivot = expect Xlsx.readSavedPivot(definition, fields.toSlice())
    Swag.require(pivot.name == "Project Summary")
    Swag.require(pivot.range.first.label() == "A1" and pivot.range.last.label() == "O31")
    Swag.require(pivot.rows.count == 2 and pivot.rows[0] == "Region" and pivot.rows[1] == "Status")
    Swag.require(pivot.values.count == 1 and pivot.values[0] == "Count of Project")

    var error: Swag.Error
    discard catch Xlsx.readSavedPivot("<pivotTableDefinition name='Missing range'/>", fields.toSlice()) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// A compact saved pivot narrows to one complete group without altering its adjacent cells.
#test
{
    let parts = [
        {part: "xl/workbook.xml", source: "<workbook><sheets><sheet name='Analysis' id='s'/></sheets><pivotCaches><pivotCache cacheId='1'/></pivotCaches></workbook>"},
        {part: "xl/_rels/workbook.xml.rels", source: "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/summary.xml'/></Relationships>"},
        {part: "xl/worksheets/summary.xml", source: """
            <worksheet><sheetData>
              <row r='1'><c r='A1' t='inlineStr'><is><t>Row Labels</t></is></c><c r='B1' t='inlineStr'><is><t>Count</t></is></c></row>
              <row r='2'><c r='A2' t='inlineStr'><is><t>North</t></is></c><c r='B2'><v>2</v></c><c r='D2'><v>100</v></c></row>
              <row r='3'><c r='A3' t='inlineStr'><is><t>South</t></is></c></row>
              <row r='4'><c r='A4' t='inlineStr'><is><t>Complete</t></is></c><c r='B4'><v>3</v></c></row>
              <row r='5'><c r='A5' t='inlineStr'><is><t>South Total</t></is></c><c r='B5'><v>3</v></c></row>
              <row r='6'><c r='A6' t='inlineStr'><is><t>Grand Total</t></is></c><c r='B6'><v>5</v></c><c r='D6'><v>200</v></c></row>
            </sheetData></worksheet>"""},
        {part: "xl/worksheets/_rels/summary.xml.rels", source: "<Relationships><Relationship Id='p' Type='local/pivotTable' Target='../pivotTables/pivot.xml'/></Relationships>"},
        {part: "xl/pivotTables/pivot.xml", source: """
            <pivotTableDefinition name='Summary'>
              <location ref='A1:B6' firstDataRow='1'/>
              <rowFields><field x='0'/><field x='1'/></rowFields>
              <rowItems><i><x/></i><i><x v='1'/></i><i r='1'><x/></i><i t='default'><x v='1'/></i><i t='grand'><x/></i></rowItems>
              <dataFields><dataField name='Count' fld='2' subtotal='count'/></dataFields>
            </pivotTableDefinition>"""},
        {part: "xl/pivotTables/_rels/pivot.xml.rels", source: "<Relationships><Relationship Id='c' Type='local/pivotCacheDefinition' Target='../pivotCache/cache.xml'/></Relationships>"},
        {part: "xl/pivotCache/cache.xml", source: "<pivotCacheDefinition><cacheFields><cacheField name='Region'/><cacheField name='Status'/><cacheField name='Project'/></cacheFields></pivotCacheDefinition>"}]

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
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel = assume cast(*Xlsx.Panel, window.currentView)
    let sheet = ref panel.workbook.sheets[0]
    let pivot = ref sheet.pivots[0]
    Swag.require(pivot.groups.count == 2 and pivot.groupLabel(sheet, 1) == "South")
    Swag.require(sheet.cellAt({5, 1})!.number == 5)
    host.keyPress(.Space, .Control)
    Swag.require(window.lens.isOpen())
    window.lens.setQuery(">Filter Region to South")
    host.finishAnimations()
    Swag.require(window.lens.results.sections.count == 1)
    host.keyPress(.Return)
    host.finishAnimations()
    Swag.require(not window.lens.isOpen() and pivot.selected == 1)
    Swag.require(sheet.cellAt({1, 0})!.text == "South" and sheet.cellAt({2, 0})!.text == "Complete")
    Swag.require(sheet.cellAt({3, 0})!.text == "South Total" and sheet.cellAt({4, 0})!.text == "Grand Total")
    Swag.require(sheet.cellAt({4, 1})!.number == 3 and not sheet.cellAt({5, 1}))
    Swag.require(sheet.cellAt({1, 3})!.number == 100 and sheet.cellAt({5, 3})!.number == 200)
    Swag.require(pivot.groupLabel(sheet, 0) == "North")

    let grid = unwrap panel.grid
    let button = grid.filterButtonRect({0, 0})
    Swag.require(button.width > 0 and not grid.filterButtonRect({0, 1}).width)
    var choseGroup = false
    host.app.sigFrame += func|host = ref host, choseGroup = ref choseGroup|(_)
    {
        if deref choseGroup
        {
            return
        }

        if let menu = host.capturedPopupMenu()
        {
            deref choseGroup = true
            Swag.require(menu.items.count == 4 and menu.items[3]!.id == "1" and menu.items[3]!.checked)
            Swag.require(host.clickPopupMenuItem("0"))
        }
    }

    host.click(grid.localToSurface(button.center()))
    host.app.sigFrame.clear()
    Swag.require(choseGroup and pivot.selected == 0)
    Swag.require(sheet.cellAt({1, 0})!.text == "North" and sheet.cellAt({2, 1})!.number == 2)
    panel.setPivotGroup(0, 0, Swag.U32.Max)
    Swag.require(sheet.cellAt({1, 0})!.text == "North" and sheet.cellAt({2, 0})!.text == "South")
    Swag.require(sheet.cellAt({5, 0})!.text == "Grand Total" and sheet.cellAt({5, 1})!.number == 5)
}
