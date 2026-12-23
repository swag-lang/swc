#global internal
#global namespace Viewers.Xlsx

using Core

private const MaxDataBars = 256

private struct DataBarLimit
{
    kind:  String
    value: String
}

struct DataBarSource
{
    id:        String
    ranges:    String
    limits:    [2] DataBarLimit
    count:     u32
    color:     u32
    negative:  u32
    minLength: f32 = -1
    maxLength: f32 = -1
    showValue: s8  = -1
    gradient:  s8  = -1
    extension: bool
}

struct DataBar
{
    range:     MergedCells
    lower:     f64
    upper:     f64
    color:     u32
    negative:  u32
    minLength: f32
    maxLength: f32
    showValue: bool
    gradient:  bool
}

impl DataBar
{
    mtd const fraction(number: f64)->f32
    {
        let span  = .upper - .lower
        let ratio = span > 0 ? Math.clamp((number - .lower) / span, 0, 1) : 1
        return Math.lerp(.minLength, .maxLength, cast(f32, ratio))
    }
}

private func readBarPercent(token: *const Package.Token, key: string)->f32
{
    if let raw = token.attribute(key)
    {
        let value = catch StrConv.toF64(raw) { return -1 }
        if Math.isFinite(value) and value >= 0 and value <= 100
        {
            return cast(f32, value / 100)
        }
    }

    return -1
}

private func readBarBool(token: *const Package.Token, key: string)->s8
{
    if let raw = token.attribute(key)
    {
        return raw != "0" and raw != "false" ? 1 : 0
    }

    return -1
}

private func readDataBarSources(source: string, colors: *const CellColors)->Array!{DataBarSource}
{
    var result:  #returntype
    var current: DataBarSource
    var group:   String
    var from = 0_u64
    var bar  = false
    var text = ""
    var scan = Package.Scanner.create(source)
    var token:   Package.Token
    while scan.next(ref token) and result.count < MaxDataBars
    {
        if token.kind == .Start
        {
            if token.isElement("conditionalFormatting")
            {
                from  = result.count
                group = token.attribute("sqref") orelse ""
            }
            else if token.isElement("cfRule")
            {
                current = {}
                if token.attribute("type") == "dataBar" and not token.empty
                {
                    current.id        = token.attribute("id") orelse ""
                    current.ranges    = group
                    current.extension = group.isEmpty()
                    bar               = true
                }
            }
            else if bar and token.isElement("dataBar")
            {
                current.showValue = readBarBool(ref token, "showValue")
                current.gradient  = readBarBool(ref token, "gradient")
                current.minLength = readBarPercent(ref token, "minLength")
                current.maxLength = readBarPercent(ref token, "maxLength")
            }
            else if bar and token.isElement("cfvo") and current.count < current.limits.count
            {
                let limit = ref current.limits[current.count]
                limit.kind    = token.attribute("type") orelse ""
                limit.value   = token.attribute("val") orelse ""
                current.count += 1
            }
            else if bar and (token.isElement("color") or token.isElement("fillColor"))
            {
                let color = colors.color(ref token)
                current.color = color.valid ? color.argb : 0
            }
            else if bar and token.isElement("negativeFillColor")
            {
                let color = colors.color(ref token)
                current.negative = color.valid ? color.argb : 0
            }
            else if bar and
                    not token.empty and
                    (token.isElement("id") or (current.count > 0 and token.isElement("f")))
            {
                text = token.isElement("id") ? "id" : "f"
            }
            else if not bar and not token.empty and token.isElement("sqref")
            {
                text = "sqref"
            }
        }
        else if token.kind == .Text
        {
            switch text
            {
            case "id":    current.id += token.text
            case "f":     current.limits[current.count - 1].value += token.text
            case "sqref": group += token.text
            }
        }
        else if token.kind == .End
        {
            if text.count and token.isElement(text)
            {
                text = ""
            }
            else if bar and token.isElement("cfRule")
            {
                if current.count == current.limits.count
                {
                    result.add(#move current)
                }

                current = {}
                bar     = false
            }
            else if token.isElement("conditionalFormatting")
            {
                for index in from until result.count where result[index].ranges.isEmpty()
                {
                    result[index].ranges = group
                }

                group.clear()
            }
        }
    }

    return result
}

private func mergeBarExtension(base: *DataBarSource, ext: *const DataBarSource)
{
    base.limits    = ext.limits
    base.minLength = ext.minLength >= 0 ? ext.minLength : base.minLength
    base.maxLength = ext.maxLength >= 0 ? ext.maxLength : base.maxLength
    base.showValue = ext.showValue >= 0 ? ext.showValue : base.showValue
    base.gradient  = ext.gradient >= 0 ? ext.gradient : base.gradient
    base.color     = ext.color ? ext.color : base.color
    base.negative  = ext.negative ? ext.negative : base.negative
}

func conditionalRange(source: string)->MergedCells fail
{
    let colon = Utf8.indexOf(source, ':'_rune)
    let first = try Address.parse(colon == Swag.U64.Max ? source : source[until colon])
    let last  = colon == Swag.U64.Max ? first : try Address.parse(source[colon + 1 to])
    if first.row > last.row or first.column > last.column
    {
        fail Errors.InvalidFormatError{}
    }

    return {first, last}
}

private func cachedBarName(name: string, names: [..] const DefinedName, sheets: [..] const Sheet, index: u64)->f64
{
    let definition = definedName(names, name, index)
    let reference  = definition ? definition.value.toString() : name
    if reference.count
    {
        let number = catch StrConv.toF64(reference) orelse Swag.F64.NaN
        if Math.isFinite(number)
        {
            return number
        }

        // A defined name can point at a locally stored cell, including a cached formula.
        let storedRange = catch worksheetVector(reference, sheets, index) orelse {}
        if storedRange.rows == 1 and
           storedRange.cols == 1 and
           sheets[storedRange.sheet].referenceAvailable(storedRange)
        {
            if let cell = sheets[storedRange.sheet].cellAt(storedRange.first)
            {
                return cell.numeric ? cell.number : Swag.F64.NaN
            }
        }

        // Excel can also store a cell whose entire formula is this name. Read its cache.
        for ref row in sheets[index].rows
        {
            for ref cell in row.cells where cell.numeric and
                                            cell.formula.count and
                                            Utf8.compare(cell.formula, name, .UnicodeNoCase) == 0
            {
                return cell.number
            }
        }
    }

    return Swag.F64.NaN
}

private func dataBarExtreme(sheet: *const Sheet, range: MergedCells, minimum: bool)->f64
{
    var value = minimum ? Swag.F64.Inf : -Swag.F64.Inf
    for index in sheet.findRow(range.first.row) until sheet.rows.count
    {
        let row = ref sheet.rows[index]
        if row.index > range.last.row
        {
            break
        }

        for ref cell in row.cells where cell.column >= range.first.column and
                                        cell.column <= range.last.column and
                                        cell.numeric and
                                        Math.isFinite(cell.number)
        {
            value = minimum ? Math.min(value, cell.number) : Math.max(value, cell.number)
        }
    }

    return Math.isFinite(value) ? value : Swag.F64.NaN
}

// A percentile falls between two values of the range, as the color scales count it.
private func dataBarPercentile(sheet: *const Sheet, range: MergedCells, percentile: f64)->f64
{
    var values: Array!{f64}
    for index in sheet.findRow(range.first.row) until sheet.rows.count
    {
        let row = ref sheet.rows[index]
        if row.index > range.last.row
        {
            break
        }

        for ref cell in row.cells where cell.column >= range.first.column and
                                        cell.column <= range.last.column and
                                        cell.numeric and
                                        Math.isFinite(cell.number)
        {
            values.add(cell.number)
        }
    }

    if values.isEmpty()
    {
        return Swag.F64.NaN
    }

    values.sort(func(a, b) => a <=> b)
    let position = cast(f64, values.count - 1) * percentile / 100
    let first    = cast(u64, position)
    let last     = Math.min(first + 1, values.count - 1)
    return Math.lerp(values[first], values[last], position - cast(f64, first))
}

private func resolveBarLimit(limit: *const DataBarLimit, range: MergedCells, names: [..] const DefinedName, sheets: [..] const Sheet, index: u64)->f64
{
    switch limit.kind.toString()
    {
    case "num", "formula":
        let value = limit.value.toString()
        return catch StrConv.toF64(value) orelse cachedBarName(value, names, sheets, index)

    case "min", "autoMin":
        let value = dataBarExtreme(ref sheets[index], range, true)
        return Math.isFinite(value) and limit.kind == "autoMin" ? Math.min(value, 0) : value

    case "max", "autoMax":
        let value = dataBarExtreme(ref sheets[index], range, false)
        return Math.isFinite(value) and limit.kind == "autoMax" ? Math.max(value, 0) : value

    case "percent", "percentile":
        let share = catch StrConv.toF64(limit.value) orelse Swag.F64.NaN
        if Math.isFinite(share) and share >= 0 and share <= 100
        {
            return limit.kind == "percentile" ?
                   dataBarPercentile(ref sheets[index], range, share) :
                   Math.lerp(dataBarExtreme(ref sheets[index], range, true), dataBarExtreme(ref sheets[index], range, false), share / 100)
        }
    }

    return Swag.F64.NaN
}

func readDataBars(source: string, colors: *const CellColors)->Array!{DataBarSource}
{
    return Utf8.contains(source, "conditionalFormatting") ? readDataBarSources(source, colors) : {}
}

func resolveDataBars(drafts: [..] DataBarSource, names: [..] const DefinedName, sheets: [..] const Sheet, index: u64)->Array!{DataBar}
{
    var result: #returntype
    for ref item, itemIndex in drafts
    {
        if item.extension and not item.id.isEmpty()
        {
            var linked = false
            for ref base in drafts where not base.extension and base.id == item.id
            {
                linked = true
                break
            }

            if linked
            {
                continue
            }
        }
        else if not item.id.isEmpty()
        {
            for ref ext, extIndex in drafts where extIndex != itemIndex and ext.extension and ext.id == item.id
            {
                mergeBarExtension(item, ext)
                break
            }
        }

        if not item.color
        {
            continue
        }

        let ranges = item.ranges.toString()
        var start  = 0_u64
        for at in 0 until ranges.count + 1
        {
            if at < ranges.count and not Latin1.isSpace(ranges[at])
            {
                continue
            }

            if at > start
            {
                let rangeSource = ranges[start until at]
                start = at + 1
                let range = catch conditionalRange(rangeSource) { continue }
                let lower = resolveBarLimit(ref item.limits[0], range, names, sheets, index)
                let upper = resolveBarLimit(ref item.limits[1], range, names, sheets, index)
                if Math.isFinite(lower) and Math.isFinite(upper) and upper >= lower
                {
                    let minLength = item.minLength >= 0 ? item.minLength : 0.1
                    let maxLength = item.maxLength >= 0 ? item.maxLength : 0.9
                    result.add(DataBar{range: range, lower: lower, upper: upper, color: item.color, negative: item.negative,
                                       minLength: minLength, maxLength: Math.max(minLength, maxLength),
                                       showValue: item.showValue != 0, gradient: item.gradient != 0})
                    if result.count >= MaxDataBars
                    {
                        return result
                    }
                }
            }

            start = at + 1
        }
    }

    return result
}

impl Sheet
{
    mtd const dataBarAt(address: Address)->maybe *const DataBar
    {
        for ref bar in .dataBars where address.row >= bar.range.first.row and
                                       address.row <= bar.range.last.row and
                                       address.column >= bar.range.first.column and
                                       address.column <= bar.range.last.column
        {
            return bar
        }

        return null
    }
}
