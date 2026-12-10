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
    Swag.require(sheet.validationAt({6, 1}) == rule and not sheet.validationAt({2, 1}) and not sheet.validationAt({3, 1}))
    let extended = unwrap sheet.validationAt({7, 2})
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
        let dairy = unwrap menu.items[1]
        let grain = unwrap menu.items[3]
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
