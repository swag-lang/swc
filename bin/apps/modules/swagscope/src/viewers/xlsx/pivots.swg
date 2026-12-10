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

struct SavedPivot
{
    name:   String
    range:  MergedCells
    rows:   Array!{String}
    values: Array!{String}

    groups:   Array!{PivotGroup}
    original: Array!{Array!{Cell}}
    selected: u32 = Swag.U32.Max
}

func readPivotFields(source: string)->Array!{String}
{
    var result: #returntype
    var scan = Package.Scanner.create(source)
    var token: Package.Token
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
    var scan = Package.Scanner.create(source)
    var token: Package.Token
    var located = false
    var rowFields = false
    var firstData = Swag.U32.Max
    var ordinaryValues = true
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if result.name.isEmpty() and token.isElement("pivotTableDefinition")
            {
                result.name = token.attribute("name") orelse ""
            }
            else if token.isElement("location")
            {
                result.range = try conditionalRange(token.attribute("ref") orelse "")
                located = true
                firstData = catch StrConv.toU32(token.attribute("firstDataRow") orelse "") orelse Swag.U32.Max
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
            else if token.isElement("colFields") and not token.empty
            {
                let valueAxis = readPivotValueAxis(scan)
                ordinaryValues = ordinaryValues and valueAxis
            }
            else if token.isElement("rowItems") and not token.empty and located and firstData > 0 and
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

    if not ordinaryValues or result.rows.isEmpty() or result.values.isEmpty() or
       result.values.count != result.range.last.column - result.range.first.column
    {
        result.groups.clear()
    }

    return result
}

// The synthetic values field (-2) only places measures on the column axis.
private func readPivotValueAxis(scan: *Package.Scanner)->bool
{
    var supported = true
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement("colFields")
        {
            return supported
        }

        if token.kind == .Start and token.isElement("field")
        {
            supported = supported and token.attribute("x") == "-2"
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
    var row = first
    var token: Package.Token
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

        let kind = token.attribute("t") orelse "data"
        let repeated = catch StrConv.toU32(token.attribute("r") orelse "0") { return {}; }
        var item = 0_u32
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
            if not groups.count or repeated or item != groups.back().item or groups.back().total != groups.back().first
            {
                return {}
            }

            groups[groups.count - 1].last = row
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

    if not grand or groups.count < 2
    {
        return {}
    }

    for group in groups where group.last != group.total
    {
        return {}
    }

    return groups
}

impl SavedPivot
{
    mtd const groupLabel(sheet: *const Sheet, group: u32)->string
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
}

impl Sheet
{
    mtd const pivotFilterAt(address: Address)->u64
    {
        for ref pivot, index in .pivots where not pivot.groups.isEmpty() and
                                           pivot.range.first.row == address.row and
                                           pivot.range.first.column == address.column
        {
            return index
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
            if last >= .rows.count or .rows[last].index != range.last.row or
               .rows[first].index != pivot.groups[0].first or
               last - first != range.last.row - pivot.groups[0].first
            {
                pivot.groups.clear()
                continue
            }

            // A focus operation moves only cells in this result. A merge crossing it
            // would leave a different cell or a covered part of a cell at the new address.
            for merge in .merges where merge.last.row >= range.first.row and merge.first.row <= range.last.row and
                                       merge.last.column >= range.first.column and merge.first.column <= range.last.column
            {
                pivot.groups.clear()
                break
            }
        }
    }

    mtd setPivotGroup(index: u64, group: u32)->bool
    {
        if index >= .pivots.count
        {
            return false
        }

        let pivot = ref .pivots[index]
        if pivot.groups.isEmpty() or pivot.selected == group or
           (group != Swag.U32.Max and group >= pivot.groups.count)
        {
            return false
        }

        let first = pivot.groups[0].first
        let last  = pivot.range.last.row
        let rowIndex = .findRow(first)
        let left  = pivot.range.first.column
        let right = pivot.range.last.column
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

        var total: Array!{Cell}
        var totalRow = last
        var selected: PivotGroup
        if group != Swag.U32.Max
        {
            selected = pivot.groups[group]
            totalRow = first + selected.last - selected.first + 1
            total = pivot.original[last - first]
            let subtotal = ref pivot.original[selected.total - first]
            for ref cell in total where cell.column != left
            {
                // Keep the authored total's style. For a single group, each normal
                // measure of the total equals that group's saved subtotal.
                cell.text = ""
                cell.number = 0
                cell.numeric = false
                for value in deref subtotal where value.column == cell.column
                {
                    cell.text = value.text
                    cell.number = value.number
                    cell.numeric = value.numeric
                    break
                }
            }
        }

        for row in first until last + 1
        {
            let cells = ref .rows[rowIndex + row - first].cells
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
            if group == Swag.U32.Max
            {
                cells.insertAt(start, pivot.original[row - first].toSlice())
            }
            else if row < totalRow
            {
                let source = selected.first - first + (row - first)
                cells.insertAt(start, pivot.original[source].toSlice())
            }
            else if row == totalRow
            {
                cells.insertAt(start, total.toSlice())
            }
        }

        pivot.selected = group
        if group == Swag.U32.Max
        {
            pivot.original.clear()
        }

        return true
    }
}

func readWorksheetPivots(parts: *const Package.PartReader, sheetPath: string)->Array!{SavedPivot} fail
{
    var result: #returntype
    let links = try parts.relationships(sheetPath)
    for link in links where Utf8.endsWith(link.kind, "/pivotTable")
    {
        if result.count >= 64
        {
            break
        }

        let source = catch parts.text(link.path, limit: 2 * 1024 * 1024) { continue; }
        let cacheLinks = catch parts.relationships(link.path) orelse {}
        let cachePath = Package.relationshipPath(cacheLinks.toSlice(), "/pivotCacheDefinition")
        var fields: Array!{String}
        if not cachePath.isEmpty()
        {
            let cache = catch parts.text(cachePath, limit: 4 * 1024 * 1024) orelse String{}
            fields = readPivotFields(cache)
        }

        let pivot = catch readSavedPivot(source, fields.toSlice()) { continue; }
        result.add(pivot)
    }

    return result
}
