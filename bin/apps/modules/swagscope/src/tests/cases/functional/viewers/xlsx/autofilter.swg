#global if #command == Swag.CompilerCommand.Test

#global private

using Core, Gui, Gui.Testing, Viewers

// Filters keep authored row numbers and compound independently for each declared column.
#test
{
    let source = """
                 <worksheet>
                   <sheetViews><sheetView workbookViewId='0'><pane xSplit='1' ySplit='1' topLeftCell='B2' state='frozen'/></sheetView></sheetViews>
                   <sheetData>
                     <row r='1'><c r='A1' t='inlineStr'><is><t>Country</t></is></c><c r='B1' t='inlineStr'><is><t>Group</t></is></c></row>
                     <row r='2'><c r='A2' t='inlineStr'><is><t>Costa Rica</t></is></c><c r='B2' t='inlineStr'><is><t>Coast</t></is></c></row>
                     <row r='3' hidden='1'><c r='A3' t='inlineStr'><is><t>Costa Rica</t></is></c><c r='B3' t='inlineStr'><is><t>Coast</t></is></c></row>
                     <row r='4'><c r='A4' t='inlineStr'><is><t>World</t></is></c><c r='B4' t='inlineStr'><is><t>Coast</t></is></c></row>
                     <row r='5'><c r='A5' t='inlineStr'><is><t>Costa Rica</t></is></c><c r='B5' t='inlineStr'><is><t>Mountain</t></is></c></row>
                     <row r='7'><c r='A7' t='inlineStr'><is><t>Notes</t></is></c></row>
                   </sheetData>
                   <autoFilter ref='A1:B1'/>
                 </worksheet>
                 """
    let path   = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    Swag.require(sheet.autoFilter.enabled and sheet.autoFilter.last.row == 4)
    Swag.require(grid.filterButtonRect({0, 0}).width > 0 and grid.filterButtonRect({1, 0}).width == 0)

    window.lens.open(">Apply Filter")
    let entry = unwrap window.lens.chosenEntry()
    Swag.require(entry.commandId() == Xlsx.WorkbookCommands.Filter and not entry.run)
    window.lens.close()
    window.sendCommandEvent(Xlsx.WorkbookCommands.Filter, ["--address=A1", "--value", "COSTA RICA"])
    Swag.require(grid.rowOffsets[1] < grid.rowOffsets[2])
    Swag.require(grid.rowOffsets[2] == grid.rowOffsets[3] and grid.rowOffsets[3] == grid.rowOffsets[4])
    Swag.require(grid.rowOffsets[4] < grid.rowOffsets[5] and grid.rowOffsets[6] < grid.rowOffsets[7])
    grid.selectAddress({4, 0})
    Swag.require(grid.selected.label() == "A5" and grid.selectedText() == "Costa Rica")

    grid.setColumnFilter({0, 1}, "Coast")
    Swag.require(grid.rowOffsets[4] == grid.rowOffsets[5])
    window.sendCommandEvent(Xlsx.WorkbookCommands.Filter, ["--address", "A1", "--clear"])
    Swag.require(grid.rowOffsets[3] < grid.rowOffsets[4] and grid.rowOffsets[4] == grid.rowOffsets[5])
    grid.setColumnFilter({0, 1}, "")
    Swag.require(grid.rowOffsets[4] < grid.rowOffsets[5] and grid.rowOffsets[2] == grid.rowOffsets[3])
    grid.setColumnFilter({0, 0}, "No match")
    Swag.require(grid.rowOffsets[1] == grid.rowOffsets[5] and grid.rowOffsets[6] < grid.rowOffsets[7])

    panel.setHiddenRanges(true)
    let rebuilt = panel.grid
    Swag.require(rebuilt.rowOffsets[1] == rebuilt.rowOffsets[5])
    rebuilt.setColumnFilter({0, 0}, "")
    Swag.require(rebuilt.rowOffsets[2] < rebuilt.rowOffsets[3])

    // An existing find query also refreshes when its strip is closed.
    window.showSearch()
    window.searchBox.setText("Coast")
    for 64 where window.searchTimer
    {
        host.fireTimer(window.searchTimer)
    }

    Swag.require(window.searchMatches.count == 3)
    window.hideSearch()
    rebuilt.setColumnFilter({0, 0}, "Costa Rica")
    for 64 where window.searchTimer
    {
        host.fireTimer(window.searchTimer)
    }

    Swag.require(window.searchMatches.count == 2)
}

// Saved selection filters compose across columns and distinguish blanks from hidden rows.
#test
{
    let source = """
                 <worksheet>
                   <sheetData>
                     <row r='1'><c r='B1' t='inlineStr'><is><t>Country</t></is></c><c r='C1' t='inlineStr'><is><t>Group</t></is></c></row>
                     <row r='2'><c r='B2' t='inlineStr'><is><t>Costa Rica</t></is></c><c r='C2' t='inlineStr'><is><t>Coast</t></is></c></row>
                     <row r='3' hidden='1'><c r='B3' t='inlineStr'><is><t>World</t></is></c></row>
                     <row r='4'><c r='B4' t='inlineStr'><is><t>Panama</t></is></c></row>
                     <row r='5' hidden='1'><c r='B5' t='inlineStr'><is><t>Panama</t></is></c></row>
                     <row r='6'><c r='B6' t='inlineStr'><is><t>Panama</t></is></c><c r='C6' t='inlineStr'><is><t>Mountain</t></is></c></row>
                   </sheetData>
                   <autoFilter ref='B1:C6'>
                     <filterColumn colId='0'><filters><filter val='COSTA RICA'/><filter val='Panama'/></filters></filterColumn>
                     <filterColumn colId='1'><filters blank='1'><filter val='Coast'/></filters></filterColumn>
                   </autoFilter>
                 </worksheet>
                 """
    let path   = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    let filter = ref sheet.autoFilter
    Swag.require(not filter.active(0) and filter.active(1) and filter.active(2))
    Swag.require(grid.rowOffsets[1] < grid.rowOffsets[2])
    Swag.require(grid.rowOffsets[2] == grid.rowOffsets[3])
    Swag.require(grid.rowOffsets[3] < grid.rowOffsets[4])
    Swag.require(grid.rowOffsets[4] == grid.rowOffsets[5] and grid.rowOffsets[5] == grid.rowOffsets[6])

    let dialog = Dialog.create(unwrap grid.surface)
    let picker = Xlsx.FilterValuePicker.create(dialog, filter.valueChoices(sheet, 1))
    Swag.require(picker.list.isLineChecked(0) and
                 picker.list.isLineChecked(1) and
                 not picker.list.isLineChecked(2))
    picker.rebuild("pan")
    Swag.require(picker.list.isLineChecked(0))
    picker.list.setLineChecked(0, false)
    picker.rebuild("world")
    Swag.require(not picker.list.isLineChecked(0))
    picker.list.setLineChecked(0)
    let selected = picker.selections()
    Swag.require(selected.count == 2 and
                 Utf8.compare(selected[0], "Costa Rica", .UnicodeNoCase) == 0 and
                 selected[1] == "World")
    window.sendCommandEvent(Xlsx.WorkbookCommands.Filter, ["--address=B1", "--select", "--choices", "0", "2"])
    Swag.require(filter.active(2) and
                 grid.rowOffsets[2] < grid.rowOffsets[3] and
                 grid.rowOffsets[3] == grid.rowOffsets[4])
    let reopened = filter.valueChoices(sheet, 1)
    Swag.require(reopened.count == 3 and reopened[0].checked and not reopened[1].checked and reopened[2].checked)

    grid.setColumnFilter({0, 1}, "")
    Swag.require(not filter.active(1) and filter.active(2) and grid.rowOffsets[2] < grid.rowOffsets[3])
    grid.setColumnFilter({0, 2}, "")
    Swag.require(grid.rowOffsets[4] == grid.rowOffsets[5] and grid.rowOffsets[5] < grid.rowOffsets[6])
}

// Comparisons use stored numeric values and match Excel wildcard text.
#test
{
    var amount  = Xlsx.Cell{text: "1,000.0", number: 999.96, numeric: true}
    let atLeast = expect Xlsx.parseFilterComparison(">=1000")
    Swag.require(not atLeast.matches(ref amount))
    amount.number = 1000
    Swag.require(atLeast.matches(ref amount))
    let label  = Xlsx.Cell{text: "São *"}
    let starts = expect Xlsx.parseFilterComparison("=s?o*~*")
    Swag.require(starts.matches(ref label))
    let different = expect Xlsx.parseFilterComparison("<>s?o*~*")
    Swag.require(not different.matches(ref label))
}

// Date groups match the authored calendar rather than the formatted text.
#test
{
    let cell  = Xlsx.Cell{text: "01/01/04", number: 0.5, numeric: true, calendarDate: true}
    let group = expect Xlsx.FilterDateGroup.parse("1904-01-01T12")
    Swag.require(group.matches(Xlsx.filterDateKey(ref cell, true)))
    Swag.require(not group.matches(Xlsx.filterDateKey(ref cell, false)))
    let leap     = Xlsx.Cell{text: "2/29/00", number: 60, numeric: true, calendarDate: true}
    let february = expect Xlsx.FilterDateGroup.parse("1900-02")
    Swag.require(february.matches(Xlsx.filterDateKey(ref leap, false)))
}

// Embedded tables sharing columns still own independent filters and authored row addresses.
#test
{
    var host: HeadlessHost
    let window   = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/monthly-budget.xlsx"), false)
    let panel    = assume cast(*Xlsx.Panel, window.currentView)
    let grid     = unwrap panel.grid
    let sheet    = unwrap grid.sheet
    let income   = Xlsx.Address{3, 1}
    let expenses = Xlsx.Address{9, 1}
    Swag.require(not sheet.autoFilter.enabled and sheet.tableFilters.count == 2)
    let incomeFilter   = unwrap sheet.filterAt(income)
    let expensesFilter = unwrap sheet.filterAt(expenses)
    Swag.require(incomeFilter != expensesFilter)
    Swag.require(incomeFilter.first.row == 3 and incomeFilter.last.row == 6 and incomeFilter.last.column == 2)
    Swag.require(expensesFilter.first.row == 9 and
                 expensesFilter.last.row == 22 and
                 expensesFilter.last.column == 2)
    Swag.require(grid.filterButtonRect(income).width > 0 and grid.filterButtonRect(expenses).width > 0)
    Swag.require(grid.filterButtonRect({4, 1}).width == 0)

    grid.setColumnFilter(income, "Income 1")
    Swag.require(grid.rowOffsets[4] < grid.rowOffsets[5] and grid.rowOffsets[5] == grid.rowOffsets[7])
    Swag.require(grid.rowOffsets[10] < grid.rowOffsets[11] and grid.rowOffsets[11] < grid.rowOffsets[12])
    grid.setColumnFilter(expenses, "Rent/mortgage")
    Swag.require(incomeFilter.active(1) and expensesFilter.active(1))
    Swag.require(grid.rowOffsets[5] == grid.rowOffsets[7])
    Swag.require(grid.rowOffsets[7] < grid.rowOffsets[8] and grid.rowOffsets[9] < grid.rowOffsets[10])
    Swag.require(grid.rowOffsets[10] < grid.rowOffsets[11] and grid.rowOffsets[11] == grid.rowOffsets[23])
    grid.selectAddress({10, 1})
    Swag.require(grid.selected.label() == "B11" and grid.selectedText() == "Rent/mortgage")
    Swag.require(not Utf8.contains(sheet.readingHtml(), "Electric"))

    grid.setColumnFilter(income, "")
    Swag.require(not incomeFilter.active(1) and expensesFilter.active(1))
    Swag.require(grid.rowOffsets[5] < grid.rowOffsets[6] and grid.rowOffsets[11] == grid.rowOffsets[23])
    grid.setColumnFilter(expenses, "")
    Swag.require(grid.rowOffsets[11] < grid.rowOffsets[12] and Utf8.contains(sheet.readingHtml(), "Electric"))
}
