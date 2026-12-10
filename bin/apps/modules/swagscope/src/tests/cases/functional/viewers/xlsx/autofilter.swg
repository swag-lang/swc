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
    let path = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    Swag.require(sheet.autoFilter.enabled and sheet.autoFilter.last.row == 4)
    Swag.require(grid.filterButtonRect({0, 0}).width > 0 and grid.filterButtonRect({1, 0}).width == 0)

    grid.setColumnFilter(0, "COSTA RICA")
    Swag.require(grid.rowOffsets[1] < grid.rowOffsets[2])
    Swag.require(grid.rowOffsets[2] == grid.rowOffsets[3] and grid.rowOffsets[3] == grid.rowOffsets[4])
    Swag.require(grid.rowOffsets[4] < grid.rowOffsets[5] and grid.rowOffsets[6] < grid.rowOffsets[7])
    grid.selectAddress({4, 0})
    Swag.require(grid.selected.label() == "A5" and grid.selectedText() == "Costa Rica")

    grid.setColumnFilter(1, "Coast")
    Swag.require(grid.rowOffsets[4] == grid.rowOffsets[5])
    grid.setColumnFilter(0, "")
    Swag.require(grid.rowOffsets[3] < grid.rowOffsets[4] and grid.rowOffsets[4] == grid.rowOffsets[5])
    grid.setColumnFilter(1, "")
    Swag.require(grid.rowOffsets[4] < grid.rowOffsets[5] and grid.rowOffsets[2] == grid.rowOffsets[3])
    grid.setColumnFilter(0, "No match")
    Swag.require(grid.rowOffsets[1] == grid.rowOffsets[5] and grid.rowOffsets[6] < grid.rowOffsets[7])

    panel.setHiddenRanges(true)
    let rebuilt = panel.grid
    Swag.require(rebuilt.rowOffsets[1] == rebuilt.rowOffsets[5])
    rebuilt.setColumnFilter(0, "")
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
    rebuilt.setColumnFilter(0, "Costa Rica")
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
    let path = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let filter = ref (unwrap grid.sheet).autoFilter
    Swag.require(not filter.active(0) and filter.active(1) and filter.active(2))
    Swag.require(grid.rowOffsets[1] < grid.rowOffsets[2])
    Swag.require(grid.rowOffsets[2] == grid.rowOffsets[3])
    Swag.require(grid.rowOffsets[3] < grid.rowOffsets[4])
    Swag.require(grid.rowOffsets[4] == grid.rowOffsets[5] and grid.rowOffsets[5] == grid.rowOffsets[6])

    grid.setColumnFilter(1, "")
    Swag.require(not filter.active(1) and filter.active(2) and grid.rowOffsets[2] < grid.rowOffsets[3])
    grid.setColumnFilter(2, "")
    Swag.require(grid.rowOffsets[4] == grid.rowOffsets[5] and grid.rowOffsets[5] < grid.rowOffsets[6])
}
