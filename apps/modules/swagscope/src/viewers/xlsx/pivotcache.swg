#global internal
#global namespace Viewers.Xlsx

using Core

struct PivotCacheChoice
{
    item:  u32
    label: String
    saved: bool
}

enum PivotMeasureKind
{
    Unknown
    Sum
    Count
    CountNumbers
    Average
    Minimum
    Maximum
}

private enum PivotScalarKind
{
    Missing
    Text
    Number
    Error
}

private struct PivotScalar
{
    kind:   PivotScalarKind
    number: f64
}

struct PivotCacheMeasure
{
    field: u32
    kind:  PivotMeasureKind
    private shared: Array!{PivotScalar}
}

struct PivotMeasureValue
{
    amount:  f64
    samples: u64
}

impl PivotMeasureValue
{
    mtd add(other: PivotMeasureValue, kind: PivotMeasureKind)
    {
        if not other.samples
        {
            return
        }

        if .samples and kind == .Minimum
        {
            .amount = Math.min(.amount, other.amount)
        }
        else if .samples and kind == .Maximum
        {
            .amount = Math.max(.amount, other.amount)
        }
        else
        {
            .amount += other.amount
        }

        .samples += other.samples
    }

    mtd const hasNumber(kind: PivotMeasureKind)->bool => .samples > 0 or kind == .Sum

    mtd const number(kind: PivotMeasureKind)->f64
    {
        return kind == .Average and .samples ? .amount / cast(f64, .samples) : .amount
    }
}

private func pivotMeasureKind(name: string)->PivotMeasureKind
{
    switch name
    {
    case "sum":       return .Sum
    case "count":     return .Count
    case "countNums": return .CountNumbers
    case "average":   return .Average
    case "min":       return .Minimum
    case "max":       return .Maximum
    default:          return .Unknown
    }
}

private func pivotScalar(token: *const Package.Token, date1904: bool)->PivotScalar fail
{
    if token.isElement("n") or token.isElement("d")
    {
        let value  = token.attribute("v") orelse ""
        let number = token.isElement("d") ? try pivotDateNumber(value, date1904) : try StrConv.toF64(value)
        if not Math.isFinite(number)
        {
            fail Errors.InvalidFormatError{}
        }

        return {.Number, number}
    }

    if token.isElement("m")
    {
        return {}
    }

    return {token.isElement("e") ? .Error : .Text}
}

private func readPivotSharedValues(source: string, field: u32, date1904: bool)->Array!{PivotScalar} fail
{
    var result: #returntype
    var scan   = Package.Scanner.create(source)
    var token:  Package.Token
    var column = 0_u32
    var active = false
    var shared = false
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if token.isElement("cacheField")
            {
                active = column == field and not token.empty
                column += 1
            }
            else if active and token.isElement("sharedItems")
            {
                shared = not token.empty
            }
            else if shared
            {
                result.add(try pivotScalar(ref token, date1904))
            }
        }
        else if token.kind == .End
        {
            if (shared and token.isElement("sharedItems")) or (active and token.isElement("cacheField"))
            {
                break
            }
        }
    }

    return result
}

private impl PivotCacheMeasure
{
    mtd const readValue(token: *const Package.Token, date1904: bool)->PivotMeasureValue fail
    {
        var scalar: PivotScalar
        if token.isElement("x")
        {
            let item = try StrConv.toU32(token.attribute("v") orelse "")
            if item >= .shared.count
            {
                fail Errors.InvalidFormatError{}
            }

            scalar = .shared[item]
        }
        else
        {
            scalar = try pivotScalar(token, date1904)
        }

        if .kind == .Count
        {
            return scalar.kind == .Missing ? PivotMeasureValue{} : {1, 1}
        }

        if .kind == .CountNumbers
        {
            return scalar.kind == .Number ? PivotMeasureValue{1, 1} : {}
        }

        if scalar.kind == .Error
        {
            fail Errors.UnsupportedFormatError{}
        }

        return scalar.kind == .Number ? PivotMeasureValue{scalar.number, 1} : {}
    }
}

// Keeps only the input fields and saved members needed to filter a nested row field.
struct PivotCachePlan
{
    records:           String
    fieldName:         String
    page:              bool
    date1904:          bool
    pageCell:          Address
    savedPageFiltered: bool
    rowChoices:        Array!{PivotCacheChoice}
    fields:            u32
    rowFields:         [2] u32
    groups:            Array!{u32}
    savedGroups:       Array!{u32}
    choices:           Array!{PivotCacheChoice}
    measures:          Array!{PivotCacheMeasure}
}

struct PivotCacheTotals
{
    present: Array!{bool}
    values:  Array!{PivotMeasureValue}
}

private func readPivotRowItems(source: string, field: u32, allowHidden = false)->Array!{u32}
{
    var result: #returntype
    var scan   = Package.Scanner.create(source)
    var token:  Package.Token
    var index  = 0_u32
    var active = false
    var items  = false
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if token.isElement("pivotField")
            {
                active = index == field and not token.empty
                index  += 1
            }
            else if active and token.isElement("items")
            {
                items = not token.empty
            }
            else if items and token.isElement("item")
            {
                let kind    = token.attribute("t") orelse "data"
                let hidden  = not allowHidden and (token.attribute("h") == "1" or token.attribute("h") == "true")
                let missing = token.attribute("m") == "1" or token.attribute("m") == "true"
                let item    = catch StrConv.toU32(token.attribute("x") orelse "0") orelse Swag.U32.Max
                result.add(kind == "data" and not hidden and not missing ? item : Swag.U32.Max)
            }
        }
        else if token.kind == .End
        {
            if items and token.isElement("items")
            {
                break
            }

            if active and token.isElement("pivotField")
            {
                break
            }
        }
    }

    return result
}

private func readPivotCacheChoices(source: string, field: u32, allowed: [..] const u32, formats: *const CellFormats)->Array!{PivotCacheChoice}
{
    var sharedValues: Array!{PivotCacheChoice}
    var scan   = Package.Scanner.create(source)
    var token:        Package.Token
    var column = 0_u32
    var item   = 0_u32
    var format = 0_u32
    var active = false
    var shared = false
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if token.isElement("cacheField")
            {
                active = column == field and not token.empty
                column += 1
                if active
                {
                    format = catch StrConv.toU32(token.attribute("numFmtId") orelse "0") orelse 0
                }
            }
            else if active and token.isElement("sharedItems")
            {
                shared = not token.empty
            }
            else if shared and Slice.contains(allowed, item)
            {
                if token.isElement("m")
                {
                    sharedValues.add({item, {}})
                }
                else if token.isElement("s")
                {
                    sharedValues.add({item, String.from(token.attribute("v") orelse "")})
                }
                else if token.isElement("d")
                {
                    let stored = token.attribute("v") orelse ""
                    sharedValues.add({item, pivotDateLabel(stored, format, formats)})
                }
                else if token.isElement("n")
                {
                    let stored = token.attribute("v") orelse ""
                    sharedValues.add({item, formats.formatId(stored, format).text})
                }
                else
                {
                    return {}
                }

                item += 1
            }
            else if shared
            {
                item += 1
            }
        }
        else if token.kind == .End
        {
            if shared and token.isElement("sharedItems")
            {
                break
            }

            if active and token.isElement("cacheField")
            {
                break
            }
        }
    }

    var result: #returntype
    for member in allowed where member != Swag.U32.Max
    {
        for ref value in sharedValues where value.item == member
        {
            result.add(deref value)
            break
        }
    }

    return result
}

// Cache date members are ISO dates. Convert them to the workbook's serial system.
private func pivotDateNumber(stored: string, date1904: bool)->f64 fail
{
    var time = String.from(stored)
    time.replace('T'_rune, " ")
    let parsed = try Time.DateTime.parse(time)
    if parsed.eat != time.count
    {
        fail Errors.InvalidFormatError{}
    }

    let epoch = date1904 ? Time.DateTime{year: 1904, month: 1, day: 1} : Time.DateTime{year: 1899, month: 12, day: 31}
    let start = Time.Timestamp.fromDateTime(epoch).ticks
    let ticks = Time.Timestamp.fromDateTime(parsed.value).ticks
    if ticks < start
    {
        fail Errors.InvalidFormatError{}
    }

    var days = cast(f64, ticks - start) / cast(f64, Time.TicksPerDay)
    if not date1904 and days >= 60
    {
        days += 1
    }

    return days
}

private func pivotDateLabel(stored: string, format: u32, formats: *const CellFormats)->String
{
    if format == 0
    {
        return String.from(stored.count == 19 and Utf8.endsWith(stored, "T00:00:00") ? stored[until 10] : stored)
    }

    let serial = catch pivotDateNumber(stored, formats.date1904) { return String.from(stored); }
    return formats.formatId(generalNumber(serial), format).text
}

func readPivotCachePlan(source, cache: string, fields: [..] const String, pivot: *const SavedPivot, formats: *const CellFormats)->PivotCachePlan
{
    var result: #returntype
    var scan        = Package.Scanner.create(source)
    var token:  Package.Token
    var rowFields   = false
    var colFields   = false
    var colItems    = false
    var pageFields  = false
    var pageField   = Swag.U32.Max
    var savedItem   = Swag.U32.Max
    var rowCount    = 0_u64
    var colCount    = 0_u64
    var singleGrand = false
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if token.isElement("rowFields")
            {
                rowFields = not token.empty
            }
            else if token.isElement("colFields")
            {
                colFields = not token.empty
            }
            else if token.isElement("colItems")
            {
                colItems = not token.empty
            }
            else if token.isElement("pageFields")
            {
                pageFields = not token.empty
            }
            else if pageFields and token.isElement("pageField")
            {
                if pageField != Swag.U32.Max
                {
                    return {}
                }

                pageField = catch StrConv.toU32(token.attribute("fld") orelse "") { return {}; }
                savedItem = catch StrConv.toU32(token.attribute("item") orelse "") orelse Swag.U32.Max
                if pageField >= fields.count
                {
                    return {}
                }
            }
            else if rowFields and token.isElement("field")
            {
                let field = catch StrConv.toU32(token.attribute("x") orelse "") { return {}; }
                if rowCount >= 2 or field >= fields.count
                {
                    return {}
                }

                result.rowFields[rowCount] = field
                rowCount += 1
            }
            else if colFields and token.isElement("field")
            {
                if token.attribute("x") != "-2"
                {
                    return {}
                }
            }
            else if colItems and token.isElement("i")
            {
                let measure = catch StrConv.toU32(token.attribute("i") orelse "0") { return {}; }
                let kind    = token.attribute("t") orelse "data"
                if measure != colCount or (kind != "data" and (kind != "grand" or colCount != 0))
                {
                    return {}
                }

                singleGrand = singleGrand or kind == "grand"
                colCount    += 1
            }
            else if token.isElement("dataField")
            {
                let field = catch StrConv.toU32(token.attribute("fld") orelse "") { return {}; }
                let kind  = pivotMeasureKind(token.attribute("subtotal") orelse "sum")
                if field >= fields.count or kind == .Unknown
                {
                    return {}
                }

                result.measures.add({field: field, kind: kind})
            }
            else if token.isElement("filters") and not token.empty
            {
                return {}
            }
        }
        else if token.kind == .End
        {
            if token.isElement("rowFields")
            {
                rowFields = false
            }
            else if token.isElement("colFields")
            {
                colFields = false
            }
            else if token.isElement("colItems")
            {
                colItems = false
            }
            else if token.isElement("pageFields")
            {
                pageFields = false
            }
        }
    }

    if result.measures.isEmpty() or
       result.measures.count != pivot.range.last.column - pivot.range.first.column or
       (colCount and colCount != result.measures.count) or
       (singleGrand and colCount != 1)
    {
        return {}
    }

    let primary = readPivotRowItems(source, result.rowFields[0])
    for group in pivot.groups
    {
        if group.item >= primary.count or primary[group.item] == Swag.U32.Max
        {
            return {}
        }

        result.savedGroups.add(primary[group.item])
    }

    if pageField != Swag.U32.Max
    {
        if rowCount != 1 or pageField == result.rowFields[0] or pivot.range.first.row < 2
        {
            return {}
        }

        result.page         = true
        result.pageCell     = {pivot.range.first.row - 2, pivot.range.first.column + 1}
        result.rowFields[1] = pageField
        result.rowChoices   = readPivotCacheChoices(cache, result.rowFields[0], primary.toSlice(), formats)
        for ref choice in result.rowChoices
        {
            result.groups.add(choice.item)
        }
    }
    else
    {
        if rowCount != 2 or result.rowFields[0] == result.rowFields[1]
        {
            return {}
        }

        result.groups = result.savedGroups
    }

    let secondary = result.rowFields[1]
    result.fieldName = fields[secondary]
    let allowed = readPivotRowItems(source, secondary, allowHidden: result.page)
    result.choices = readPivotCacheChoices(cache, secondary, allowed.toSlice(), formats)
    if result.page
    {
        let saved = readPivotRowItems(source, secondary)
        for ref choice in result.choices
        {
            choice.saved = savedItem < allowed.count ? allowed[savedItem] == choice.item : Slice.contains(saved.toSlice(), choice.item)
            result.savedPageFiltered = result.savedPageFiltered or not choice.saved
        }
    }

    if result.groups.isEmpty() or
       result.choices.count < 2 or
       result.choices.count > 256 or
       result.groups.count * result.choices.count * result.measures.count > 262_144
    {
        return {}
    }

    for ref measure in result.measures
    {
        measure.shared = catch readPivotSharedValues(cache, measure.field, formats.date1904) { return {}; }
    }

    result.date1904 = formats.date1904
    result.fields   = cast(u32, fields.count)
    return result
}

func readPivotCacheTotals(source: string, plan: *const PivotCachePlan)->PivotCacheTotals fail
{
    var result: #returntype
    let groups = plan.groups.count
    let width  = plan.measures.count
    result.present.resize(groups * plan.choices.count)
    result.values.resize(result.present.count * width)

    var values: Array!{PivotMeasureValue}
    values.resize(width)
    var scan    = Package.Scanner.create(source)
    var token:     Package.Token
    var column:    u32
    var primary:   u32
    var secondary: u32
    var depth   = 0_u32
    var records = 0_u32
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if depth == 0 and token.isElement("r")
            {
                if token.empty
                {
                    fail Errors.InvalidFormatError{}
                }

                depth     = 1
                column    = 0
                primary   = Swag.U32.Max
                secondary = Swag.U32.Max
            }
            else if depth
            {
                if depth == 1
                {
                    if column == plan.rowFields[0] or column == plan.rowFields[1]
                    {
                        if not token.isElement("x")
                        {
                            fail Errors.UnsupportedFormatError{}
                        }

                        let member = try StrConv.toU32(token.attribute("v") orelse "")
                        if column == plan.rowFields[0]
                        {
                            primary = member
                        }
                        else
                        {
                            secondary = member
                        }
                    }

                    for ref measure, index in plan.measures where measure.field == column
                    {
                        values[index] = try measure.readValue(ref token, plan.date1904)
                    }

                    column += 1
                }

                if not token.empty
                {
                    depth += 1
                }
            }
        }
        else if token.kind == .End and depth
        {
            depth -= 1
            if depth == 0
            {
                if column != plan.fields or not token.isElement("r")
                {
                    fail Errors.InvalidFormatError{}
                }

                records += 1
                for item, group in plan.groups where item == primary
                {
                    for choice, status in plan.choices where choice.item == secondary
                    {
                        let bucket = status * groups + group
                        result.present[bucket] = true
                        for value, measure in values
                        {
                            result.values[bucket * width + measure].add(value, plan.measures[measure].kind)
                        }

                        break
                    }

                    break
                }
            }
        }
    }

    if scan.damaged or depth or not records
    {
        fail Errors.InvalidFormatError{}
    }

    return result
}

func loadPivotCacheTotals(fileName: string, plan: *const PivotCachePlan)->PivotCacheTotals fail
{
    let archive = try Archive.Zip.load(fileName)
    let parts   = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge, opcNames: true}
    let records = try parts.text(plan.records, limit: 32 * 1024 * 1024)
    return try readPivotCacheTotals(records, plan)
}
