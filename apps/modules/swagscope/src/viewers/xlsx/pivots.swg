#global internal
#global namespace Viewers.Xlsx

using Core

struct PivotGroup
{
    item:  u32
    first: u32
    last:  u32
    total: u32
}

struct PivotColumns
{
    field:    String
    header:   Address
    first:    u32
    last:     u32
    selected: u32 = Swag.U32.Max
}

struct SavedPivot
{
    name:       String
    range:      MergedCells
    rows:       Array!{String}
    values:     Array!{String}
    appearance: PivotAppearance

    filterHeader:  Address
    columns:       PivotColumns
    groups:        Array!{PivotGroup}
    original:      Array!{Array!{Cell}}
    selected:      u32 = Swag.U32.Max
    cache:         PivotCachePlan
    totals:        PivotCacheTotals
    status:        u32 = Swag.U32.Max
    generated:     ConcatBuffer
    savedPage:     Cell
    pageChoices:   Array!{u32}
    pageEdited:    bool
    projectedRows: u32
}

func readPivotFields(source: string)->Array!{String}
{
    var result: #returntype
    var scan = Package.Scanner.create(source)
    var token:  Package.Token
    while scan.next(ref token) and result.count < 4096
    {
        if token.kind == .Start and token.isElement("cacheField")
        {
            result.add(String.from(token.attribute("name") orelse ""))
        }
        else if token.kind == .End and token.isElement("cacheFields")
        {
            break
        }
    }

    return result
}

func readSavedPivot(source: string, fields: [..] const String)->SavedPivot fail
{
    var result: #returntype
    var scan           = Package.Scanner.create(source)
    var token:  Package.Token
    var located        = false
    var rowFields      = false
    var firstData      = Swag.U32.Max
    var firstValue     = 1_u32
    var ordinaryValues = true
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if result.name.isEmpty() and token.isElement("pivotTableDefinition")
            {
                result.name = token.attribute("name") orelse ""
                let totals = token.attribute("colGrandTotals")
                result.appearance.columnTotals = totals != "0" and totals != "false"
            }
            else if token.isElement("location")
            {
                result.range = try conditionalRange(token.attribute("ref") orelse "")
                located      = true
                firstData    = catch StrConv.toU32(token.attribute("firstDataRow") orelse "") orelse Swag.U32.Max
                firstValue   = catch StrConv.toU32(token.attribute("firstDataCol") orelse "1") orelse Swag.U32.Max
            }
            else if token.isElement("pivotTableStyleInfo")
            {
                let rowHeaders = token.attribute("showRowHeaders")
                let colHeaders = token.attribute("showColHeaders")
                let rowBands   = token.attribute("showRowStripes")
                let colBands   = token.attribute("showColStripes")
                result.appearance.style.name    = token.attribute("name") orelse ""
                result.appearance.rowHeaders    = rowHeaders != "0" and rowHeaders != "false"
                result.appearance.columnHeaders = colHeaders != "0" and colHeaders != "false"
                result.appearance.rowBands      = rowBands == "1" or rowBands == "true"
                result.appearance.columnBands   = colBands == "1" or colBands == "true"
            }
            else if token.isElement("rowFields")
            {
                rowFields = not token.empty
            }
            else if rowFields and token.isElement("field") and result.rows.count < 128
            {
                let index = catch StrConv.toU64(token.attribute("x") orelse "") orelse Swag.U64.Max
                if index < fields.count and not fields[index].isEmpty()
                {
                    result.rows.add(fields[index])
                }
            }
            else if token.isElement("rowItems") and
                    not token.empty and
                    located and
                    firstData > 0 and
                    firstData <= result.range.last.row - result.range.first.row
            {
                result.groups = readPivotGroups(scan, result.range.first.row + firstData, result.range.last.row)
            }
            else if token.isElement("dataField") and result.values.count < 128
            {
                let calculation = token.attribute("showDataAs") orelse "normal"
                ordinaryValues = ordinaryValues and calculation == "normal"
                if let title = token.attribute("name")
                {
                    result.values.add(String.from(title))
                }
            }
        }
        else if token.kind == .End and token.isElement("rowFields")
        {
            rowFields = false
        }
    }

    if scan.damaged or not located or result.name.isEmpty()
    {
        fail Errors.InvalidFormatError{}
    }

    let body = firstData <= result.range.last.row - result.range.first.row + 1 ? firstData : 1
    result.appearance.firstDataRow = result.range.first.row + body
    result.appearance.labelColumns = firstValue <= result.range.last.column - result.range.first.column ? firstValue : 1
    result.appearance.rowStyles    = readPivotRowStyles(source, result.appearance.firstDataRow, result.range.last.row, cast(u32, result.rows.count))
    result.appearance.hasTotalRow  = not result.groups.isEmpty() or pivotStyleHasTotalRow(source)

    if not ordinaryValues or
       result.rows.isEmpty() or
       result.values.isEmpty() or
       firstValue != 1 or
       result.range.first.column == result.range.last.column
    {
        result.groups.clear()
    }

    if not result.groups.isEmpty()
    {
        result.filterHeader = {result.range.first.row + firstData - 1, result.range.first.column}
        result.columns      = readPivotColumns(source, fields, ref result)
    }

    return result
}

private func pivotItemRole(kind: string, repeated, members, fieldCount: u32)->TableStylePart
{
    if kind == "blank"
    {
        return .BlankPivotRow
    }

    if not members or not fieldCount or repeated >= fieldCount
    {
        return .Unknown
    }

    let level = Math.min(repeated + members, 3)
    switch kind
    {
    case "data":
        if repeated + members < fieldCount
        {
            return level == 1 ? .FirstRowSubheading : level == 2 ? .SecondRowSubheading : .ThirdRowSubheading
        }

    case "default", "sum", "countA", "avg", "max", "min",
         "product", "count", "stdDev", "stdDevP", "var", "varP":
        return level == 1 ? .FirstSubtotalRow : level == 2 ? .SecondSubtotalRow : .ThirdSubtotalRow
    }

    return .Unknown
}

// A row item exposes both its explicitly repeated prefix depth and the items written locally.
private func readPivotRowStyles(source: string, first, last, fieldCount: u32)->Array!{PivotStyledRow}
{
    var result: #returntype
    var scan   = Package.Scanner.create(source)
    var token:  Package.Token
    var row    = first
    var inside = false
    while scan.next(ref token) and row <= last
    {
        if token.kind == .Start and token.isElement("rowItems")
        {
            inside = not token.empty
        }
        else if inside and token.kind == .End and token.isElement("rowItems")
        {
            break
        }
        else if inside and token.kind == .Start and token.isElement("i")
        {
            let kind     = token.attribute("t") orelse "data"
            let repeated = catch StrConv.toU32(token.attribute("r") orelse "") orelse 0
            var members  = 0_u32
            if not token.empty
            {
                var item: Package.Token
                while scan.next(ref item)
                {
                    if item.kind == .End and item.isElement("i")
                    {
                        break
                    }

                    if item.kind == .Start and item.isElement("x")
                    {
                        members += 1
                    }
                }
            }

            let part = pivotItemRole(kind, repeated, members, fieldCount)
            if part != .Unknown
            {
                result.add({row, part})
            }

            row += 1
        }
    }

    return result
}

private func pivotStyleHasTotalRow(source: string)->bool
{
    var scan  = Package.Scanner.create(source)
    var token: Package.Token
    var items = false
    var total = false
    while scan.next(ref token)
    {
        if token.kind == .Start and token.isElement("rowItems")
        {
            items = not token.empty
        }
        else if items and token.kind == .Start and token.isElement("i")
        {
            total = token.attribute("t") == "grand"
        }
        else if items and token.kind == .End and token.isElement("rowItems")
        {
            return total
        }
    }

    return false
}

// Each item corresponds to one cached grid row. A repeated prefix extends its current group.
private func readPivotGroups(scan: *Package.Scanner, first, last: u32)->Array!{PivotGroup}
{
    if last - first >= 4096
    {
        return {}
    }

    var groups: #returntype
    var row   = first
    var token:  Package.Token
    var grand = false
    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement("rowItems")
        {
            break
        }

        if token.kind != .Start or not token.isElement("i")
        {
            continue
        }

        if row > last or grand
        {
            return {}
        }

        let kind     = token.attribute("t") orelse "data"
        let repeated = catch StrConv.toU32(token.attribute("r") orelse "0") { return {}; }
        var item     = 0_u32
        if not token.empty
        {
            var next: Package.Token
            var read = false
            while scan.next(ref next)
            {
                if next.kind == .End and next.isElement("i")
                {
                    break
                }

                if not read and next.kind == .Start and next.isElement("x")
                {
                    item = catch StrConv.toU32(next.attribute("v") orelse "0") { return {}; }
                    read = true
                }
            }
        }

        switch kind
        {
        case "data":
            if repeated == 0
            {
                if groups.count >= 256
                {
                    return {}
                }

                groups.add({item, row, row, row})
            }
            else if groups.count and groups.back().total == groups.back().first
            {
                groups[groups.count - 1].last = row
            }
            else
            {
                return {}
            }

        case "default":
            if not groups.count or
               repeated or
               item != groups.back().item or
               groups.back().total != groups.back().first
            {
                return {}
            }

            groups[groups.count - 1].last  = row
            groups[groups.count - 1].total = row

        case "grand":
            grand = row == last
            if not grand
            {
                return {}
            }

        default:
            return {}
        }

        row += 1
    }

    if not grand or groups.isEmpty()
    {
        return {}
    }

    for group in groups where group.last != group.total
    {
        return {}
    }

    return groups
}

private func readPivotColumns(source: string, fields: [..] const String, pivot: *const SavedPivot)->PivotColumns
{
    if pivot.groups.isEmpty() or
       pivot.values.count != 1 or
       pivot.filterHeader.row <= pivot.range.first.row
    {
        return {}
    }

    var scan       = Package.Scanner.create(source)
    var token: Package.Token
    var field      = Swag.U32.Max
    var fieldsOpen = false
    var itemsOpen  = false
    var index      = pivot.range.first.column + 1
    var grand      = false
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if token.isElement("colFields")
            {
                fieldsOpen = not token.empty
            }
            else if fieldsOpen and token.isElement("field")
            {
                if field != Swag.U32.Max
                {
                    return {}
                }

                field = catch StrConv.toU32(token.attribute("x") orelse "") { return {}; }
                if field >= fields.count
                {
                    return {}
                }
            }
            else if token.isElement("colItems")
            {
                itemsOpen = not token.empty
            }
            else if itemsOpen and token.isElement("i")
            {
                if index > pivot.range.last.column or grand or (token.attribute("r") orelse "0") != "0"
                {
                    return {}
                }

                let kind = token.attribute("t") orelse "data"
                if kind == "grand" and index == pivot.range.last.column
                {
                    grand = true
                }
                else if kind != "data"
                {
                    return {}
                }

                index += 1
            }
        }
        else if token.kind == .End
        {
            if token.isElement("colFields")
            {
                fieldsOpen = false
            }
            else if token.isElement("colItems")
            {
                break
            }
        }
    }

    let first = pivot.range.first.column + 1
    if not grand or field >= fields.count or pivot.range.last.column - first < 2
    {
        return {}
    }

    return {field: fields[field],
            header: {pivot.filterHeader.row - 1, first},
            first: first,
            last: pivot.range.last.column - 1}
}

// Move a cached result between presentation cells, preserving the destination style.
private func copyPivotValue(destination: *Cell, value: maybe *const Cell)
{
    destination.text         = value?.text orelse ""
    destination.formula      = ""
    destination.formulaCache = .None
    destination.number       = value?.number orelse 0
    destination.numeric      = value?.numeric orelse false
    destination.boolean      = value?.boolean orelse false
    destination.calendarDate = value?.calendarDate orelse false
    destination.general      = value?.general orelse false
}

private func pivotValue(cells: *const Array!{Cell}, column: u32)->maybe *const Cell
{
    for ref cell in deref cells where cell.column == column and cell.text.count
    {
        return cell
    }

    return null
}

impl SavedPivot
{
    mtd const hasRowFilter()->bool
    {
        return .groups.count > 1 or (not .groups.isEmpty() and not .cache.page and not .cache.choices.isEmpty())
    }

    mtd const groupLabel(sheet: *const Sheet, group: u32)->string
        where result from me or sheet
    {
        if group >= .groups.count
        {
            return ""
        }

        let row = .groups[group].first
        if not .original.isEmpty()
        {
            let columns = ref .original[row - .groups[0].first]
            for ref cell in columns where cell.column == .range.first.column
            {
                return cell.text
            }

            return ""
        }

        let address = Address{row, .range.first.column}
        return sheet.cellAt(address)?.text orelse ""
    }

    private mtd const groupRows()->Array!{Array!{Cell}}
    {
        var result: #returntype
        let first = .groups[0].first
        let group = .groups[.selected]
        for row in group.first until group.last + 1
        {
            result.add(.original[row - first])
        }

        let total = result.emplaceInitAddress()
        deref total = .original.back()
        let subtotal = ref .original[group.total - first]
        for ref cell in deref total where cell.column != .range.first.column
        {
            // For a single group, a normal grand total equals that group's saved subtotal.
            copyPivotValue(cell, pivotValue(subtotal, cell.column))
        }

        return result
    }

    private mtd const columnRows()->Array!{Array!{Cell}}
    {
        var result: #returntype
        let first        = .groups[0].first
        let column       = .columns.selected
        let grand        = ref .original[.original.count - 1]
        var total        = grand
        var includeTotal = false
        for group, index in .groups where .selected == Swag.U32.Max or .selected == index
        {
            let subtotal = ref .original[group.total - first]
            if not pivotValue(subtotal, column)
            {
                continue
            }

            includeTotal = true
            for row in group.first until group.last + 1
            {
                let cells = ref .original[row - first]
                if row == group.first or row == group.total or pivotValue(cells, column)
                {
                    result.add(.projectColumns(cells, pivotValue(cells, column)))
                }
            }

            if .selected == index
            {
                total = subtotal
            }
        }

        let value = includeTotal ? pivotValue(total, column) : null
        result.add(.projectColumns(grand, value, replaceSelected: true))
        return result
    }

    private mtd const projectColumns(cells: *const Array!{Cell}, selected: maybe *const Cell, replaceSelected = false)->Array!{Cell}
    {
        var result: #returntype = deref cells
        let left     = .range.first.column
        let right    = .range.last.column
        var hasGrand = false
        for ref cell in result where cell.column > left
        {
            if cell.column == right
            {
                copyPivotValue(cell, selected)
                hasGrand = true
            }
            else if cell.column != .columns.selected
            {
                copyPivotValue(cell, null)
            }
            else if replaceSelected
            {
                copyPivotValue(cell, selected)
            }
        }

        if selected and not hasGrand
        {
            var grand = deref selected
            grand.column       = right
            grand.formula      = ""
            grand.formulaCache = .None
            result.add(grand)
        }

        return result
    }

    private mtd statusRows(formats: *const CellFormats)->Array!{Array!{Cell}}
    {
        var result: #returntype
        let first = .groups[0].first
        let width = .cache.measures.count
        let label = .cache.choices[.status].label.toString()
        var grand:  Array!{PivotMeasureValue}
        grand.resize(width)
        var hasRecords = false
        for group, index in .groups where .selected == Swag.U32.Max or .selected == index
        {
            let bucket = .status * .groups.count + index
            if not .totals.present[bucket]
            {
                continue
            }

            hasRecords = true
            let values = .totals.values.toSlice()[bucket * width until (bucket + 1) * width]
            for value, measure in values
            {
                grand[measure].add(value, .cache.measures[measure].kind)
            }

            var detailRow = Swag.U32.Max
            for row in group.first + 1 until group.total
            {
                for cell in .original[row - first] where cell.column == .range.first.column
                {
                    if cell.text == label or (not label.count and Utf8.compare(cell.text, "(blank)", .UnicodeNoCase) == 0)
                    {
                        detailRow = row
                    }

                    break
                }

                if detailRow != Swag.U32.Max
                {
                    break
                }
            }

            var cells = .original[group.first - first]
            if detailRow != Swag.U32.Max
            {
                result.add(#move cells)
                cells = .original[detailRow - first]
                .writePivotNumbers(ref cells, values, formats)
                result.add(#move cells)
                cells = .original[group.total - first]
            }

            .writePivotNumbers(ref cells, values, formats)
            result.add(#move cells)
        }

        var totals = .original.back()
        .writePivotNumbers(ref totals, hasRecords ? grand.toSlice() : [], formats)
        result.add(#move totals)
        return result
    }

    private mtd const pageHasResults(groupIndex: u32, member: u32, choices: [..] const u32)->bool
    {
        if groupIndex != Swag.U32.Max and member != .cache.savedGroups[groupIndex]
        {
            return false
        }

        for value, index in .cache.groups where value == member
        {
            for choice in choices where .totals.present[choice * .cache.groups.count + index]
            {
                return true
            }

            return false
        }

        return false
    }

    private mtd const pageRowCount(groupIndex: u32, choices: [..] const u32)->u32
    {
        var count = 1_u32
        for member in .cache.groups where .pageHasResults(groupIndex, member, choices)
        {
            count += 1
        }

        return count
    }

    private mtd pageRows(formats: *const CellFormats)->Array!{Array!{Cell}}
    {
        var result:         #returntype
        let first = .groups[0].first
        let width = .cache.measures.count
        let left  = .range.first.column
        var totals, values: Array!{PivotMeasureValue}
        totals.resize(width)
        values.resize(width)
        let groups = .cache.groups.count
        for ref choice, index in .cache.rowChoices where .pageHasResults(.selected, choice.item, .pageChoices.toSlice())
        {
            for index in values.count
            {
                values[index] = {}
            }

            for member in .pageChoices
            {
                let bucket = member * groups + index
                for measure in width
                {
                    values[measure].add(.totals.values[bucket * width + measure], .cache.measures[measure].kind)
                }
            }

            for value, measure in values
            {
                totals[measure].add(value, .cache.measures[measure].kind)
            }

            // Reuse a saved body row for each style, including groups absent from the saved page.
            var source = 0_u32
            for group, saved in .groups where .cache.savedGroups[saved] == choice.item
            {
                source = group.first - first
                break
            }

            var row   = .original[source]
            var label = choice.label.toString()
            if not label.count
            {
                label = texts().ui_FilterBlank
            }

            if not row.isEmpty() and row[0].column == left
            {
                row[0].text         = label
                row[0].formula      = ""
                row[0].formulaCache = .None
                row[0].numeric      = false
                row[0].boolean      = false
            }
            else
            {
                row.insertAt(0, Cell{column: left, text: label})
            }

            .writePivotNumbers(ref row, values.toSlice(), formats)
            result.add(#move row)
        }

        var grand = .original.back()
        .writePivotNumbers(ref grand, result.isEmpty() ? [] : totals.toSlice(), formats)
        result.add(#move grand)
        return result
    }

    private mtd writePivotNumbers(cells: *Array!{Cell}, values: [..] const PivotMeasureValue, formats: *const CellFormats)
    {
        let left     = .range.first.column
        var position = 0_u64
        for measure, index in .cache.measures
        {
            let column = left + 1 + cast(u32, index)
            while position < cells.count and cells[position].column < column
            {
                position += 1
            }

            if position == cells.count or cells[position].column != column
            {
                var cell = Cell{column: column}
                for cached in .original.back() where cached.column == column
                {
                    cell.style = cached.style
                    break
                }

                cells.insertAt(position, cell)
            }

            let cell = ref cells[position]
            cell.formula      = ""
            cell.formulaCache = .None
            cell.text         = ""
            cell.number       = 0
            cell.numeric      = false
            cell.boolean      = false
            cell.calendarDate = false
            cell.general      = false
            if index < values.count and values[index].hasNumber(measure.kind)
            {
                let value = values[index].number(measure.kind)
                if not Math.isFinite(value)
                {
                    cell.text = "#NUM!"
                    continue
                }

                let raw     = generalNumber(value)
                let display = catch formats.format(raw, cell.style) orelse formatGeneral(raw)
                let text    = display.text.toString()
                if text.count
                {
                    let storage = .generated.reserveInPlace(text.count)
                    Memory.copy(storage, text.buffer, text.count)
                    cell.text = Swag.makeString(storage, text.count)
                }

                cell.number       = value
                cell.numeric      = true
                cell.calendarDate = display.calendarDate
                cell.general      = display.general
            }
        }
    }
}

impl Sheet
{
    mtd const pivotFilterAt(address: Address)->u64
    {
        for ref pivot, index in .pivots where not pivot.groups.isEmpty()
        {
            let row  = pivot.filterHeader
            let col  = pivot.columns.header
            let page = pivot.cache.pageCell
            if (pivot.hasRowFilter() and row.row == address.row and row.column == address.column) or
               (not pivot.columns.field.isEmpty() and
                col.row == address.row and
                col.column == address.column) or
               (pivot.cache.page and page.row == address.row and page.column == address.column)
            {
                return index
            }
        }

        return Swag.U64.Max
    }

    mtd validatePivotGroups()
    {
        for ref pivot in .pivots where not pivot.groups.isEmpty()
        {
            let range = pivot.range
            let first = .findRow(pivot.groups[0].first)
            let last  = .findRow(range.last.row)
            if last >= .rows.count or
               .rows[last].index != range.last.row or
               .rows[first].index != pivot.groups[0].first or
               last - first != range.last.row - pivot.groups[0].first
            {
                pivot.groups.clear()
                pivot.cache   = {}
                pivot.columns = {}
                continue
            }

            if pivot.cache.page
            {
                let page  = pivot.cache.pageCell
                let field = .cellAt({page.row, page.column - 1})
                let saved = .cellAt(page)
                if field and saved and field.text == pivot.cache.fieldName
                {
                    pivot.savedPage = deref saved
                }
                else
                {
                    pivot.cache = {}
                }
            }

            // A focus operation moves only cells in this result. A merge crossing it
            // would leave a different cell or a covered part of a cell at the new address.
            if .nextMerge(range, 0) < .merges.count
            {
                pivot.groups.clear()
                pivot.cache   = {}
                pivot.columns = {}
            }
        }
    }

    mtd setPivotGroup(index: u64, group: u32, formats: *const CellFormats)->bool
    {
        if index >= .pivots.count
        {
            return false
        }

        let pivot = ref .pivots[index]
        if pivot.groups.isEmpty() or
           pivot.selected == group or
           (group != Swag.U32.Max and group >= pivot.groups.count)
        {
            return false
        }

        if pivot.pageEdited and not .ensurePivotRoom(pivot, pivot.pageRowCount(group, pivot.pageChoices.toSlice()))
        {
            return false
        }

        pivot.selected = group
        .applyPivotFilters(pivot, formats)
        return true
    }

    mtd setPivotColumn(index: u64, column: u32, formats: *const CellFormats)->bool
    {
        if index >= .pivots.count
        {
            return false
        }

        let pivot = ref .pivots[index]
        let axis  = ref pivot.columns
        if pivot.groups.isEmpty() or
           axis.field.isEmpty() or
           axis.selected == column or
           (column != Swag.U32.Max and (column < axis.first or column > axis.last))
        {
            return false
        }

        axis.selected = column
        .applyPivotFilters(pivot, formats)
        return true
    }

    mtd setPivotStatus(index: u64, status: u32, formats: *const CellFormats)->bool
    {
        if index >= .pivots.count
        {
            return false
        }

        let pivot = ref .pivots[index]
        if (not pivot.cache.page and pivot.status == status) or
           (status != Swag.U32.Max and (status >= pivot.cache.choices.count or pivot.totals.present.isEmpty()))
        {
            return false
        }

        if pivot.cache.page
        {
            var choices: Array!{u32}
            if status != Swag.U32.Max
            {
                choices.add(status)
            }

            return .setPivotPageChoices(index, choices.toSlice(), status != Swag.U32.Max, formats)
        }

        pivot.status = status
        .applyPivotFilters(pivot, formats)
        return true
    }

    mtd setPivotPageChoices(index: u64, choices: [..] const u32, edited: bool, formats: *const CellFormats)->bool
    {
        if index >= .pivots.count
        {
            return false
        }

        let pivot = ref .pivots[index]
        if not pivot.cache.page or (edited and choices.count and pivot.totals.present.isEmpty())
        {
            return false
        }

        var valid: Array!{u32}
        if edited
        {
            // Use saved member order, with each cache bucket contributing at most once.
            for member in pivot.cache.choices.count where Slice.contains(choices, cast(u32, member))
            {
                valid.add(cast(u32, member))
            }

            if not .ensurePivotRoom(pivot, pivot.pageRowCount(pivot.selected, valid.toSlice()))
            {
                return false
            }
        }

        pivot.pageChoices = #move valid
        pivot.pageEdited  = edited
        .applyPivotFilters(pivot, formats)
        .updatePivotPageCell(pivot)
        return true
    }

    private mtd applyPivotFilters(pivot: *SavedPivot, formats: *const CellFormats)
    {
        let first    = pivot.groups[0].first
        let last     = pivot.range.last.row
        let rowIndex = .findRow(first)
        let left     = pivot.range.first.column
        let right    = pivot.range.last.column
        if pivot.original.isEmpty()
        {
            for row in first until last + 1
            {
                let saved = pivot.original.emplaceInitAddress()
                for cell in .rows[rowIndex + row - first].cells where cell.column >= left and cell.column <= right
                {
                    saved.add(cell)
                }
            }
        }

        pivot.generated.clear()
        if pivot.selected == Swag.U32.Max and
           pivot.status == Swag.U32.Max and
           pivot.columns.selected == Swag.U32.Max and
           not pivot.pageEdited
        {
            .replacePivotRows(pivot, rowIndex, pivot.original.toSlice())
            pivot.original.clear()
            return
        }

        let rows = pivot.columns.selected != Swag.U32.Max ? pivot.columnRows() :
                   pivot.pageEdited ? pivot.pageRows(formats) :
                   pivot.status != Swag.U32.Max ? pivot.statusRows(formats) : pivot.groupRows()
        .replacePivotRows(pivot, rowIndex, rows.toSlice())
    }

    private mtd replacePivotRows(pivot: *SavedPivot, firstRow: u64, rows: [..] const Array!{Cell})
    {
        let left     = pivot.range.first.column
        let right    = pivot.range.last.column
        let occupied = Math.max(Math.max(pivot.original.count, pivot.projectedRows), rows.count)
        for offset in occupied
        {
            let cells = ref .rows[firstRow + offset].cells
            var start = 0_u64
            while start < cells.count and cells[start].column < left
            {
                start += 1
            }

            var end = start
            while end < cells.count and cells[end].column <= right
            {
                end += 1
            }

            cells.remove(start, end - start)
            if offset < rows.count
            {
                cells.insertAt(start, rows[offset].toSlice())
            }
        }

        pivot.projectedRows = cast(u32, rows.count)
        .releasePivotRoom()
    }

    // Results can extend into empty worksheet cells. Never replace neighboring authored content.
    private mtd ensurePivotRoom(pivot: *const SavedPivot, needed: u32)->bool
    {
        let start = pivot.groups[0].first
        let saved = pivot.range.last.row - start + 1
        let used  = Math.max(saved, pivot.projectedRows)
        if needed <= used
        {
            return true
        }

        let first = start + used
        let end   = start + needed
        let left  = pivot.range.first.column
        let right = pivot.range.last.column
        if end > 1_048_576
        {
            return false
        }

        for ref other in .pivots where other != pivot
        {
            var bottom = other.range.last.row
            if not other.groups.isEmpty() and other.projectedRows
            {
                bottom = Math.max(bottom, other.groups[0].first + other.projectedRows - 1)
            }

            let page = other.cache.pageCell
            if (bottom >= first and
                other.range.first.row < end and
                other.range.last.column >= left and
                other.range.first.column <= right) or
               (other.cache.page and
                page.row >= first and
                page.row < end and
                page.column >= left and
                page.column <= right)
            {
                return false
            }
        }

        if .nextMerge({{first, left}, {end - 1, right}}, 0) < .merges.count
        {
            return false
        }

        for note in .notes where note.address.row >= first and
                                 note.address.row < end and
                                 note.address.column >= left and
                                 note.address.column <= right
        {
            return false
        }

        for row in first until end
        {
            let position = .findRow(row)
            if position < .rows.count and .rows[position].index == row
            {
                for cell in .rows[position].cells where cell.column >= left and cell.column <= right
                {
                    return false
                }
            }
        }

        if not .pivotBaseRows
        {
            .pivotBaseRows = .rowCount
        }

        for row in first until end
        {
            let position = .findRow(row)
            if position == .rows.count or .rows[position].index != row
            {
                .rows.insertAt(position, Row{index: row, height: .defaultRowHeight})
                .pivotExtraRows.add(row)
            }
        }

        .rowCount = Math.max(.rowCount, end)
        return true
    }

    private mtd releasePivotRoom()
    {
        if not .pivotBaseRows
        {
            return
        }

        var index = .pivotExtraRows.count
        while index
        {
            index -= 1
            let row      = .pivotExtraRows[index]
            let position = .findRow(row)
            if position < .rows.count and
               .rows[position].index == row and
               .rows[position].cells.isEmpty()
            {
                .rows.removeAtOrdered(position)
                .pivotExtraRows.removeAtOrdered(index)
            }
        }

        .rowCount = Math.max(.pivotBaseRows, .rows.back().index + 1)
    }

    private mtd updatePivotPageCell(pivot: *const SavedPivot)
    {
        let header = pivot.cache.pageCell
        let row    = .findRow(header.row)
        for ref cell in .rows[row].cells where cell.column == header.column
        {
            if not pivot.pageEdited
            {
                deref cell = pivot.savedPage
                return
            }

            cell.formula      = ""
            cell.formulaCache = .None
            cell.numeric      = false
            cell.boolean      = false
            cell.calendarDate = false
            let choices = pivot.pageChoices.count
            switch
            {
            case choices == 1:
                let choice = ref pivot.cache.choices[pivot.pageChoices[0]]
                cell.text = choice.label.isEmpty() ? texts().ui_FilterBlank : choice.label.toString()

            case choices == pivot.cache.choices.count:
                cell.text = texts().ui_PivotAll

            case choices == 0:
                cell.text = texts().ui_PivotNone

            default:
                cell.text = texts().ui_PivotMultiple
            }

            return
        }
    }
}

func readWorksheetPivots(parts: *const Package.PartReader, sheetPath: string, formats: *const CellFormats)->Array!{SavedPivot} fail
{
    var result: #returntype
    let links = try parts.relationships(sheetPath)
    for link in links where Utf8.endsWith(link.kind, "/pivotTable")
    {
        if result.count >= 64
        {
            break
        }

        let source     = catch parts.text(link.path, limit: 2 * 1024 * 1024) { continue; }
        let cacheLinks = catch parts.relationships(link.path) orelse {}
        let cachePath  = Package.relationshipPath(cacheLinks.toSlice(), "/pivotCacheDefinition")
        let cache      = cachePath.isEmpty() ? String{} : catch parts.text(cachePath, limit: 4 * 1024 * 1024) orelse String{}
        let fields     = readPivotFields(cache)
        var pivot      = catch readSavedPivot(source, fields.toSlice()) { continue; }
        if not pivot.groups.isEmpty()
        {
            let recordsLinks = catch parts.relationships(cachePath) orelse {}
            let records      = Package.relationshipPath(recordsLinks.toSlice(), "/pivotCacheRecords")
            if not records.isEmpty()
            {
                pivot.cache = readPivotCachePlan(source, cache, fields.toSlice(), ref pivot, formats)
                if not pivot.cache.choices.isEmpty()
                {
                    pivot.cache.records = records
                }
            }
        }

        result.add(#move pivot)
    }

    return result
}
