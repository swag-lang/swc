#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Viewers

internal func validationWorkbookVariant()->String
{
    let source = """
        <worksheet xmlns:x14="http://schemas.microsoft.com/office/spreadsheetml/2009/9/main"
                   xmlns:xm="http://schemas.microsoft.com/office/excel/2006/main">
          <cols><col min="1" max="1" width="21"/><col min="2" max="2" width="17"/></cols>
          <sheetData>
            <row r="2">
              <c r="A2" t="inlineStr"><is><t>Product category</t></is></c>
              <c r="B2" t="inlineStr"><is><t>Grain</t></is></c>
            </row>
          </sheetData>
          <dataValidations count="3">
            <dataValidation type="list" sqref="B2 B5:B7"><formula1>"Dairy,Produce,Grain,A&amp;B"</formula1></dataValidation>
            <dataValidation type="list" sqref="B3" showDropDown="1"><formula1>"Hidden"</formula1></dataValidation>
            <dataValidation type="whole" sqref="B4"><formula1>1</formula1></dataValidation>
          </dataValidations>
          <extLst><ext><x14:dataValidations>
            <x14:dataValidation type="list">
              <x14:formula1><xm:f>"Red,He said &quot;&quot;blue&quot;&quot;"</xm:f></x14:formula1>
              <xm:sqref>C8</xm:sqref>
            </x14:dataValidation>
          </x14:dataValidations></ext></extLst>
        </worksheet>
        """
    return formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
}

// Literal list choices can be inspected without changing the saved value.
#test
{
    let path = validationWorkbookVariant()
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    let rule   = unwrap sheet.validationAt({1, 1})
    let values = rule.inlineValues()
    Swag.require(values.count == 4 and values[0] == "Dairy" and values[2] == "Grain" and values[3] == "A&B")
    Swag.require(sheet.validationAt({6, 1}) == rule and
                 not sheet.validationAt({2, 1}) and
                 not sheet.validationAt({3, 1}))
    let extended       = unwrap sheet.validationAt({7, 2})
    let extendedValues = extended.inlineValues()
    Swag.require(sheet.rowCount == 8 and extendedValues.count == 2 and extendedValues[1] == "He said \"blue\"")

    grid.selectAddress({1, 1})
    let rect = grid.validationButtonRect(grid.dataRect())
    let cell = grid.cellRect({1, 1}, {1, 1})
    Swag.require(rect.width >= 5 and rect.x == cell.right())
    var captured = 0_u32
    host.app.sigFrame += func|host = ref host, captured = ref captured|(_)
    {
        if not host.capturedPopupMenu()
        {
            return
        }

        let menu = unwrap host.capturedPopupMenu()
        Swag.require(menu.items.count == 5)
        let dairy     = unwrap menu.items[1]
        let grain     = unwrap menu.items[3]
        let ampersand = unwrap menu.items[4]
        Swag.require(dairy.name.text == "Dairy" and grain.name.text == "Grain" and ampersand.name.text == "A&B")
        Swag.require(dairy.disabled and grain.disabled)
        deref captured += 1
        Swag.require(host.dismissPopupMenu())
    }

    var key = KeyEvent{kind: .Pressed, key: .Down, modifiers: .Alt}
    grid.sendEvent(ref key)
    Swag.require(captured == 1)
    var point = grid.localToSurface(rect.center())
    host.surface.surfaceToScreen(ref point)
    host.click(point)
    host.app.sigFrame.clear()
    Swag.require(captured == 2 and grid.selectedText() == "Grain")
    grid.selectAddress({0, 0})
    Swag.require(grid.validationButtonRect(grid.dataRect()).width == 0)
}

// Static references give validation lists their cached values, including from hidden sheet tables.
#test
{
    var values: StrConv.StringBuilder
    values.appendString("<worksheet><sheetData><row r='1'><c r='D1' t='inlineStr'><is><t>Region</t></is></c></row>")
    for index in 52
    {
        values.appendString(Format.toString("<row r='%'><c r='D%' t='inlineStr'><is><t>Region %</t></is></c></row>", index + 2, index + 2, index + 1))
    }

    values.appendString("<row r='54'><c r='D54' t='inlineStr'><is><t>Total</t></is></c></row></sheetData><tableParts><tablePart id='t'/></tableParts></worksheet>")
    let listSheet = values.moveToString()
    struct Part {name: string; xml: string}
    let parts: [6] Part = [
        {"xl/workbook.xml",                     """
            <workbook>
              <sheets><sheet name="Report" id="r"/><sheet name="List data" id="s" state="hidden"/></sheets>
              <definedNames>
                <definedName name="Regions" localSheetId="0">'List data'!$D$2:$D$3</definedName>
                <definedName name="Regions">'List data'!$D$4</definedName>
                <definedName name="AllRegions">ReportRegions[Region]</definedName>
                <definedName name="Calculated">OFFSET('List data'!$D$2,0,0,2)</definedName>
                <definedName name="Cycle">cycle</definedName>
              </definedNames>
            </workbook>"""},
        {"xl/_rels/workbook.xml.rels",          """
            <Relationships>
              <Relationship Id="r" Type="local/worksheet" Target="worksheets/report.xml"/>
              <Relationship Id="s" Type="local/worksheet" Target="worksheets/source.xml"/>
            </Relationships>"""},
        {"xl/worksheets/report.xml",            """
            <worksheet>
              <sheetData><row r="3"><c r="B3" t="inlineStr"><is><t>Region 48</t></is></c></row></sheetData>
              <dataValidations>
                <dataValidation type="list" sqref="B2"><formula1>Regions</formula1></dataValidation>
                <dataValidation type="list" sqref="B3"><formula1>AllRegions</formula1></dataValidation>
                <dataValidation type="list" sqref="B4"><formula1>='List data'!$D$6:$D$7</formula1></dataValidation>
                <dataValidation type="list" sqref="B5"><formula1>Calculated</formula1></dataValidation>
                <dataValidation type="list" sqref="B6"><formula1>Cycle</formula1></dataValidation>
              </dataValidations>
            </worksheet>"""},
        {"xl/worksheets/source.xml",            listSheet},
        {"xl/worksheets/_rels/source.xml.rels", "<Relationships><Relationship Id='t' Type='local/table' Target='../tables/regions.xml'/></Relationships>"},
        {"xl/tables/regions.xml",               "<table name='ReportRegions' ref='D1:D54' totalsRowCount='1'><tableColumns><tableColumn id='1' name='Region'/></tableColumns></table>"}]
    var entries: Array!{ZipFixtureEntry}
    for ref part in parts
    {
        var entry: ZipFixtureEntry
        entry.name = part.name
        entry.plain.add(part.xml)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = tempFilePath("scope-xlsx-list-source-", ".xlsx")
    expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    let scoped = unwrap sheet.validationAt({1, 1})
    let table  = unwrap sheet.validationAt({2, 1})
    let direct = unwrap sheet.validationAt({3, 1})
    Swag.require(scoped.vector.sheet == 1 and
                 scoped.vector.rows == 2 and
                 scoped.vector.first == Xlsx.Address{1, 3})
    Swag.require(table.vector.sheet == 1 and table.vector.rows == 52 and table.vector.first == Xlsx.Address{1, 3})
    Swag.require(direct.vector.sheet == 1 and
                 direct.vector.rows == 2 and
                 direct.vector.first == Xlsx.Address{5, 3})
    Swag.require(sheet.validationAt({4, 1})!.vector.sheet == Swag.U64.Max)
    Swag.require(sheet.validationAt({5, 1})!.vector.sheet == Swag.U64.Max and panel.workbook.sheets[1].hidden)

    grid.selectAddress({2, 1})
    grid.showValidationChoices()
    host.finishAnimations()
    let popup = unwrap grid.validationPopup
    Swag.require(popup.items.count == 52 and popup.selectedIndex == 47)
    Swag.require(popup.items[0]!.name.text == "Region 1" and popup.items[51]!.name.text == "Region 52")
    let opening = popup.visibleItemRange()
    Swag.require(opening.first > 0 and opening.first <= 47 and opening.end > 47)
    host.keyPress(.Home)
    Swag.require(popup.visibleItemRange().first == 0)
    host.keyPress(.End)
    Swag.require(popup.visibleItemRange().end == popup.items.count)
    popup.commitHighlighted()
    Swag.require(grid.validationPopup == null and grid.selectedText() == "Region 48")
}
