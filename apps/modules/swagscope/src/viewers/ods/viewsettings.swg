#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Ods

using Core

private const BlankTailRows:    u32 = 1024
private const BlankTailColumns: u32 = 64
private const CalcColumnWidth:  f32 = 85     // Calc's default 0.889 in column at 96 dpi.

private const FreeSplitMode: u32 = 1     // Calc's free split mode.
private const FixedSplit:    u32 = 2     // Calc's frozen split mode.

private struct CalcSheetView
{
    cursorRow:       u32 = Swag.U32.Max
    cursorColumn:    u32 = Swag.U32.Max
    firstRow:        u32 = Swag.U32.Max     // Origin row of the bottom panes.
    firstColumn:     u32 = Swag.U32.Max     // Origin column of the left panes.
    rightColumn:     u32 = Swag.U32.Max     // Origin column of the right panes.
    topRow:          u32 = Swag.U32.Max
    horizontalMode:  u32
    verticalMode:    u32
    horizontalSplit: u32
    verticalSplit:   u32
    activePane:      u32     // Calc's split range: 0 top left, 1 top right, 2 bottom left, 3 bottom right.
    zoomType:        u32
    zoom:            u32 = 100
}

private impl CalcSheetView
{
    mtd read(name, value: string)
    {
        let coordinate = catch StrConv.toU32(Latin1.trim(value)) orelse Swag.U32.Max
        switch name
        {
        case "CursorPositionX":         .cursorColumn = coordinate
        case "CursorPositionY":         .cursorRow = coordinate
        case "PositionLeft":            .firstColumn = coordinate
        case "PositionBottom":          .firstRow = coordinate
        case "PositionRight":           .rightColumn = coordinate
        case "PositionTop":             .topRow = coordinate
        case "HorizontalSplitMode":     .horizontalMode = coordinate == Swag.U32.Max ? 0 : coordinate
        case "VerticalSplitMode":       .verticalMode = coordinate == Swag.U32.Max ? 0 : coordinate
        case "HorizontalSplitPosition": .horizontalSplit = coordinate == Swag.U32.Max ? 0 : coordinate
        case "VerticalSplitPosition":   .verticalSplit = coordinate == Swag.U32.Max ? 0 : coordinate
        case "ActiveSplitRange":        .activePane = coordinate == Swag.U32.Max ? 3 : coordinate
        case "ZoomType":                .zoomType = coordinate == Swag.U32.Max ? 0 : coordinate
        case "ZoomValue":               .zoom = coordinate == Swag.U32.Max ? 100 : Math.clamp(coordinate, Xlsx.MinSheetZoom, Xlsx.MaxSheetZoom)
        }
    }

    // The bars stay where Calc put them in pixels. The panes after a bar own the origin the grid
    // keeps as its scrolled position, so the saved top left cell is the bottom-right pane's. An
    // axis without a bar may be frozen, as Calc allows: its fixed rows or columns then lead every pane.
    mtd const applyFreeSplit(sheet: *Xlsx.Sheet, columns, rows, frozenColumns, frozenRows: bool)
    {
        let leftColumn  = frozenColumns or .firstColumn == Swag.U32.Max ? 0 : .firstColumn
        let rightColumn = columns or frozenColumns ? (.rightColumn == Swag.U32.Max ? 0 : .rightColumn) : leftColumn
        let topRow      = frozenRows ? 0 : (rows ? (.topRow == Swag.U32.Max ? 0 : .topRow) : (.firstRow == Swag.U32.Max ? 0 : .firstRow))
        let bottomRow   = .firstRow == Swag.U32.Max ? 0 : .firstRow
        if topRow >= sheet.rowCount or
           bottomRow >= sheet.rowCount or
           leftColumn >= sheet.columns.count or
           rightColumn >= sheet.columns.count
        {
            return
        }

        sheet.freeSplit = {
            x: columns ? cast(f32, .horizontalSplit) : 0,
            y: rows ? cast(f32, .verticalSplit) : 0,
            leftColumn: leftColumn,
            rightColumn: rightColumn,
            topRow: topRow,
            bottomRow: bottomRow,
            activeRight: not columns or (.activePane & 1) != 0,
            activeBottom: not rows or .activePane >= 2}
        sheet.savedView.topLeft = {bottomRow, rightColumn}
        sheet.frozenColumns     = frozenColumns ? .horizontalSplit : 0
        sheet.frozenRows        = frozenRows ? .verticalSplit : 0
    }

    mtd const apply(sheet: *Xlsx.Sheet)
    {
        // Calc keeps the cursor in the blank tail after the last populated row. The grid ends at
        // its row count, so a nearby saved position extends it with default-height blank rows.
        let inTail = .cursorRow != Swag.U32.Max and .cursorColumn != Swag.U32.Max
        if inTail and .cursorRow >= sheet.rowCount and .cursorRow - sheet.rowCount < BlankTailRows
        {
            sheet.rowCount = .cursorRow + 1
        }

        if inTail and
           .cursorColumn >= sheet.columns.count and
           .cursorColumn - sheet.columns.count < BlankTailColumns
        {
            while sheet.columns.count <= .cursorColumn
            {
                sheet.columns.add({width: CalcColumnWidth})
            }
        }

        // Calc zooms by a percentage (type 0); the optimal and page-fit zooms depend on its window.
        if not .zoomType
        {
            sheet.zoom = .zoom
        }

        if .cursorRow < sheet.rowCount and .cursorColumn < sheet.columns.count
        {
            sheet.savedView.selection.active = {.cursorRow, .cursorColumn}
        }

        // A free split gives each pane its own scroll origin. A frozen split keeps the rows and
        // columns before it fixed only when it starts at the sheet origin, where its position
        // counts them; the scrolled origin then belongs to the bottom-right pane.
        let frozenColumns = .horizontalMode == FixedSplit
        let frozenRows    = .verticalMode == FixedSplit
        let freeColumns   = .horizontalMode == FreeSplitMode and .horizontalSplit > 0
        let freeRows      = .verticalMode == FreeSplitMode and .verticalSplit > 0

        // A free split may sit beside a frozen one on the other axis when that one starts at the origin.
        let keptColumns = frozenColumns and
                          freeRows and
                          .horizontalSplit > 0 and
                          .horizontalSplit <= 255 and
                          (.firstColumn == 0 or .firstColumn == Swag.U32.Max)
        let keptRows = frozenRows and
                       freeColumns and
                       .verticalSplit > 0 and
                       .verticalSplit <= 256 and
                       (.topRow == 0 or .topRow == Swag.U32.Max)
        if (freeColumns or freeRows) and
           (not frozenColumns or keptColumns) and
           (not frozenRows or keptRows)
        {
            .applyFreeSplit(sheet, freeColumns, freeRows, keptColumns, keptRows)
            return
        }

        let free = (.horizontalMode != 0 and not frozenColumns) or
                   (.verticalMode != 0 and not frozenRows) or
                   (frozenColumns and not .horizontalSplit) or
                   (frozenRows and not .verticalSplit)
        let atOrigin = (not frozenColumns or (.firstColumn == 0 or .firstColumn == Swag.U32.Max)) and
                       (not frozenRows or (.topRow == 0 or .topRow == Swag.U32.Max))
        if free or not atOrigin
        {
            return
        }

        if frozenColumns and .horizontalSplit <= 255
        {
            sheet.frozenColumns = .horizontalSplit
        }

        if frozenRows and .verticalSplit <= 256
        {
            sheet.frozenRows = .verticalSplit
        }

        let originColumn = frozenColumns ? .rightColumn : .firstColumn
        if .firstRow != Swag.U32.Max or originColumn != Swag.U32.Max
        {
            let row    = .firstRow == Swag.U32.Max ? 0 : .firstRow
            let column = originColumn == Swag.U32.Max ? 0 : originColumn
            if row < sheet.rowCount and column < sheet.columns.count
            {
                sheet.savedView.topLeft = {row, column}
            }
        }
    }
}

// Returns the name of the sheet that opens, or an empty name when the settings leave it out.
func activeTableName(source: string)->String
{
    var scan   = Package.Scanner.create(source)
    var token:  Package.Token
    var result: String
    var inside = false
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            inside = not token.empty and
                     token.isElement("config-item") and
                     token.attribute("name") == "ActiveTable"
        }
        else if token.kind == .Text and inside
        {
            result += token.text
        }
        else if inside
        {
            return result
        }
    }

    return {}
}

func readViewSettings(workbook: *Xlsx.Workbook, source: string)
    where ends workbook.sheets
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
