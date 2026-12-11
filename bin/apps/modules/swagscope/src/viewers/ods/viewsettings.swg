#global internal
#global namespace Viewers.Ods

using Core

private struct CalcSheetView
{
    cursorRow:    u32 = Swag.U32.Max
    cursorColumn: u32 = Swag.U32.Max
    firstRow:     u32 = Swag.U32.Max
    firstColumn:  u32 = Swag.U32.Max
    split:        bool
}

private impl CalcSheetView
{
    mtd read(name, value: string)
    {
        let coordinate = catch StrConv.toU32(Latin1.trim(value)) orelse Swag.U32.Max
        switch name
        {
        case "CursorPositionX": .cursorColumn = coordinate
        case "CursorPositionY": .cursorRow = coordinate
        case "PositionLeft":    .firstColumn = coordinate
        case "PositionBottom":  .firstRow = coordinate
        case "HorizontalSplitMode", "VerticalSplitMode": .split = .split or coordinate != 0
        }
    }

    mtd const apply(sheet: *Xlsx.Sheet)
    {
        if .cursorRow < sheet.rowCount and .cursorColumn < sheet.columns.count
        {
            sheet.savedView.selection.active = {.cursorRow, .cursorColumn}
        }

        // An unsplit Calc sheet uses the bottom-left pane's stored origin.
        if not .split and (.firstRow != Swag.U32.Max or .firstColumn != Swag.U32.Max)
        {
            let row    = .firstRow == Swag.U32.Max ? 0 : .firstRow
            let column = .firstColumn == Swag.U32.Max ? 0 : .firstColumn
            if row < sheet.rowCount and column < sheet.columns.count
            {
                sheet.savedView.topLeft = {row, column}
            }
        }
    }
}

func readViewSettings(workbook: *Xlsx.Workbook, source: string)
{
    var scan        = Package.Scanner.create(source)
    var token:       Package.Token
    var item, value: String
    var view:        CalcSheetView
    var depth       = 0_u64
    var tablesDepth = Swag.U64.Max
    var sheetDepth  = Swag.U64.Max
    var sheetIndex  = Swag.U64.Max
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            depth += 1
            if token.isElement("config-item")
            {
                item = token.attribute("name") orelse ""
                value.clear()
            }
            else if token.isElement("config-item-map-named") and token.attribute("name") == "Tables"
            {
                tablesDepth = depth
            }
            else if tablesDepth != Swag.U64.Max and
                    depth == tablesDepth + 1 and
                    token.isElement("config-item-map-entry")
            {
                let name = token.attribute("name") orelse ""
                sheetDepth = depth
                sheetIndex = Swag.U64.Max
                view       = {}
                for ref sheet, index in workbook.sheets where sheet.name == name
                {
                    sheetIndex = index
                    break
                }
            }
        }
        else if token.kind == .Text and not item.isEmpty()
        {
            value += token.text
        }

        if token.kind == .End or token.empty
        {
            if token.isElement("config-item")
            {
                if item == "ActiveTable"
                {
                    for ref sheet, index in workbook.sheets where sheet.name == value
                    {
                        workbook.activeSheet = index
                    }
                }
                else if item == "ShowGrid"
                {
                    for ref sheet in workbook.sheets
                    {
                        sheet.showGridLines = value != "false"
                    }
                }
                else if sheetIndex != Swag.U64.Max and depth == sheetDepth + 1
                {
                    view.read(item, value)
                }

                item.clear()
            }

            if depth == sheetDepth
            {
                if sheetIndex != Swag.U64.Max
                {
                    view.apply(ref workbook.sheets[sheetIndex])
                }

                sheetDepth = Swag.U64.Max
                sheetIndex = Swag.U64.Max
            }

            if depth == tablesDepth
            {
                tablesDepth = Swag.U64.Max
            }

            depth -= 1
        }
    }
}
