#global internal
#global namespace Viewers.Xlsx

using Core

struct PivotCacheChoice
{
    item:  u32
    label: String
}

struct PivotCacheMeasure
{
    field: u32
    count: bool
}

// Keeps only the input fields and saved members needed to filter a nested row field.
struct PivotCachePlan
{
    records:   String
    fields:    u32
    rowFields: [2] u32
    groups:    Array!{u32}
    choices:   Array!{PivotCacheChoice}
    measures:  Array!{PivotCacheMeasure}
}

struct PivotCacheTotals
{
    present: Array!{bool}
    numbers: Array!{f64}
}

private func readPivotRowItems(source: string, field: u32)->Array!{u32}
{
    var result: #returntype
    var scan   = Package.Scanner.create(source)
    var token:  Package.Token
    var index  = Swag.U32.Max
    var active = false
    var items  = false
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if token.isElement("pivotField")
            {
                index += 1
                active = index == field and not token.empty
            }
            else if active and token.isElement("items")
            {
                items = not token.empty
            }
            else if items and token.isElement("item")
            {
                let kind = token.attribute("t") orelse "data"
                let hidden = token.attribute("h") == "1" or token.attribute("h") == "true" or
                             token.attribute("m") == "1" or token.attribute("m") == "true"
                let item = catch StrConv.toU32(token.attribute("x") orelse "0") orelse Swag.U32.Max
                result.add(kind == "data" and not hidden ? item : Swag.U32.Max)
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

private func readPivotCacheChoices(source: string, field: u32, allowed: [..] const u32)->Array!{PivotCacheChoice}
{
    var sharedValues: Array!{PivotCacheChoice}
    var scan   = Package.Scanner.create(source)
    var token:  Package.Token
    var column = Swag.U32.Max
    var item   = 0_u32
    var active = false
    var shared = false
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if token.isElement("cacheField")
            {
                column += 1
                active = column == field and not token.empty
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

func readPivotCachePlan(source, cache: string, fields: u64, pivot: *const SavedPivot)->PivotCachePlan
{
    var result: #returntype
    var scan = Package.Scanner.create(source)
    var token: Package.Token
    var rowFields = false
    var colFields = false
    var colItems  = false
    var rowCount  = 0_u64
    var colCount  = 0_u64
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
            else if rowFields and token.isElement("field")
            {
                let field = catch StrConv.toU32(token.attribute("x") orelse "") { return {}; }
                if rowCount >= 2 or field >= fields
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
                if measure != colCount or (token.attribute("t") orelse "data") != "data"
                {
                    return {}
                }

                colCount += 1
            }
            else if token.isElement("dataField")
            {
                let field = catch StrConv.toU32(token.attribute("fld") orelse "") { return {}; }
                let kind  = token.attribute("subtotal") orelse "sum"
                if field >= fields or (kind != "sum" and kind != "count")
                {
                    return {}
                }

                result.measures.add({field, kind == "count"})
            }
            else if (token.isElement("pageFields") or token.isElement("filters")) and not token.empty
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
        }
    }

    if rowCount != 2 or result.rowFields[0] == result.rowFields[1] or result.measures.isEmpty() or
       result.measures.count != pivot.range.last.column - pivot.range.first.column or
       (colCount and colCount != result.measures.count)
    {
        return {}
    }

    let primary = readPivotRowItems(source, result.rowFields[0])
    let allowed = readPivotRowItems(source, result.rowFields[1])
    for group in pivot.groups
    {
        if group.item >= primary.count or primary[group.item] == Swag.U32.Max
        {
            return {}
        }

        result.groups.add(primary[group.item])
    }

    result.choices = readPivotCacheChoices(cache, result.rowFields[1], allowed.toSlice())
    if result.choices.count < 2 or result.choices.count > 256 or
       result.groups.count * result.choices.count * result.measures.count > 262_144
    {
        return {}
    }

    result.fields = cast(u32, fields)
    return result
}

func readPivotCacheTotals(source: string, plan: *const PivotCachePlan)->PivotCacheTotals fail
{
    var result: #returntype
    let groups = plan.groups.count
    let width  = plan.measures.count
    result.present.resize(groups * plan.choices.count)
    result.numbers.resize(result.present.count * width)

    var values: Array!{f64}
    values.resize(width)
    var scan = Package.Scanner.create(source)
    var token: Package.Token
    var column: u32
    var primary: u32
    var secondary: u32
    var depth = 0_u32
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

                    for measure, index in plan.measures where measure.field == column
                    {
                        if token.isElement("x") or (not measure.count and token.isElement("e"))
                        {
                            fail Errors.UnsupportedFormatError{}
                        }

                        var value = 0.0_f64
                        if measure.count
                        {
                            value = token.isElement("m") ? 0 : 1
                        }
                        else if token.isElement("n")
                        {
                            value = try StrConv.toF64(token.attribute("v") orelse "")
                            if not Math.isFinite(value)
                            {
                                fail Errors.InvalidFormatError{}
                            }
                        }

                        values[index] = value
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
                            result.numbers[bucket * width + measure] += value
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
    let parts   = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge}
    let records = try parts.text(plan.records, limit: 32 * 1024 * 1024)
    return try readPivotCacheTotals(records, plan)
}
