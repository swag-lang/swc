#global internal
#global namespace Viewers.Xlsx

using Core

enum TableStylePart
{
    Unknown
    Whole
    FirstColumnStripe
    SecondColumnStripe
    FirstRowStripe
    SecondRowStripe
    FirstColumn
    LastColumn
    Header
    Total
    FirstHeader
    LastHeader
    FirstTotal
    LastTotal
    PageLabel
    PageValue
    FirstRowSubheading
    SecondRowSubheading
    ThirdRowSubheading
    FirstSubtotalRow
    SecondSubtotalRow
    ThirdSubtotalRow
    BlankPivotRow
}

struct TableStyleElement
{
    part:   TableStylePart
    size:   u32 = 1
    format: DifferentialStyle
}

struct TableStyleDefinition
{
    name:     String
    elements: Array!{TableStyleElement}
    limited:  bool
    table:    bool = true
    pivot:    bool = true
}

struct TableStyleCatalog
{
    defaultName: String
    styles:      Array!{TableStyleDefinition}
}

struct PivotStyledRow
{
    row:  u32
    part: TableStylePart
}

struct PivotAppearance
{
    style:         TableStyleDefinition
    rowHeaders:    bool = true
    columnHeaders: bool = true
    rowBands:      bool
    columnBands:   bool
    columnTotals:  bool = true
    hasTotalRow:   bool

    firstDataRow: u32
    labelColumns: u32 = 1
    rowStyles:    Array!{PivotStyledRow}
}

private func tableStylePart(source: string)->TableStylePart
{
    switch source
    {
    case "wholeTable":          return .Whole
    case "firstColumnStripe":   return .FirstColumnStripe
    case "secondColumnStripe":  return .SecondColumnStripe
    case "firstRowStripe":      return .FirstRowStripe
    case "secondRowStripe":     return .SecondRowStripe
    case "firstColumn":         return .FirstColumn
    case "lastColumn":          return .LastColumn
    case "headerRow":           return .Header
    case "totalRow":            return .Total
    case "firstHeaderCell":     return .FirstHeader
    case "lastHeaderCell":      return .LastHeader
    case "firstTotalCell":      return .FirstTotal
    case "lastTotalCell":       return .LastTotal
    case "pageFieldLabels":     return .PageLabel
    case "pageFieldValues":     return .PageValue
    case "firstRowSubheading":  return .FirstRowSubheading
    case "secondRowSubheading": return .SecondRowSubheading
    case "thirdRowSubheading":  return .ThirdRowSubheading
    case "firstSubtotalRow":    return .FirstSubtotalRow
    case "secondSubtotalRow":   return .SecondSubtotalRow
    case "thirdSubtotalRow":    return .ThirdSubtotalRow
    case "blankRow":            return .BlankPivotRow
    default:                    return .Unknown
    }
}

func readTableStyles(source: string, differential: [..] const DifferentialStyle)->TableStyleCatalog
{
    var result: #returntype
    var style:  TableStyleDefinition
    var scan = Package.Scanner.create(source)
    var token:  Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if token.isElement("tableStyles")
            {
                result.defaultName = token.attribute("defaultPivotStyle") orelse ""
            }
            else if token.isElement("tableStyle")
            {
                style = {}
                let pivot = token.attribute("pivot")
                let table = token.attribute("table")
                style.pivot = pivot != "0" and pivot != "false"
                style.table = table != "0" and table != "false"
                if not token.empty and (style.pivot or style.table)
                {
                    style.name = token.attribute("name") orelse ""
                }
            }
            else if token.isElement("tableStyleElement") and not style.name.isEmpty()
            {
                let part = tableStylePart(token.attribute("type") orelse "")
                let id   = catch StrConv.toU32(token.attribute("dxfId") orelse "") orelse Swag.U32.Max
                let size = catch StrConv.toU32(token.attribute("size") orelse "1") orelse 0
                if part == .Unknown or id >= differential.count or not size or size > 1_048_576
                {
                    style.limited = true
                    continue
                }

                let look = ref differential[id]
                if not look.format.code.isEmpty() or look.limited
                {
                    style.limited = true
                }

                style.elements.add({part, size, deref look})
            }
        }
        else if token.kind == .End
        {
            if token.isElement("tableStyle") and not style.name.isEmpty()
            {
                result.styles.add(#move style)
                style = {}
            }
            else if token.isElement("tableStyles")
            {
                break
            }
        }
    }

    return result
}

private const TableStyleOrder: [13] TableStylePart = [.Whole,
                                                      .FirstColumnStripe, .SecondColumnStripe,
                                                      .FirstRowStripe, .SecondRowStripe,
                                                      .LastColumn, .FirstColumn,
                                                      .Header, .Total,
                                                      .FirstHeader, .LastHeader, .FirstTotal, .LastTotal]

private const PivotPresets = #include("presets/pivot-presets.xml")
private const TablePresets = #include("presets/table-presets.xml")

private struct StylePreset
{
    name:       string
    start, end: u64
    size:       u64
}

private struct PackedStylePresets
{
    pivots, tables: [..] const StylePreset
    bytes:          [..] const u8
    maxSize:        u64
}

// Pack each preset independently so a workbook only decodes the styles it uses.
private func packStylePresets(source: string, index: [..] StylePreset, bytes: [..] u8, offset: u64)->u64
{
    var scan = Package.Scanner.create(source)
    var token: Package.Token
    var depth, start, count: u64
    var name:  string = ""
    var end  = offset
    while scan.next(ref token)
    {
        if token.kind == .Start and not token.empty
        {
            if depth == 1
            {
                name  = source[token.nameStart until token.nameStart + token.name.count]
                start = scan.offset
            }

            depth += 1
        }
        else if token.kind == .End
        {
            depth -= 1
            if depth == 1
            {
                let xml    = source[start until token.nameStart - 2]
                let packed = expect Compress.Lz4.compressCompact(cast([..] const u8, xml))
                let next   = end + packed.count
                Swag.require(token.name == name and count < index.count and next <= bytes.count)
                Memory.copy(bytes.buffer + end, packed.storage(), packed.count)
                index[count] = {name: name, start: end, end: next, size: xml.count}
                count        += 1
                end          = next
            }
        }
    }

    Swag.require(not scan.damaged and count == index.count)
    return end
}

private const StylePresets = #run
{
    var pivots:  [84] StylePreset
    var tables:  [60] StylePreset
    var bytes:   [PivotPresets.count + TablePresets.count] u8
    let pivotEnd = packStylePresets(cast(string, PivotPresets), pivots, bytes, 0)
    let end      = packStylePresets(cast(string, TablePresets), tables, bytes, pivotEnd)
    var maxSize: u64
    for preset in pivots
    {
        maxSize = Math.max(maxSize, preset.size)
    }

    for preset in tables
    {
        maxSize = Math.max(maxSize, preset.size)
    }

    return PackedStylePresets{pivots, tables, bytes[until end], maxSize}
}

private func readPresetTableStyle(name: string, colors: *const CellColors, pivot: bool)->TableStyleDefinition
{
    let presets = pivot ? StylePresets.pivots : StylePresets.tables
    for ref preset in presets where preset.name == name
    {
        var buffer: [StylePresets.maxSize] u8
        let xml = buffer[until preset.size]
        expect Compress.Lz4.decompressInto(xml, StylePresets.bytes[preset.start until preset.end])
        let source  = cast(string, xml)
        let styles  = readDifferentialStyles(source, colors)
        var catalog = readTableStyles(source, styles.toSlice())
        return catalog.styles.isEmpty() ? TableStyleDefinition{} : catalog.styles.popBack()
    }

    return {}
}

impl TableStyleCatalog
{
    mtd resolve(name: string, colors: *const CellColors, pivot = true)->TableStyleDefinition
    {
        let target = name.count or not pivot ? name : .defaultName.toString()
        for ref style in .styles where style.name == target and (pivot ? style.pivot : style.table)
        {
            return deref style
        }

        let preset = readPresetTableStyle(target, colors, pivot)
        if not preset.name.isEmpty()
        {
            .styles.add(preset)
            return preset
        }

        return {name: String.from(target), limited: target.count != 0}
    }
}

impl TableStyleDefinition
{
    private mtd const stripeSize(part: TableStylePart)->u32
    {
        for ref element in .elements where element.part == part
        {
            return element.size
        }

        return 1
    }
}

private func inTableRange(range: MergedCells, address: Address)->bool
{
    return address.row >= range.first.row and
           address.row <= range.last.row and
           address.column >= range.first.column and
           address.column <= range.last.column
}

private const EmptyTableStyleRegion = MergedCells{first: {Swag.U32.Max, 0}}

private struct StyleLayout
{
    range:        MergedCells
    headerEnd:    u32
    bodyEnd:      u32
    colHeaders:   bool
    firstColumn:  bool
    lastColumn:   bool
    rowBands:     bool
    columnBands:  bool
    regularTable: bool
}

private func styleRegion(style: *const TableStyleDefinition, layout: *const StyleLayout, part: TableStylePart, address: Address)->MergedCells
{
    let range = layout.range
    if not inTableRange(range, address)
    {
        return EmptyTableStyleRegion
    }

    let first     = range.first
    let last      = range.last
    let headerEnd = layout.headerEnd
    let bodyEnd   = layout.bodyEnd
    let totalRow  = bodyEnd <= last.row
    switch part
    {
    case .Whole:
        return range

    case .Header:
        if layout.colHeaders and headerEnd > first.row
        {
            return {first, {headerEnd - 1, last.column}}
        }

    case .Total:
        if totalRow
        {
            return {{bodyEnd, first.column}, last}
        }

    case .FirstHeader, .LastHeader:
        if layout.colHeaders and headerEnd > first.row
        {
            let column = part == .FirstHeader ? first.column : last.column
            let corner = Address{layout.regularTable ? first.row : headerEnd - 1, column}
            return {corner, corner}
        }

    case .FirstTotal, .LastTotal:
        if totalRow
        {
            let column = part == .FirstTotal ? first.column : last.column
            let corner = Address{layout.regularTable ? bodyEnd : last.row, column}
            return {corner, corner}
        }

    case .FirstColumn, .LastColumn:
        let firstPart = part == .FirstColumn
        let active    = firstPart ? layout.firstColumn : layout.lastColumn
        if active and (layout.regularTable or headerEnd < bodyEnd)
        {
            let col = firstPart ? first.column : last.column
            return {{layout.regularTable ? first.row : headerEnd, col},
                    {layout.regularTable ? last.row : bodyEnd - 1, col}}
        }

    case .FirstRowStripe, .SecondRowStripe:
        if layout.rowBands and address.row >= headerEnd and address.row < bodyEnd
        {
            let firstSize  = style.stripeSize(.FirstRowStripe)
            let secondSize = style.stripeSize(.SecondRowStripe)
            let offset     = (address.row - headerEnd) % (firstSize + secondSize)
            if (offset < firstSize) == (part == .FirstRowStripe)
            {
                let before = offset < firstSize ? offset : offset - firstSize
                let size   = offset < firstSize ? firstSize : secondSize
                let start  = address.row - before
                return {{start, first.column}, {Math.min(start + size, bodyEnd) - 1, last.column}}
            }
        }

    case .FirstColumnStripe, .SecondColumnStripe:
        if layout.columnBands and (layout.regularTable or (address.row >= headerEnd and address.row < bodyEnd))
        {
            let firstSize  = style.stripeSize(.FirstColumnStripe)
            let secondSize = style.stripeSize(.SecondColumnStripe)
            let offset     = (address.column - first.column) % (firstSize + secondSize)
            if (offset < firstSize) == (part == .FirstColumnStripe)
            {
                let before = offset < firstSize ? offset : offset - firstSize
                let size   = offset < firstSize ? firstSize : secondSize
                let start  = address.column - before
                return {{layout.regularTable ? first.row : headerEnd, start},
                        {layout.regularTable ? last.row : bodyEnd - 1, Math.min(start + size - 1, last.column)}}
            }
        }

    default:
        break
    }

    return EmptyTableStyleRegion
}

private func applyNamedPart(format: *const DifferentialStyle, region: MergedCells, address: Address, base: *const CellLook, look: *CellLook, includeFont: bool)
{
    if not inTableRange(region, address)
    {
        return
    }

    if format.fill and not base.fill
    {
        look.fill = format.fill
    }

    // Internal and perimeter edges are defined relative to the authored styled region.
    for edge, side in format.edges where edge.width > 0
    {
        switch side
        {
        case 0 where address.column == region.first.column and not base.edges[0].width: look.edges[0] = edge
        case 1 where address.column == region.last.column and not base.edges[1].width:  look.edges[1] = edge
        case 2 where address.row == region.first.row and not base.edges[2].width:       look.edges[2] = edge
        case 3 where address.row == region.last.row and not base.edges[3].width:        look.edges[3] = edge
        case 4 where address.column < region.last.column and not base.edges[1].width:   look.edges[1] = edge
        case 5 where address.row < region.last.row and not base.edges[3].width:         look.edges[3] = edge
        }
    }

    if includeFont
    {
        format.applyFont(ref look.font)
    }
}

private func applyNamedStyle(style: *const TableStyleDefinition, layout: *const StyleLayout, address: Address, base: *const CellLook, look: *CellLook, includeFont: bool)
{
    if not inTableRange(layout.range, address)
    {
        return
    }

    for part in TableStyleOrder
    {
        for ref element in style.elements where element.part == part
        {
            let region = styleRegion(style, layout, part, address)
            applyNamedPart(ref element.format, region, address, base, look, includeFont)
            break
        }
    }
}

impl PivotAppearance
{
    private mtd const rowStyle(row: u32)->TableStylePart
    {
        var first = 0_u64
        var last  = .rowStyles.count
        while first < last
        {
            let middle = first + (last - first) / 2
            if .rowStyles[middle].row < row
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        return first < .rowStyles.count and .rowStyles[first].row == row ? .rowStyles[first].part : .Unknown
    }
}

impl SavedPivot
{
    mtd const applyPivotLook(address: Address, base: *const CellLook, look: *CellLook, includeFont: bool)
    {
        let appearance = ref .appearance
        var range      = .range
        if .projectedRows and not .groups.isEmpty()
        {
            range.last.row = .groups[0].first + .projectedRows - 1
        }

        let layout = StyleLayout{range: range,
                                 headerEnd: Math.min(appearance.firstDataRow, range.last.row + 1),
                                 bodyEnd: appearance.hasTotalRow and appearance.columnTotals ? range.last.row : range.last.row + 1,
                                 colHeaders: appearance.columnHeaders, firstColumn: appearance.rowHeaders, lastColumn: true,
                                 rowBands: appearance.rowBands, columnBands: appearance.columnBands}
        applyNamedStyle(ref appearance.style, ref layout, address, base, look, includeFont)

        if appearance.rowHeaders and not .projectedRows and inTableRange(range, address)
        {
            let part = appearance.rowStyle(address.row)
            if part != .Unknown
            {
                let subheading = part == .FirstRowSubheading or
                                 part == .SecondRowSubheading or
                                 part == .ThirdRowSubheading
                let last = subheading ? range.first.column + appearance.labelColumns - 1 : range.last.column
                let row  = MergedCells{{address.row, range.first.column}, {address.row, last}}
                for ref element in appearance.style.elements where element.part == part
                {
                    applyNamedPart(ref element.format, row, address, base, look, includeFont)
                    break
                }
            }
        }

        if .cache.page and address.row == .cache.pageCell.row
        {
            for part in [TableStylePart.PageLabel, .PageValue]
            {
                let column = part == .PageValue ? .cache.pageCell.column : .cache.pageCell.column - 1
                let page   = Address{address.row, column}
                for ref element in appearance.style.elements where element.part == part
                {
                    applyNamedPart(ref element.format, {page, page}, address, base, look, includeFont)
                    break
                }
            }
        }
    }
}

impl StructuredTable
{
    mtd const applyLook(address: Address, base: *const CellLook, look: *CellLook, includeFont: bool)
    {
        let layout = StyleLayout{range: .range, headerEnd: .range.first.row + .headerRows,
                                 bodyEnd: .range.last.row + 1 - .totalRows, colHeaders: true,
                                 firstColumn: .firstColumn, lastColumn: .lastColumn,
                                 rowBands: .rowBands, columnBands: .columnBands, regularTable: true}
        applyNamedStyle(ref .style, ref layout, address, base, look, includeFont)
    }
}

impl Sheet
{
    mtd bindNamedStyles(catalog: *TableStyleCatalog, colors: *const CellColors)
    {
        for ref pivot in .pivots
        {
            pivot.appearance.style = catalog.resolve(pivot.appearance.style.name, colors)
            .hasNamedStyles        = .hasNamedStyles or not pivot.appearance.style.elements.isEmpty()
        }

        for ref table in .structuredTables
        {
            table.style     = catalog.resolve(table.style.name, colors, pivot: false)
            .hasNamedStyles = .hasNamedStyles or not table.style.elements.isEmpty()
        }
    }

    mtd const namedLook(address: Address, style: u32, styles: *const CellStyles, includeFont = true)->CellLook
    {
        let base = styles.look(style)
        if not .hasNamedStyles
        {
            return base
        }

        var look = base
        for ref table in .structuredTables where not table.style.elements.isEmpty()
        {
            table.applyLook(address, ref base, ref look, includeFont)
        }

        for ref pivot in .pivots where not pivot.appearance.style.elements.isEmpty()
        {
            pivot.applyPivotLook(address, ref base, ref look, includeFont)
        }

        if not includeFont
        {
            return look
        }

        // A cell font chosen directly takes precedence over the table style.
        let normal = styles.look(0).font
        if base.font.familyStyle() != normal.familyStyle() or
           base.font.mono != normal.mono or
           base.font.color != normal.color or
           base.font.size != normal.size or
           base.font.underline != normal.underline or
           base.font.strike != normal.strike
        {
            look.font = base.font
        }

        return look
    }
}
