#global internal
#global namespace Viewers.Xlsx

using Core

enum PivotStylePart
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
}

struct PivotStyleElement
{
    part:   PivotStylePart
    size:   u32 = 1
    format: DifferentialStyle
}

struct PivotStyle
{
    name:     String
    elements: Array!{PivotStyleElement}
    limited:  bool
}

struct PivotStyleCatalog
{
    defaultName: String
    styles:      Array!{PivotStyle}
}

struct PivotAppearance
{
    style:          PivotStyle
    rowHeaders:     bool = true
    columnHeaders:  bool = true
    rowBands:       bool
    columnBands:    bool
    columnTotals:   bool = true
    hasTotalRow:    bool

    firstDataRow:   u32
}

private func pivotStylePart(source: string)->PivotStylePart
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
    default:                    return .Unknown
    }
}

func readPivotStyles(source: string, differential: [..] const DifferentialStyle)->PivotStyleCatalog
{
    var result: #returntype
    var style: PivotStyle
    var scan = Package.Scanner.create(source)
    var token: Package.Token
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
                if pivot != "0" and pivot != "false" and not token.empty
                {
                    style.name = token.attribute("name") orelse ""
                }
            }
            else if token.isElement("tableStyleElement") and not style.name.isEmpty()
            {
                let part = pivotStylePart(token.attribute("type") orelse "")
                let id = catch StrConv.toU32(token.attribute("dxfId") orelse "") orelse Swag.U32.Max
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

private const PivotStyleOrder: [15] PivotStylePart = [.Whole,
                                                    .FirstColumnStripe, .SecondColumnStripe,
                                                    .FirstRowStripe, .SecondRowStripe,
                                                    .FirstColumn, .LastColumn,
                                                    .Header, .Total,
                                                    .FirstHeader, .LastHeader, .FirstTotal, .LastTotal,
                                                    .PageLabel, .PageValue]

private const PivotPresets = #include("../../../datas/xlsx/pivot-presets.xml")

private func readPresetPivotStyle(name: string, colors: *const CellColors)->PivotStyle
{
    if name.count > 24 or not Utf8.startsWith(name, "PivotStyle")
    {
        return {}
    }

    let opening = Format.toString("<%>", name)
    let closing = Format.toString("</%>", name)
    let start   = Utf8.indexOf(PivotPresets, opening)
    if start == Swag.U64.Max
    {
        return {}
    }

    let content = start + opening.count
    let end = Utf8.indexOf(PivotPresets, closing, startByteIndex: content)
    if end == Swag.U64.Max
    {
        return {}
    }

    let source = cast(string, PivotPresets[content until end])
    let styles = readDifferentialStyles(source, colors)
    var catalog = readPivotStyles(source, styles.toSlice())
    return catalog.styles.isEmpty() ? PivotStyle{} : catalog.styles.popBack()
}

impl PivotStyleCatalog
{
    mtd resolve(name: string, colors: *const CellColors)->PivotStyle
    {
        let target = name.count ? name : .defaultName.toString()
        for ref style in .styles where style.name == target
        {
            return deref style
        }

        let preset = readPresetPivotStyle(target, colors)
        if not preset.name.isEmpty()
        {
            .styles.add(preset)
            return preset
        }

        return {name: String.from(target), limited: target.count != 0}
    }
}

impl PivotStyle
{
    private mtd const stripeSize(part: PivotStylePart)->u32
    {
        for ref element in .elements where element.part == part
        {
            return element.size
        }

        return 1
    }
}

private func pivotContains(range: MergedCells, address: Address)->bool
{
    return address.row >= range.first.row and address.row <= range.last.row and
           address.column >= range.first.column and address.column <= range.last.column
}

private const EmptyPivotStyleRegion = MergedCells{first: {Swag.U32.Max, 0}}

impl SavedPivot
{
    private mtd const styleRegion(part: PivotStylePart, address: Address)->MergedCells
    {
        var range = .range
        if .projectedRows and not .groups.isEmpty()
        {
            range.last.row = .groups[0].first + .projectedRows - 1
        }

        let look = ref .appearance
        if part == .PageLabel or part == .PageValue
        {
            if not .cache.page
            {
                return EmptyPivotStyleRegion
            }

            var page = .cache.pageCell
            if part == .PageLabel
            {
                page.column -= 1
            }

            return {page, page}
        }

        if not pivotContains(range, address)
        {
            return EmptyPivotStyleRegion
        }

        let first = range.first
        let last  = range.last
        let headerEnd = Math.min(look.firstDataRow, last.row + 1)
        let totalRow = look.hasTotalRow and look.columnTotals
        let bodyEnd = totalRow ? last.row : last.row + 1
        switch part
        {
        case .Whole:
            return range

        case .Header:
            if look.columnHeaders and headerEnd > first.row
            {
                return {first, {headerEnd - 1, last.column}}
            }

        case .Total:
            if totalRow
            {
                return {{last.row, first.column}, last}
            }

        case .FirstHeader, .LastHeader:
            if look.columnHeaders and headerEnd > first.row
            {
                let column = part == .FirstHeader ? first.column : last.column
                let corner = Address{headerEnd - 1, column}
                return {corner, corner}
            }

        case .FirstTotal, .LastTotal:
            if totalRow
            {
                let column = part == .FirstTotal ? first.column : last.column
                let corner = Address{last.row, column}
                return {corner, corner}
            }

        case .FirstColumn, .LastColumn:
            if look.rowHeaders and headerEnd < bodyEnd and part == .FirstColumn
            {
                return {{headerEnd, first.column}, {bodyEnd - 1, first.column}}
            }

            if part == .LastColumn and headerEnd < bodyEnd
            {
                return {{headerEnd, last.column}, {bodyEnd - 1, last.column}}
            }

        case .FirstRowStripe, .SecondRowStripe:
            if look.rowBands and address.row >= headerEnd and address.row < bodyEnd
            {
                let firstSize = look.style.stripeSize(.FirstRowStripe)
                let secondSize = look.style.stripeSize(.SecondRowStripe)
                let offset = (address.row - headerEnd) % (firstSize + secondSize)
                if (offset < firstSize) == (part == .FirstRowStripe)
                {
                    let before = offset < firstSize ? offset : offset - firstSize
                    let size   = offset < firstSize ? firstSize : secondSize
                    let start  = address.row - before
                    return {{start, first.column}, {Math.min(start + size, bodyEnd) - 1, last.column}}
                }
            }

        case .FirstColumnStripe, .SecondColumnStripe:
            if look.columnBands and address.row >= headerEnd and address.row < bodyEnd
            {
                let firstSize  = look.style.stripeSize(.FirstColumnStripe)
                let secondSize = look.style.stripeSize(.SecondColumnStripe)
                let offset = (address.column - first.column) % (firstSize + secondSize)
                if (offset < firstSize) == (part == .FirstColumnStripe)
                {
                    let before = offset < firstSize ? offset : offset - firstSize
                    let size   = offset < firstSize ? firstSize : secondSize
                    let start  = address.column - before
                    return {{headerEnd, start}, {bodyEnd - 1, Math.min(start + size - 1, last.column)}}
                }
            }

        default:
            break
        }

        return EmptyPivotStyleRegion
    }

    mtd const applyPivotLook(address: Address, base: *const CellLook, look: *CellLook, includeFont: bool)
    {
        for part in PivotStyleOrder
        {
            .applyPivotPart(part, address, base, look, includeFont)
        }
    }

    private mtd const applyPivotPart(part: PivotStylePart, address: Address, base: *const CellLook, look: *CellLook, includeFont: bool)
    {
        for ref element in .appearance.style.elements where element.part == part
        {
            let region = .styleRegion(part, address)
            if not pivotContains(region, address)
            {
                break
            }

            let style = ref element.format
            if style.fill and not base.fill
            {
                look.fill = style.fill
            }

            // Border segments are the perimeter of each styled region.
            for edge, side in style.edges where edge.width > 0 and not base.edges[side].width
            {
                switch side
                {
                case 0 where address.column == region.first.column: look.edges[side] = edge
                case 1 where address.column == region.last.column:  look.edges[side] = edge
                case 2 where address.row == region.first.row:      look.edges[side] = edge
                case 3 where address.row == region.last.row:       look.edges[side] = edge
                }
            }

            if includeFont
            {
                style.applyFont(ref look.font)
            }
            break
        }
    }
}

impl Sheet
{
    mtd bindPivotStyles(catalog: *PivotStyleCatalog, colors: *const CellColors)
    {
        for ref pivot in .pivots
        {
            pivot.appearance.style = catalog.resolve(pivot.appearance.style.name, colors)
            .hasPivotStyles = .hasPivotStyles or not pivot.appearance.style.elements.isEmpty()
        }
    }

    mtd const pivotLook(address: Address, style: u32, styles: *const CellStyles, includeFont = true)->CellLook
    {
        let base = styles.look(style)
        if not .hasPivotStyles
        {
            return base
        }

        var look = base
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
        if base.font.familyStyle() != normal.familyStyle() or base.font.face != normal.face or
           base.font.color != normal.color or base.font.size != normal.size or
           base.font.underline != normal.underline or base.font.strike != normal.strike
        {
            look.font = base.font
        }

        return look
    }
}
