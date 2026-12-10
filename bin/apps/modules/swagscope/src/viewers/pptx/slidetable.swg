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

private struct SlideTableStyle
{
    firstRowFill:   String
    firstRowText:   String
    firstRowBold:   bool
    firstColFill:   String
    firstColText:   String
    firstColBold:   bool
    bandRowFill:    String
    hasBandRowFill: bool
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
        var firstRowEnabled          = false
        var firstColEnabled          = false
        var bandRowEnabled           = false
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
                firstRowEnabled = heightToken.attribute("firstRow") == "1" or heightToken.attribute("firstRow") == "true"
                firstColEnabled = heightToken.attribute("firstCol") == "1" or heightToken.attribute("firstCol") == "true"
                bandRowEnabled  = heightToken.attribute("bandRow") == "1" or heightToken.attribute("bandRow") == "true"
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
                    fail Errors.UnsupportedFormatError{texts().err_TooLarge}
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
                    fail Errors.UnsupportedFormatError{texts().err_TooLarge}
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

        // Table styles live in a separate package part; resolve only the row/column roles
        // that are enabled by this table and present in its selected style definition.
        var selectedStyle: SlideTableStyle
        if not tableStyleId.isEmpty() and styleSource.count > 0
        {
            var styleScan     = Package.Scanner.create(styleSource)
            var styleToken: Package.Token
            var matchingStyle = false
            var role          = 0_u32
            var inRoleFill    = false
            var inRoleText    = false
            while styleScan.next(ref styleToken)
            {
                if styleToken.kind == .Start and styleToken.isElement("tblStyle")
                {
                    matchingStyle = styleToken.attribute("styleId") == tableStyleId
                }
                else if matchingStyle and
                        styleToken.kind == .Start and
                        (styleToken.isElement("firstRow") or
                         styleToken.isElement("firstCol") or
                         styleToken.isElement("band1H"))
                {
                    role = styleToken.isElement("firstRow") ? 1 : styleToken.isElement("firstCol") ? 2 : 3
                }
                else if role and styleToken.kind == .Start and styleToken.isElement("tcStyle")
                {
                    inRoleFill = false
                }
                else if role and styleToken.kind == .Start and styleToken.isElement("tcTxStyle")
                {
                    inRoleText = true
                    let bold = styleToken.attribute("b") == "on" or
                               styleToken.attribute("b") == "1" or
                               styleToken.attribute("b") == "true"
                    if role == 1
                    {
                        selectedStyle.firstRowBold = bold
                    }
                    else if role == 2
                    {
                        selectedStyle.firstColBold = bold
                    }
                }
                else if role and styleToken.kind == .Start and styleToken.isElement("fill")
                {
                    inRoleFill = true
                }
                else if inRoleFill and
                        styleToken.kind == .Start and
                        (styleToken.isElement("srgbClr") or styleToken.isElement("schemeClr"))
                {
                    let value = styleToken.attribute("val") orelse ""
                    let color = styleToken.isElement("schemeClr") ? theme.color(value) : String.from(value)
                    if Package.isRgbHex(color)
                    {
                        if role == 1
                        {
                            selectedStyle.firstRowFill = color
                        }
                        else
                        {
                            if role == 2
                            {
                                selectedStyle.firstColFill = color
                            }
                            else
                            {
                                selectedStyle.hasBandRowFill = true

                                // Impress uses the theme's light secondary fill for the
                                // alternating horizontal band in this common table style.
                                selectedStyle.bandRowFill = theme.color("lt2")
                            }
                        }
                    }
                }
                else if inRoleText and styleToken.kind == .Start and styleToken.isElement("schemeClr")
                {
                    let color = theme.color(styleToken.attribute("val") orelse "")
                    if Package.isRgbHex(color)
                    {
                        if role == 1
                        {
                            selectedStyle.firstRowText = color
                        }
                        else if role == 2
                        {
                            selectedStyle.firstColText = color
                        }
                    }
                }
                else if styleToken.kind == .End
                {
                    if styleToken.isElement("tcStyle")
                    {
                        inRoleFill = false
                    }
                    else if styleToken.isElement("tcTxStyle")
                    {
                        inRoleText = false
                    }
                    else if styleToken.isElement("firstRow") or
                            styleToken.isElement("firstCol") or
                            styleToken.isElement("band1H")
                    {
                        role = 0
                    }
                    else if styleToken.isElement("tblStyle")
                    {
                        matchingStyle = false
                    }
                }
            }

            if styleScan.damaged
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }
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
                        let amount = catch StrConv.toU32(cellToken.attribute("val") orelse "") orelse Swag.U32.Max
                        if amount <= 100_000
                        {
                            result = theme.transformColor(result, amount, cellToken.isElement("tint"))
                        }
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
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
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
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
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
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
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
                        if rowCount == 0 and
                           firstRowEnabled and
                           not selectedStyle.firstRowFill.isEmpty()
                        {
                            result.html += Format.toString("background-color:#%;", selectedStyle.firstRowFill)
                        }
                        else if cellStartColumn == 0 and
                                firstColEnabled and
                                not selectedStyle.firstColFill.isEmpty()
                        {
                            result.html += Format.toString("background-color:#%;", selectedStyle.firstColFill)
                        }
                        else if bandRowEnabled and
                                selectedStyle.hasBandRowFill and
                                rowCount > 0 and
                                rowCount % 2 == 0
                        {
                            result.html += Format.toString("background-color:#%;", selectedStyle.bandRowFill)
                        }

                        if rowCount == 0 and firstRowEnabled
                        {
                            if not selectedStyle.firstRowText.isEmpty()
                            {
                                result.html += Format.toString("color:#%;", selectedStyle.firstRowText)
                            }

                            result.html += selectedStyle.firstRowBold ? "font-weight:bold;" : ""
                        }
                        else if cellStartColumn == 0 and firstColEnabled
                        {
                            if not selectedStyle.firstColText.isEmpty()
                            {
                                result.html += Format.toString("color:#%;", selectedStyle.firstColText)
                            }

                            result.html += selectedStyle.firstColBold ? "font-weight:bold;" : ""
                        }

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
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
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
                        let roleFill = rowCount == 0 and firstRowEnabled ? selectedStyle.firstRowFill :
                                       (cellStartColumn == 0 and firstColEnabled ? selectedStyle.firstColFill :
                                        (bandRowEnabled and
                                         selectedStyle.hasBandRowFill and
                                         rowCount > 0 and
                                         rowCount % 2 == 0 ? selectedStyle.bandRowFill : ""))
                        let roleText = rowCount == 0 and firstRowEnabled ? selectedStyle.firstRowText :
                                       (cellStartColumn == 0 and firstColEnabled ? selectedStyle.firstColText : "")
                        let roleBold = rowCount == 0 and firstRowEnabled ? selectedStyle.firstRowBold :
                                       (cellStartColumn == 0 and firstColEnabled ? selectedStyle.firstColBold : false)
                        if not fill.isEmpty()
                        {
                            result.html += Format.toString("background-color:#%;", fill)
                        }
                        else if roleFill.count > 0
                        {
                            result.html += Format.toString("background-color:#%;", roleFill)
                        }

                        if roleText.count > 0
                        {
                            result.html += Format.toString("color:#%;", roleText)
                        }

                        result.html += roleBold ? "font-weight:bold;" : ""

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
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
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
