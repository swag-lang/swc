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
    plainText:          String
    requiresSimplified: bool
    omittedImages:      u64
}

private struct SlideTableStyleRegion
{
    fill:    String
    ink:     String
    bold:    bool
    hasBold: bool
}

private struct SlideTableStyle
{
    whole:           SlideTableStyleRegion
    firstRow:        SlideTableStyleRegion
    firstColumn:     SlideTableStyleRegion
    bands:           [2] SlideTableStyleRegion
    border:          String // The color of every cell edge a built-in style draws.
    defined:         bool   // The document's style list defines the table's style.
    firstRowEnabled: bool
    firstColEnabled: bool
    bandRowEnabled:  bool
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
                        depth     = 1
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
                    else if token.isElement("firstCol")
                    {
                        region = ref .firstColumn
                    }
                    else if token.isElement("band1H")
                    {
                        region = ref .bands[0]
                    }
                    else if token.isElement("band2H")
                    {
                        region = ref .bands[1]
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
    mtd applyBuiltIn(id: string, theme: *const SlideTheme)
    {
        let accents = ["{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}", "{21E4AEA4-8DFA-4A89-87EB-49C32662AFE0}", "{F5AB1C69-6EDB-4FF4-983F-18BD219EF322}", "{00A15C55-8517-42AA-B614-E9B94910E393}", "{7DF18680-E054-41AD-8BC1-D1AEF772440D}", "{93296810-A885-4BE3-A3E7-6D5BEEA58F35}"]
        let names   = ["accent1", "accent2", "accent3", "accent4", "accent5", "accent6"]
        var scheme: string = ""
        for guid, index in accents where guid == id
        {
            scheme = names[index]
        }

        if not scheme.count
        {
            return
        }

        let accent = theme.color(scheme)
        let white  = theme.color("lt1")
        if not Package.isRgbHex(accent) or not Package.isRgbHex(white)
        {
            return
        }

        .whole.fill       = theme.transformedColor(Format.toString("<a:schemeClr val=\"%\"><a:tint val=\"20000\"/></a:schemeClr>", scheme), linearTintShade: true)
        .whole.ink        = theme.color("dk1")
        .bands[0].fill    = theme.transformedColor(Format.toString("<a:schemeClr val=\"%\"><a:tint val=\"40000\"/></a:schemeClr>", scheme), linearTintShade: true)
        .firstRow.fill    = accent
        .firstRow.ink     = white
        .firstRow.bold    = true
        .firstRow.hasBold = true
        .firstColumn      = .firstRow
        .border           = white
    }

    mtd const appendCell(output: *String, row, column: u64, directFill: string = "")
    {
        if not .border.isEmpty()
        {
            deref output += Format.toString("border-color:#%;", .border)
        }

        let body = cast(u64, .firstRowEnabled)
        var band: maybe *const SlideTableStyleRegion
        if .bandRowEnabled and row >= body
        {
            band = ref .bands[(row - body) % 2]
        }

        let regions: [4] maybe *const SlideTableStyleRegion = [
            ref .whole,
            band,
            .firstColEnabled and column == 0 ? ref .firstColumn : null,
            .firstRowEnabled and row == 0 ? ref .firstRow : null]
        var fill: string = ""
        var ink:  string = ""
        var bold         = false
        for region in regions where region
        {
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
        for TableColumnLimit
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
        if not tableStyleId.isEmpty() and styleSource.count and not selectedStyle.defined
        {
            selectedStyle.applyBuiltIn(tableStyleId, theme)
        }

        func cellFill(source: string, theme: *const SlideTheme)->String fail
        {
            var result:    String
            var cellScan     = Package.Scanner.create(source)
            var cellToken: Package.Token
            var inProperties = false
            var inFill       = false
            var inColor      = false
            while cellScan.next(ref cellToken)
            {
                if cellToken.kind == .Start
                {
                    if cellToken.isElement("tcPr")
                    {
                        inProperties = not cellToken.empty
                    }
                    else if inProperties and cellToken.isElement("solidFill")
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
                }
                else if cellToken.kind == .End
                {
                    if cellToken.isElement("tcPr")
                    {
                        inProperties = false
                    }
                    else if cellToken.isElement("solidFill")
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
                    sawTable    = true
                    inTable     = not token.empty
                    result.html = "<table style=\"width:100%;height:100%;border-collapse:collapse;table-layout:fixed\">"
                    if authoredColumnWidths.count and totalAuthoredColumnWidth
                    {
                        result.html += "<colgroup>"
                        for index in 0 until authoredColumnWidths.count
                        {
                            result.html += Format.toString("<col style=\"width:%{f4}%%\">", cast(f32, authoredColumnWidths[index]) / totalAuthoredColumnWidth * 100)
                        }

                        result.html += "</colgroup>"
                    }

                    result.html += "<tbody>"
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
                    result.html += Format.toString("<tr style=\"height:%{f4}%%\">", cast(f32, rowHeight) / totalRowHeight * 100)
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
                    inferredVerticalContinue = false
                    cellStartColumn          = nextColumn
                    if rowCells > 1
                    {
                        result.plainText += "\t"
                    }

                    if token.empty
                    {
                        nextColumn += 1
                        if nextColumn > rowColumns
                        {
                            rowColumns = nextColumn
                        }

                        result.html += "<td style=\"border:1px solid #808080;padding:0;overflow:hidden;overflow-wrap:anywhere;"
                        selectedStyle.appendCell(ref result.html, rowCount, cellStartColumn)
                        result.html += "\"></td>"
                    }
                    else
                    {
                        cellStart = scan.offset
                    }
                }
                else if inTable and token.isElement("tcPr")
                {
                    inCellProperties = not token.empty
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
            else if token.kind == .End
            {
                if token.isElement("tcPr")
                {
                    inCellProperties = false
                }

                if token.isElement("tc") and cellStart != Swag.U64.Max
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
                            result.html += "<td style=\"border:1px solid #808080;padding:0;overflow:hidden;overflow-wrap:anywhere;\">"
                            result.html += image.isEmpty() ? cellText.html.toString() : image
                            result.html += "</td>"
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

                        result.html += "<td"
                        if cellColumnSpan > 1
                        {
                            result.html += Format.toString(" colspan=\"%\"", cellColumnSpan)
                        }

                        if cellRowSpan > 1
                        {
                            result.html += Format.toString(" rowspan=\"%\"", cellRowSpan)
                        }

                        result.html += " style=\"border:1px solid #808080;padding:0;overflow:hidden;overflow-wrap:anywhere;"
                        selectedStyle.appendCell(ref result.html, rowCount, cellStartColumn, fill)
                        result.html += "\">"
                        if image.isEmpty()
                        {
                            result.html += cellText.html.toString()
                        }
                        else if cellPlainText.isEmpty()
                        {
                            result.html += image
                        }
                        else
                        {
                            result.html += cellText.html.toString()
                            result.html += image
                        }

                        result.html += "</td>"
                    }

                    result.plainText += cellPlainText
                    let additionalTabCount = cellColumnSpan - 1
                    for additionalTabCount
                    {
                        result.plainText += "\t"
                    }

                    cellStart = Swag.U64.Max
                }
                else if token.isElement("tr") and rowStart != Swag.U64.Max
                {
                    result.html += "</tr>"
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
                    inTable     = false
                    result.html += "</tbody></table>"
                }
            }

            if scan.offset > TableOutputLimit or result.html.count > TableOutputLimit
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

        return result
    }
}
