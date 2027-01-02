#global internal
#global namespace Viewers.Pptx

using Core

private const TableRowLimit    = 64_u64
private const TableColumnLimit = 32_u64
private const TableCellLimit   = 2048_u64
private const TableOutputLimit = 32 * 1024 * 1024_u64

// A bounded static DrawingML table rendered as slide-sized HTML.
struct SlideTable
{
    html:               String
    readingHtml:        String     // The same table without canvas-relative lengths, for the text view.
    plainText:          String
    requiresSimplified: bool
    omittedImages:      u64
}

// One side of a cell, or one interior edge of a table style, in slide pixels.
private struct SlideTableBorder
{
    set:        bool     // The source authored this edge, even as no line.
    none:       bool
    fromRegion: bool     // A style region, not the whole table, supplied it.
    width:      f32
    color:      String
    dash:       String
}

// Left, right, top, bottom, interior horizontal and interior vertical edges.
private const BorderLeft    = 0_u64
private const BorderRight   = 1_u64
private const BorderTop     = 2_u64
private const BorderBottom  = 3_u64
private const BorderInsideH = 4_u64
private const BorderInsideV = 5_u64

private struct SlideTableBorders
{
    edges: [6] SlideTableBorder
}

private struct SlideTableStyleRegion
{
    fill:    String
    ink:     String
    bold:    bool
    hasBold: bool
    borders: SlideTableBorders
}

private func borderSide(token: *const Package.Token)->u64
{
    if token.isElement("left") or token.isElement("lnL")
    {
        return BorderLeft
    }

    if token.isElement("right") or token.isElement("lnR")
    {
        return BorderRight
    }

    if token.isElement("top") or token.isElement("lnT")
    {
        return BorderTop
    }

    if token.isElement("bottom") or token.isElement("lnB")
    {
        return BorderBottom
    }

    if token.isElement("insideH")
    {
        return BorderInsideH
    }

    if token.isElement("insideV")
    {
        return BorderInsideV
    }

    return Swag.U64.Max
}

// Reads the border elements of a cell (`lnL`, `lnR`, `lnT`, `lnB`) or of a table style region
// (`left` to `insideV`). A line without a color draws nothing, as in Impress.
private func readBorders(source: string, theme: *const SlideTheme)->SlideTableBorders
{
    var result: #returntype
    var scan       = Package.Scanner.create(source)
    var token:  Package.Token
    var side       = Swag.U64.Max
    var colorStart = Swag.U64.Max

    func width(edge: *SlideTableBorder, token: *const Package.Token)
    {
        if let value = token.attribute("w")
        {
            let emu = catch StrConv.toU64(value) orelse 12700
            edge.width = cast(f32, Math.min(emu, 20_000_000)) / 9525
            if not emu
            {
                edge.none = true
            }
        }
    }

    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            let index = borderSide(ref token)
            if index != Swag.U64.Max
            {
                side = index
                result.edges[index].set   = true
                result.edges[index].width = 12700.0_f32 / 9525
                width(ref result.edges[index], ref token)
                if token.empty
                {
                    result.edges[index].none = true
                    side = Swag.U64.Max
                }
            }
            else if side != Swag.U64.Max
            {
                if token.isElement("ln")
                {
                    width(ref result.edges[side], ref token)
                }
                else if token.isElement("noFill")
                {
                    result.edges[side].none = true
                }
                else if token.isElement("prstDash")
                {
                    result.edges[side].dash = String.from(token.attribute("val") orelse "")
                }
                else if (token.isElement("solidFill") or token.isElement("lnRef")) and not token.empty
                {
                    colorStart = scan.offset
                    if token.isElement("lnRef")
                    {
                        result.edges[side].width = 1
                    }
                }
            }
        }
        else if token.kind == .End and side != Swag.U64.Max
        {
            if (token.isElement("solidFill") or token.isElement("lnRef")) and colorStart != Swag.U64.Max
            {
                result.edges[side].color = theme.transformedColor(source[colorStart until scan.offset], linearTintShade: true)
                colorStart = Swag.U64.Max
            }
            else if borderSide(ref token) == side
            {
                side = Swag.U64.Max
            }
        }
    }

    return result
}

// The first font size written on a run or paragraph end of a cell, in points times 100.
private func firstFontSize(source: string)->u32
{
    var scan = Package.Scanner.create(source)
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start and (token.isElement("rPr") or token.isElement("endParaRPr"))
        {
            let size = catch StrConv.toU32(token.attribute("sz") orelse "") orelse 0
            if size
            {
                return size
            }
        }
    }

    return 0
}

private struct SlideTableCell
{
    row:        u64
    column:     u64
    rowSpan:    u64
    columnSpan: u64
    body:       String     // The markup on the slide canvas.
    readingBody: String    // The same without canvas-relative paragraph spacing, for the text view.
    fill:       String
    borders:    SlideTableBorders
    insets:     [4] f32     // Left, right, top and bottom padding in slide pixels.
    anchor:     String
    fontSize:   u32     // Points times 100 of the first run, or zero for the shape default.
}

private struct SlideTableStyle
{
    whole:           SlideTableStyleRegion
    firstRow:        SlideTableStyleRegion
    lastRow:         SlideTableStyleRegion
    firstColumn:     SlideTableStyleRegion
    lastColumn:      SlideTableStyleRegion
    bands:           [2] SlideTableStyleRegion
    verticalBands:   [2] SlideTableStyleRegion
    defined:         bool     // The document's style list defines the table's style.
    firstRowEnabled: bool
    lastRowEnabled:  bool
    firstColEnabled: bool
    lastColEnabled:  bool
    bandRowEnabled:  bool
    bandColEnabled:  bool
}

private impl SlideTableStyle
{
    // Cell borders and font references can contain colors of their own. Read cell paint
    // only from the selected region's direct fill and text style.
    mtd read(source, id: string, theme: *const SlideTheme) fail
    {
        var scan      = Package.Scanner.create(source)
        var token:  Package.Token
        var region: maybe *SlideTableStyleRegion
        var depth     = 0
        var inText    = false
        var inCell    = false
        var inFill    = false
        var fillStart = Swag.U64.Max
        var edgeStart = Swag.U64.Max
        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                if depth == 0
                {
                    if token.isElement("tblStyle") and
                       token.attribute("styleId") == id and
                       not token.empty
                    {
                        depth    = 1
                        .defined = true
                    }

                    continue
                }

                if depth == 1
                {
                    region = null
                    if token.isElement("wholeTbl")
                    {
                        region = ref .whole
                    }
                    else if token.isElement("firstRow")
                    {
                        region = ref .firstRow
                    }
                    else if token.isElement("lastRow")
                    {
                        region = ref .lastRow
                    }
                    else if token.isElement("firstCol")
                    {
                        region = ref .firstColumn
                    }
                    else if token.isElement("lastCol")
                    {
                        region = ref .lastColumn
                    }
                    else if token.isElement("band1H")
                    {
                        region = ref .bands[0]
                    }
                    else if token.isElement("band2H")
                    {
                        region = ref .bands[1]
                    }
                    else if token.isElement("band1V")
                    {
                        region = ref .verticalBands[0]
                    }
                    else if token.isElement("band2V")
                    {
                        region = ref .verticalBands[1]
                    }
                }
                else if region and depth == 2
                {
                    inText = token.isElement("tcTxStyle") and not token.empty
                    inCell = token.isElement("tcStyle") and not token.empty
                    let bold = token.attribute("b")
                    if token.isElement("tcTxStyle") and bold
                    {
                        region.bold    = bold == "on" or bold == "1" or bold == "true"
                        region.hasBold = true
                    }
                }
                else if region and depth == 3
                {
                    if inCell
                    {
                        inFill = token.isElement("fill") and not token.empty
                        if token.isElement("tcBdr") and not token.empty
                        {
                            edgeStart = scan.offset
                        }
                    }
                    else if inText and (token.isElement("schemeClr") or token.isElement("srgbClr"))
                    {
                        let value = token.attribute("val") orelse ""
                        let color = token.isElement("schemeClr") ? theme.color(value) : String.from(value)
                        if Package.isRgbHex(color)
                        {
                            region.ink = color
                        }
                    }
                }
                else if depth == 4 and inFill and token.isElement("solidFill") and not token.empty
                {
                    fillStart = scan.offset
                }

                depth += token.empty ? 0 : 1
            }
            else if token.kind == .End and depth
            {
                depth -= 1
                if region and depth == 4 and fillStart != Swag.U64.Max
                {
                    region.fill = theme.transformedColor(source[fillStart until scan.offset], linearTintShade: true)
                    fillStart   = Swag.U64.Max
                }
                else if depth == 3
                {
                    inFill = false
                    if region and edgeStart != Swag.U64.Max
                    {
                        region.borders = readBorders(source[edgeStart until scan.offset], theme)
                        edgeStart      = Swag.U64.Max
                    }
                }
                else if depth == 2
                {
                    inText, inCell = false
                }
                else if depth == 1
                {
                    region = null
                }
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }
    }

    // Supplies the Medium Style 2 accent family that PowerPoint and python-pptx name by GUID without
    // writing it to `tableStyles.xml`: an accent header and first column, bands in 40% and
    // 20% tints of the accent, and white cell edges.
    mtd applyBuiltIn(id: string, theme: *const SlideTheme)->bool
    {
        let accents        = ["{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}", "{21E4AEA4-8DFA-4A89-87EB-49C32662AFE0}", "{F5AB1C69-6EDB-4FF4-983F-18BD219EF322}", "{00A15C55-8517-42AA-B614-E9B94910E393}", "{7DF18680-E054-41AD-8BC1-D1AEF772440D}", "{93296810-A885-4BE3-A3E7-6D5BEEA58F35}", "{073A0DAA-6AF3-43AB-8588-CEC1D06C72B9}"]
        let names          = ["accent1", "accent2", "accent3", "accent4", "accent5", "accent6", "dk1"]
        var scheme: string = ""
        for guid, index in accents where guid == id
        {
            scheme = names[index]
        }

        if not scheme.count
        {
            return false
        }

        let accent = theme.color(scheme)
        let white  = theme.color("lt1")
        if not Package.isRgbHex(accent) or not Package.isRgbHex(white)
        {
            return false
        }

        .whole.fill       = theme.transformedColor(Format.toString("<a:schemeClr val=\"%\"><a:tint val=\"20000\"/></a:schemeClr>", scheme), linearTintShade: true)
        .whole.ink        = theme.color("dk1")
        .bands[0].fill    = theme.transformedColor(Format.toString("<a:schemeClr val=\"%\"><a:tint val=\"40000\"/></a:schemeClr>", scheme), linearTintShade: true)
        .bands[1].fill    = .whole.fill
        .verticalBands[0] = .bands[0]
        .verticalBands[1] = .bands[1]
        .firstRow.fill    = accent
        .firstRow.ink     = white
        .firstRow.bold    = true
        .firstRow.hasBold = true
        .firstColumn      = .firstRow
        .lastRow          = .firstRow
        .lastColumn       = .firstRow
        for ref edge in .whole.borders.edges
        {
            edge.set   = true
            edge.width = 12700.0_f32 / 9525
            edge.color = String.from(white)
        }

        return true
    }

    // Impress draws a table that has no style as a thin black grid.
    mtd applyPlain()
    {
        for ref edge in .whole.borders.edges
        {
            edge.set   = true
            edge.width = 1
            edge.color = "000000"
        }
    }

    // The region at `index` when it covers one cell, with the lowest precedence first. Impress lets
    // a column region win over a row region, and a vertical band over a horizontal one.
    mtd const regionAt(index, row, column, rows, columns: u64)->maybe *const SlideTableStyleRegion
    {
        let body    = cast(u64, .firstRowEnabled)
        let bodyCol = cast(u64, .firstColEnabled)
        switch index
        {
        case 0:
            return ref .whole

        case 1:
            if .bandRowEnabled and row >= body and not (.lastRowEnabled and row + 1 == rows)
            {
                return ref .bands[(row - body) % 2]
            }

        case 2:
            if .bandColEnabled and column >= bodyCol and not (.lastColEnabled and column + 1 == columns)
            {
                return ref .verticalBands[(column - bodyCol) % 2]
            }

        case 3:
            if .firstRowEnabled and row == 0
            {
                return ref .firstRow
            }

        case 4:
            if .lastRowEnabled and row + 1 == rows
            {
                return ref .lastRow
            }

        case 5:
            if .firstColEnabled and column == 0
            {
                return ref .firstColumn
            }

        default:
            if .lastColEnabled and column + 1 == columns
            {
                return ref .lastColumn
            }
        }

        return null
    }

    // The edge a style asks for on one side of a cell: the whole table supplies outer and interior
    // lines, and a region replaces them on its own cells.
    mtd const border(row, column, rowSpan, columnSpan, rows, columns, side: u64)->SlideTableBorder
    {
        let horizontal = side == BorderLeft or side == BorderRight
        var outer      = false
        switch side
        {
        case BorderLeft:  outer = column == 0
        case BorderRight: outer = column + columnSpan >= columns
        case BorderTop:   outer = row == 0
        default:          outer = row + rowSpan >= rows
        }

        let inside = horizontal ? BorderInsideV : BorderInsideH
        var result = .whole.borders.edges[outer ? side : inside]
        for index in 1 until 7
        {
            let region = .regionAt(index, row, column, rows, columns)
            if not region
            {
                continue
            }

            if region.borders.edges[side].set
            {
                result = region.borders.edges[side]
                result.fromRegion = true
            }
            else if not outer and region.borders.edges[inside].set
            {
                result = region.borders.edges[inside]
                result.fromRegion = true
            }
        }

        return result
    }

    // Paint of one cell. A direct fill wins over every region.
    mtd const appendPaint(output: *String, row, column, rows, columns: u64, directFill: string)
    {
        var fill: string = ""
        var ink:  string = ""
        var bold         = false
        for index in 0 until 7
        {
            let region = .regionAt(index, row, column, rows, columns)
            if not region
            {
                continue
            }

            if not region.fill.isEmpty()
            {
                fill = region.fill.toString()
            }

            if not region.ink.isEmpty()
            {
                ink = region.ink.toString()
            }

            if region.hasBold
            {
                bold = region.bold
            }
        }

        if directFill.count
        {
            fill = directFill
        }

        if fill.count
        {
            deref output += Format.toString("background-color:#%;", fill)
        }

        if ink.count
        {
            deref output += Format.toString("color:#%;", ink)
        }

        if bold
        {
            deref output += "font-weight:bold;"
        }
    }
}

// The line that two touching cells share. An authored line wins over the style, a thicker one over
// a thinner one, and the later cell on a tie.
private func resolveEdge(cells: *const Array!{SlideTableCell},
                         grid: *const Array!{u32},
                         style: *const SlideTableStyle,
                         rows,
                         columns,
                         index,
                         side: u64)->SlideTableBorder
{
    let cell  = ref cells[index]
    var other = Swag.U32.Max
    switch side
    {
    case BorderLeft:
        if cell.column
        {
            other = grid[cell.row * columns + cell.column - 1]
        }

    case BorderRight:
        if cell.column + cell.columnSpan < columns
        {
            other = grid[cell.row * columns + cell.column + cell.columnSpan]
        }

    case BorderTop:
        if cell.row
        {
            other = grid[(cell.row - 1) * columns + cell.column]
        }

    default:
        if cell.row + cell.rowSpan < rows
        {
            other = grid[(cell.row + cell.rowSpan) * columns + cell.column]
        }
    }

    let opposite = side ^ 1
    let own      = cell.borders.edges[side]
    var neighbor: SlideTableBorder
    if other != Swag.U32.Max and other != cast(u32, index)
    {
        neighbor = cells[other].borders.edges[opposite]
    }

    if own.set and neighbor.set
    {
        let later      = side == BorderRight or side == BorderBottom
        let ownWidth   = own.none ? 0.0_f32 : own.width
        let otherWidth = neighbor.none ? 0.0_f32 : neighbor.width
        if ownWidth > otherWidth or (ownWidth == otherWidth and not later)
        {
            return own
        }

        return neighbor
    }

    if own.set
    {
        return own
    }

    if neighbor.set
    {
        return neighbor
    }

    var result = style.border(cell.row, cell.column, cell.rowSpan, cell.columnSpan, rows, columns, side)
    if other != Swag.U32.Max and other != cast(u32, index) and not result.fromRegion
    {
        let across = ref cells[other]
        let edge   = style.border(across.row, across.column, across.rowSpan, across.columnSpan, rows, columns, opposite)
        if edge.fromRegion
        {
            result = edge
        }
    }

    return result
}

private func appendBorder(output: *String, name: string, edge: *const SlideTableBorder, pageWidth: f32)
{
    if not edge.set or edge.none or edge.color.isEmpty() or edge.width <= 0
    {
        deref output += Format.toString("border-%:0;", name)
        return
    }

    var kind = "solid"
    let dash = edge.dash.toString()
    if dash == "dot" or dash == "sysDot"
    {
        kind = "dotted"
    }
    else if dash.count and dash != "solid"
    {
        kind = "dashed"
    }

    if edge.width < 1.5 or pageWidth <= 0
    {
        deref output += Format.toString("border-%:1px % #%;", name, kind, edge.color)
    }
    else
    {
        deref output += Format.toString("border-%:%{f4}vw % #%;", name, edge.width / pageWidth * 100, kind, edge.color)
    }
}

// Writes each row's cells, giving a shared line to the cell on its right or below it.
private func renderCells(result: *String,
                         rowOpen: *const Array!{String},
                         rowHeights: *const Array!{u64},
                         cells: *const Array!{SlideTableCell},
                         style: *const SlideTableStyle,
                         columnCount: u64,
                         pageWidth: f32)
{
    let rows    = rowOpen.count
    var columns = columnCount
    for cell in cells
    {
        columns = Math.max(columns, cell.column + cell.columnSpan)
    }

    var grid: Array!{u32}
    grid.resize(rows * columns)
    for index in 0 until grid.count
    {
        grid[index] = Swag.U32.Max
    }

    for cell, index in cells
    {
        for r in 0 until cell.rowSpan where cell.row + r < rows
        {
            for c in 0 until cell.columnSpan where cell.column + c < columns
            {
                grid[(cell.row + r) * columns + cell.column + c] = cast(u32, index)
            }
        }
    }

    var next = 0_u64
    for row in 0 until rows
    {
        deref result += rowOpen[row]
        while next < cells.count and cells[next].row == row
        {
            let cell = ref cells[next]
            deref result += "<td"
            if cell.columnSpan > 1
            {
                deref result += Format.toString(" colspan=\"%\"", cell.columnSpan)
            }

            if cell.rowSpan > 1
            {
                deref result += Format.toString(" rowspan=\"%\"", cell.rowSpan)
            }

            deref result += " style=\"overflow:hidden;overflow-wrap:anywhere;"
            if cell.column == 0
            {
                let edge = resolveEdge(cells, ref grid, style, rows, columns, next, BorderLeft)
                appendBorder(result, "left", ref edge, pageWidth)
            }
            else
            {
                deref result += "border-left:0;"
            }

            if cell.row == 0
            {
                let edge = resolveEdge(cells, ref grid, style, rows, columns, next, BorderTop)
                appendBorder(result, "top", ref edge, pageWidth)
            }
            else
            {
                deref result += "border-top:0;"
            }

            let right = resolveEdge(cells, ref grid, style, rows, columns, next, BorderRight)
            appendBorder(result, "right", ref right, pageWidth)
            let bottom = resolveEdge(cells, ref grid, style, rows, columns, next, BorderBottom)
            appendBorder(result, "bottom", ref bottom, pageWidth)
            if pageWidth <= 0
            {
                deref result += "padding:4px 8px;"
            }
            else
            {
                // A row is at least as tall as authored; a taller text grows it.
                var emu = 0_u64
                for offset in 0 until cell.rowSpan where cell.row + offset < rowHeights.count
                {
                    emu += rowHeights[cell.row + offset]
                }

                deref result += Format.toString("box-sizing:border-box;min-height:%{f4}vw;", cast(f32, emu) / 9525 / pageWidth * 100)
                deref result += Format.toString("padding:%{f4}vw %{f4}vw %{f4}vw %{f4}vw;",
                                                cell.insets[2] / pageWidth * 100,
                                                cell.insets[1] / pageWidth * 100,
                                                cell.insets[3] / pageWidth * 100,
                                                cell.insets[0] / pageWidth * 100)
                if cell.fontSize
                {
                    deref result += Format.toString("font-size:%{f4}vw;", cast(f32, Math.clamp(cell.fontSize, 100_u32, 40000)) / 100 * 96 / 72 / pageWidth * 100)
                }
            }

            if cell.anchor.toString() == "ctr"
            {
                deref result += "vertical-align:middle;"
            }
            else if cell.anchor.toString() == "b"
            {
                deref result += "vertical-align:bottom;"
            }
            else
            {
                deref result += "vertical-align:top;"
            }

            style.appendPaint(result, cell.row, cell.column, rows, columns, cell.fill.toString())
            deref result += "\">"
            deref result += pageWidth <= 0 ? cell.readingBody : cell.body
            deref result += "</td>"
            next         += 1
        }

        deref result += "</tr>"
    }
}

impl SlideTable
{
    func parse(source: string, theme: *const SlideTheme, pageWidth: f32, styleSource: string = "", images: maybe *Package.ImageCatalog = null)->SlideTable fail
    {
        var result:               #returntype
        var scan                     = Package.Scanner.create(source)
        var token:                Package.Token
        var sawTable                 = false
        var inTable                  = false
        var rowStart                 = Swag.U64.Max
        var rowCount                 = 0_u64
        var rowCells                 = 0_u64
        var rowColumns               = 0_u64
        var cellStart                = Swag.U64.Max
        var cellColumnSpan           = 1_u64
        var cellRowSpan              = 1_u64
        var cellVerticalContinue     = false
        var inferredVerticalContinue = false
        var cellStartColumn          = 0_u64
        var nextColumn               = 0_u64
        var inCellProperties         = false
        var rowHeights:           Array!{u64}
        var totalRowHeight           = 0_u64
        var tableStyleId:         String
        var readingStyleId           = false
        var selectedStyle:        SlideTableStyle
        var columnWidths:         Array!{u64}
        var authoredColumnWidths: Array!{u64}
        var totalAuthoredColumnWidth = 0_u64
        var frameWidth               = 0_u64
        var coveredRows:          Array!{u64}
        var cells:                Array!{SlideTableCell}
        var rowOpen:              Array!{String}
        var tableHead:            String
        var cellHorizontalMerge      = false
        var cellInsets:           [4] f32
        var cellAnchor:           String
        for _ in TableColumnLimit
        {
            coveredRows.add(0)
        }

        // DrawingML row heights are authored in EMUs and must be retained for tables
        // whose rows intentionally fill only part of their graphic-frame bounds.
        var heightScan       = Package.Scanner.create(source)
        var heightToken: Package.Token
        var inHeightTable    = false
        var inFrameTransform = false
        while heightScan.next(ref heightToken)
        {
            if heightToken.kind == .Start and heightToken.isElement("xfrm")
            {
                inFrameTransform = not heightToken.empty
            }
            else if inFrameTransform and
                    heightToken.kind == .Start and
                    heightToken.isElement("ext") and
                    not frameWidth
            {
                frameWidth = catch StrConv.toU64(heightToken.attribute("cx") orelse "") orelse 0
            }
            else if heightToken.kind == .End and heightToken.isElement("xfrm")
            {
                inFrameTransform = false
            }
            else if heightToken.kind == .Start and heightToken.isElement("tbl")
            {
                inHeightTable = not heightToken.empty
            }
            else if inHeightTable and heightToken.kind == .Start and heightToken.isElement("tblPr")
            {
                selectedStyle.firstRowEnabled = heightToken.attribute("firstRow") == "1" or heightToken.attribute("firstRow") == "true"
                selectedStyle.firstColEnabled = heightToken.attribute("firstCol") == "1" or heightToken.attribute("firstCol") == "true"
                selectedStyle.bandRowEnabled  = heightToken.attribute("bandRow") == "1" or heightToken.attribute("bandRow") == "true"
                selectedStyle.lastRowEnabled  = heightToken.attribute("lastRow") == "1" or heightToken.attribute("lastRow") == "true"
                selectedStyle.lastColEnabled  = heightToken.attribute("lastCol") == "1" or heightToken.attribute("lastCol") == "true"
                selectedStyle.bandColEnabled  = heightToken.attribute("bandCol") == "1" or heightToken.attribute("bandCol") == "true"
            }
            else if inHeightTable and heightToken.kind == .Start and heightToken.isElement("tableStyleId")
            {
                tableStyleId.clear()
                readingStyleId = not heightToken.empty
            }
            else if inHeightTable and readingStyleId and heightToken.kind == .Text
            {
                tableStyleId += heightToken.text
            }
            else if inHeightTable and heightToken.kind == .End and heightToken.isElement("tableStyleId")
            {
                readingStyleId = false
            }
            else if inHeightTable and heightToken.kind == .Start and heightToken.isElement("tr")
            {
                if rowHeights.count == TableRowLimit
                {
                    fail Errors.OverflowError{texts().err_TooLarge}
                }

                let rowHeight = catch StrConv.toU64(heightToken.attribute("h") orelse "") orelse 0
                if not rowHeight or rowHeight > 100_000_000
                {
                    rowHeights.add(1)
                    totalRowHeight += 1
                }
                else
                {
                    rowHeights.add(rowHeight)
                    totalRowHeight += rowHeight
                }
            }
            else if inHeightTable and heightToken.kind == .Start and heightToken.isElement("gridCol")
            {
                if authoredColumnWidths.count == TableColumnLimit
                {
                    fail Errors.OverflowError{texts().err_TooLarge}
                }

                let width = catch StrConv.toU64(heightToken.attribute("w") orelse "") orelse 0
                if width and width <= 100_000_000
                {
                    authoredColumnWidths.add(width)
                    totalAuthoredColumnWidth += width
                }
                else
                {
                    result.requiresSimplified = true
                }
            }
            else if heightToken.kind == .End and heightToken.isElement("tbl")
            {
                inHeightTable = false
            }
        }

        if heightScan.damaged or rowHeights.count != 0 and not totalRowHeight
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        if not tableStyleId.isEmpty() and styleSource.count
        {
            try selectedStyle.read(styleSource, tableStyleId, theme)
        }

        // Impress resolves a built-in GUID only when the package carries a style list part.
        var knownStyle = selectedStyle.defined
        if not tableStyleId.isEmpty() and styleSource.count and not selectedStyle.defined
        {
            knownStyle = selectedStyle.applyBuiltIn(tableStyleId, theme)
        }

        if not knownStyle
        {
            selectedStyle.applyPlain()
        }

        func cellFill(source: string, theme: *const SlideTheme)->String fail
        {
            var result:    String
            var cellScan     = Package.Scanner.create(source)
            var cellToken: Package.Token
            var inProperties = false
            var inFill       = false
            var inColor      = false
            var level        = 0
            while cellScan.next(ref cellToken)
            {
                if cellToken.kind == .Start
                {
                    if cellToken.isElement("tcPr")
                    {
                        inProperties = not cellToken.empty
                        level        = 1
                        continue
                    }

                    // Borders hold fills of their own: only a direct child of the cell properties paints the cell.
                    if inProperties and cellToken.isElement("solidFill") and level == 1
                    {
                        inFill = not cellToken.empty
                    }
                    else if inFill and (cellToken.isElement("srgbClr") or cellToken.isElement("schemeClr"))
                    {
                        let value = cellToken.attribute("val") orelse ""
                        let color = cellToken.isElement("schemeClr") ? theme.color(value) : String.from(value)
                        if Package.isRgbHex(color)
                        {
                            result = color
                        }

                        inColor = not cellToken.empty
                    }
                    else if inColor and (cellToken.isElement("tint") or cellToken.isElement("shade"))
                    {
                        result = theme.transformColorElement(result, ref cellToken)
                    }

                    if inProperties and not cellToken.empty
                    {
                        level += 1
                    }
                }
                else if cellToken.kind == .End and inProperties
                {
                    level -= 1
                    if level == 0
                    {
                        inProperties = false
                    }
                    else if level == 1 and cellToken.isElement("solidFill")
                    {
                        inFill = false
                    }
                    else if cellToken.isElement("srgbClr") or cellToken.isElement("schemeClr")
                    {
                        inColor = false
                    }
                }
            }

            if cellScan.damaged
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            return result
        }

        func cellImage(source: string, images: maybe *Package.ImageCatalog, widthPercent: f32)->String
        {
            if not images
            {
                return {}
            }

            var imageScan        = Package.Scanner.create(source)
            var imageToken: Package.Token
            var inCellProperties = false
            var inBlipFill       = false
            var imageId:    String
            while imageScan.next(ref imageToken)
            {
                if imageToken.kind == .Start and imageToken.isElement("tcPr")
                {
                    inCellProperties = not imageToken.empty
                }
                else if inCellProperties and imageToken.kind == .Start and imageToken.isElement("blipFill")
                {
                    inBlipFill = not imageToken.empty
                }
                else if inBlipFill and imageToken.kind == .Start and imageToken.isElement("blip")
                {
                    imageId = imageToken.attribute("r:embed") orelse ""
                    break
                }
                else if imageToken.kind == .End and imageToken.isElement("tcPr")
                {
                    inCellProperties = false
                }
                else if imageToken.kind == .End and imageToken.isElement("blipFill")
                {
                    inBlipFill = false
                }
            }

            if not imageId.count
            {
                return {}
            }

            var result = images.html(imageId, 0, 0, "")
            if widthPercent > 0
            {
                result.replace("max-width:100%;height:auto",
                               Format.toString("display:block;width:%{f4}vw;height:auto;max-width:none;object-fit:contain", widthPercent))
            }

            return result
        }

        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                if token.isElement("tbl")
                {
                    sawTable  = true
                    inTable   = not token.empty
                    tableHead = "<table style=\"width:100%;border-collapse:collapse;table-layout:fixed\">"
                    if authoredColumnWidths.count and totalAuthoredColumnWidth
                    {
                        tableHead += "<colgroup>"
                        for index in 0 until authoredColumnWidths.count
                        {
                            tableHead += Format.toString("<col style=\"width:%{f4}%%\">", cast(f32, authoredColumnWidths[index]) / totalAuthoredColumnWidth * 100)
                        }

                        tableHead += "</colgroup>"
                    }

                    tableHead += "<tbody>"
                }
                else if inTable and token.isElement("tr")
                {
                    if rowCount == TableRowLimit
                    {
                        fail Errors.OverflowError{texts().err_TooLarge}
                    }

                    rowStart   = scan.offset
                    rowCells   = 0
                    rowColumns = 0
                    nextColumn = 0
                    if rowCount
                    {
                        result.plainText += "\n"
                    }

                    let rowHeight = rowHeights[rowCount]
                    rowOpen.add(Format.toString("<tr style=\"height:%{f4}%%\">", cast(f32, rowHeight) / totalRowHeight * 100))
                }
                else if inTable and token.isElement("gridCol")
                {
                    if columnWidths.count == TableColumnLimit
                    {
                        fail Errors.OverflowError{texts().err_TooLarge}
                    }

                    let width = catch StrConv.toU64(token.attribute("w") orelse "") orelse 0
                    if width and width <= 100_000_000
                    {
                        columnWidths.add(width)
                    }
                    else
                    {
                        result.requiresSimplified = true
                    }
                }
                else if inTable and token.isElement("tc")
                {
                    rowCells += 1
                    if rowCells > TableColumnLimit or rowCount * TableColumnLimit + rowCells > TableCellLimit
                    {
                        fail Errors.OverflowError{texts().err_TooLarge}
                    }

                    cellColumnSpan           = 1
                    cellRowSpan              = 1
                    cellVerticalContinue     = false
                    cellHorizontalMerge      = false
                    inferredVerticalContinue = false
                    cellStartColumn          = nextColumn
                    cellInsets[0]            = 91440.0_f32 / 9525
                    cellInsets[1]            = 91440.0_f32 / 9525
                    cellInsets[2]            = 45720.0_f32 / 9525
                    cellInsets[3]            = 45720.0_f32 / 9525
                    cellAnchor.clear()

                    // The merge attributes belong to the cell itself.
                    let cellGridSpan = catch StrConv.toU64(token.attribute("gridSpan") orelse "") orelse 1
                    let cellSpan     = catch StrConv.toU64(token.attribute("rowSpan") orelse "") orelse 1
                    if cellGridSpan > 1 and cellGridSpan <= TableColumnLimit
                    {
                        cellColumnSpan = cellGridSpan
                    }
                    else if cellGridSpan != 1
                    {
                        result.requiresSimplified = true
                    }

                    if cellSpan > 1 and cellSpan <= TableRowLimit
                    {
                        cellRowSpan = cellSpan
                    }
                    else if cellSpan != 1
                    {
                        result.requiresSimplified = true
                    }

                    let cellVMerge = token.attribute("vMerge")
                    let cellHMerge = token.attribute("hMerge")
                    if cellVMerge != null and
                       (cellVMerge orelse "") != "0" and
                       (cellVMerge orelse "") != "false" and
                       (cellVMerge orelse "") != "off"
                    {
                        cellVerticalContinue = true
                    }

                    if cellHMerge != null and
                       (cellHMerge orelse "") != "0" and
                       (cellHMerge orelse "") != "false" and
                       (cellHMerge orelse "") != "off"
                    {
                        cellHorizontalMerge = true
                    }

                    if rowCells > 1 and not cellHorizontalMerge
                    {
                        result.plainText += "\t"
                    }

                    cellStart = scan.offset
                }
                else if inTable and token.isElement("tcPr")
                {
                    inCellProperties = not token.empty

                    func inset(token: *const Package.Token, name: string, fallback: f32)->f32
                    {
                        if let value = token.attribute(name)
                        {
                            let emu = catch StrConv.toU64(value) orelse 0
                            return cast(f32, Math.min(emu, 20_000_000)) / 9525
                        }

                        return fallback
                    }

                    cellInsets[0] = inset(ref token, "marL", cellInsets[0])
                    cellInsets[1] = inset(ref token, "marR", cellInsets[1])
                    cellInsets[2] = inset(ref token, "marT", cellInsets[2])
                    cellInsets[3] = inset(ref token, "marB", cellInsets[3])
                    if let anchor = token.attribute("anchor")
                    {
                        cellAnchor = String.from(anchor)
                    }

                    let gridSpan        = catch StrConv.toU64(token.attribute("gridSpan") orelse "") orelse 1
                    let rowSpan         = catch StrConv.toU64(token.attribute("rowSpan") orelse "") orelse 1
                    let verticalMerge   = token.attribute("vMerge")
                    let horizontalMerge = token.attribute("hMerge")
                    if gridSpan > 1 and gridSpan <= TableColumnLimit
                    {
                        cellColumnSpan = gridSpan
                    }
                    else if gridSpan != 1
                    {
                        result.requiresSimplified = true
                    }

                    if rowSpan > 1 and rowSpan <= TableRowLimit
                    {
                        cellRowSpan = rowSpan
                    }
                    else if rowSpan != 1
                    {
                        result.requiresSimplified = true
                    }

                    if verticalMerge != null
                    {
                        let value = verticalMerge orelse ""
                        if value != "0" and value != "false" and value != "off"
                        {
                            cellVerticalContinue = true
                        }
                    }

                    if horizontalMerge != null
                    {
                        let value = horizontalMerge orelse ""
                        if value != "0" and value != "false" and value != "off"
                        {
                            result.requiresSimplified = true
                        }
                    }
                }
                else if inTable and inCellProperties and token.isElement("gridSpan")
                {
                    let span = catch StrConv.toU64(token.attribute("val") orelse "") orelse 0
                    if span == 0 or span > TableColumnLimit
                    {
                        result.requiresSimplified = true
                    }
                    else
                    {
                        cellColumnSpan = span
                    }
                }
                else if inTable and inCellProperties and token.isElement("rowSpan")
                {
                    let span = catch StrConv.toU64(token.attribute("val") orelse "") orelse 0
                    if span < 2 or span > TableRowLimit
                    {
                        result.requiresSimplified = true
                    }
                    else
                    {
                        cellRowSpan = span
                    }
                }
                else if inTable and inCellProperties and token.isElement("vMerge")
                {
                    let value = token.attribute("val") orelse "1"
                    if value == "1" or value == "true"
                    {
                        cellVerticalContinue = true
                    }
                    else if value != "0" and value != "false" and value != "off"
                    {
                        result.requiresSimplified = true
                    }
                }
                else if inTable and
                        token.isElement("hMerge")
                {
                    result.requiresSimplified = true
                }
            }

            if token.kind == .End or (token.kind == .Start and token.empty and token.isElement("tc"))
            {
                if token.isElement("tcPr")
                {
                    inCellProperties = false
                }

                if token.isElement("tc") and
                   cellStart != Swag.U64.Max and
                   cellHorizontalMerge and
                   not cellVerticalContinue
                {
                    // The span that starts the merge already covers this cell.
                    cellStart = Swag.U64.Max
                }
                else if token.isElement("tc") and cellStart != Swag.U64.Max
                {
                    let cellSource = source[cellStart until scan.offset]
                    var fallbackImages: Package.ImageCatalog
                    var cellText:       SlideText
                    if images
                    {
                        cellText = try SlideText.parse(cellSource, images, theme, pageWidth)
                    }
                    else
                    {
                        cellText = try SlideText.parse(cellSource, ref fallbackImages, theme, pageWidth)
                    }

                    result.requiresSimplified = result.requiresSimplified or cellText.requiresSimplified

                    // The canvas spaces the paragraphs of a cell as the slide does; the text view keeps its own rhythm.
                    var canvasText = cellText.html
                    if pageWidth > 0 and
                       (Utf8.contains(cellSource, "spcBef") or Utf8.contains(cellSource, "spcAft") or Utf8.contains(cellSource, "lnSpc"))
                    {
                        let catalog = images orelse ref fallbackImages
                        let spaced  = try SlideText.parse(cellSource, catalog, theme, pageWidth, spaced: true)
                        canvasText = spaced.html
                    }

                    var cellPlainText = cellText.plainText
                    cellPlainText.trim()
                    let fill = try cellFill(cellSource, theme)
                    var imageWidthPercent = 0.0_f32
                    if frameWidth and
                       pageWidth > 0 and
                       cellStartColumn < authoredColumnWidths.count and
                       totalAuthoredColumnWidth
                    {
                        imageWidthPercent = cast(f32, frameWidth) / 9525 * cast(f32, authoredColumnWidths[cellStartColumn]) /
                                            cast(f32, totalAuthoredColumnWidth) / pageWidth * 100
                    }

                    let image = cellImage(cellSource, images, imageWidthPercent)
                    if not cellVerticalContinue and
                       nextColumn < TableColumnLimit and
                       coveredRows[nextColumn] and
                       cellPlainText.isEmpty()
                    {
                        inferredVerticalContinue = true
                        cellVerticalContinue     = true
                    }

                    if cellVerticalContinue
                    {
                        while nextColumn < TableColumnLimit and coveredRows[nextColumn] == 0
                        {
                            nextColumn += 1
                        }

                        if nextColumn == TableColumnLimit
                        {
                            result.requiresSimplified = true
                            cellVerticalContinue      = false
                            nextColumn = cellStartColumn
                        }
                    }

                    if not cellVerticalContinue
                    {
                        while nextColumn < TableColumnLimit and coveredRows[nextColumn]
                        {
                            nextColumn += 1
                        }
                    }

                    cellStartColumn = nextColumn
                    nextColumn      = cellStartColumn + cellColumnSpan
                    if nextColumn > TableColumnLimit
                    {
                        fail Errors.OverflowError{texts().err_TooLarge}
                    }

                    if nextColumn > rowColumns
                    {
                        rowColumns = nextColumn
                    }

                    if cellVerticalContinue
                    {
                        if not cellPlainText.isEmpty()
                        {
                            result.requiresSimplified = true
                        }

                        if not inferredVerticalContinue and coveredRows[cellStartColumn] == 0
                        {
                            result.requiresSimplified = true
                            var stray: SlideTableCell
                            stray.row        = rowCount
                            stray.column     = cellStartColumn
                            stray.rowSpan    = 1
                            stray.columnSpan = 1
                            stray.body       = image.isEmpty() ? canvasText.toString() : image
                            stray.readingBody = image.isEmpty() ? cellText.html.toString() : image
                            stray.insets     = cellInsets
                            cells.add(stray)
                        }
                    }
                    else
                    {
                        var coverageColumn = cellStartColumn
                        while coverageColumn < nextColumn
                        {
                            if coveredRows[coverageColumn]
                            {
                                result.requiresSimplified = true
                            }

                            if cellRowSpan > 1
                            {
                                coveredRows[coverageColumn] = cellRowSpan
                            }

                            coverageColumn += 1
                        }

                        var record: SlideTableCell
                        record.row        = rowCount
                        record.column     = cellStartColumn
                        record.rowSpan    = cellRowSpan
                        record.columnSpan = cellColumnSpan
                        record.fill       = fill
                        record.borders    = readBorders(cellSource, theme)
                        record.insets     = cellInsets
                        record.anchor     = cellAnchor
                        record.fontSize   = firstFontSize(cellSource)
                        if image.isEmpty()
                        {
                            record.body        = canvasText
                            record.readingBody = cellText.html
                        }
                        else if cellPlainText.isEmpty()
                        {
                            record.body        = image
                            record.readingBody = image
                        }
                        else
                        {
                            record.body = canvasText
                            record.body += image
                            record.readingBody = cellText.html
                            record.readingBody += image
                        }

                        cells.add(record)
                    }

                    result.plainText += cellPlainText
                    let additionalTabCount = cellColumnSpan - 1
                    for _ in additionalTabCount
                    {
                        result.plainText += "\t"
                    }

                    cellStart = Swag.U64.Max
                }
                else if token.isElement("tr") and rowStart != Swag.U64.Max
                {
                    if columnWidths.count and rowColumns != columnWidths.count
                    {
                        result.requiresSimplified = true
                    }

                    var coveredRowsIndex = 0_u64
                    while coveredRowsIndex < TableColumnLimit
                    {
                        if coveredRows[coveredRowsIndex]
                        {
                            coveredRows[coveredRowsIndex] -= 1
                        }

                        coveredRowsIndex += 1
                    }

                    rowStart = Swag.U64.Max
                    rowCount += 1
                }
                else if token.isElement("tbl")
                {
                    inTable = false
                }
            }

            if scan.offset > TableOutputLimit
            {
                fail Errors.OverflowError{texts().err_TooLarge}
            }
        }

        if scan.damaged or cellStart != Swag.U64.Max or rowStart != Swag.U64.Max
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        var coveredRowsIndex = 0_u64
        while coveredRowsIndex < TableColumnLimit
        {
            if coveredRows[coveredRowsIndex]
            {
                result.requiresSimplified = true
            }

            coveredRowsIndex += 1
        }

        if not sawTable
        {
            return {}
        }

        if rowCount == 0
        {
            return {}
        }

        result.html = tableHead
        renderCells(ref result.html, ref rowOpen, ref rowHeights, ref cells, ref selectedStyle, columnWidths.count, pageWidth)
        result.html        += "</tbody></table>"
        result.readingHtml = tableHead
        renderCells(ref result.readingHtml, ref rowOpen, ref rowHeights, ref cells, ref selectedStyle, columnWidths.count, 0)
        result.readingHtml += "</tbody></table>"
        if result.html.count > TableOutputLimit
        {
            fail Errors.OverflowError{texts().err_TooLarge}
        }

        return result
    }
}
