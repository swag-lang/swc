#global internal
#global namespace Viewers.Ods

using Core

private const MaxCellRuns       = 65536
private const MaxRelativeLists  = 4096
private const MaxSortedChoices  = 65536
private func ruleModelBytes()->u64 => Hardware.memoryShare(32_u64 * 1024 * 1024)

// The first position of `what` outside a quoted sheet name or text, or `Swag.U64.Max`.
private func indexUnquoted(source: string, what: u8)->u64
{
    var quote = 0_u8
    for byte, index in source
    {
        if quote
        {
            quote = byte == quote ? 0 : quote
        }
        else if byte == what
        {
            return index
        }
        else if byte == '"'_u8 or byte == '\''_u8
        {
            quote = byte
        }
    }

    return Swag.U64.Max
}

// Splits on `separator` outside quotes, brackets and parentheses.
private func splitArguments(source: string, separator: u8)->Array!{string}
{
    var result: #returntype
    var quote = 0_u8
    var depth = 0
    var start = 0_u64
    for byte, index in source
    {
        if quote
        {
            quote = byte == quote ? 0 : quote
            continue
        }

        switch byte
        {
        case '"', '\'':
            quote = byte

        case '(', '[', '{':
            depth += 1

        case ')', ']', '}':
            depth -= 1

        default:
            if byte == separator and depth == 0
            {
                result.add(Latin1.trim(source[start until index]))
                start = index + 1
            }
        }
    }

    result.add(Latin1.trim(source[start to]))
    return result
}

private func isQuoted(source: string)->bool
{
    return source.count >= 2 and source[0] == '"'_u8 and source[source.count - 1] == '"'_u8
}

// The text of a quoted literal. Calc leaves the quotes inside a condition's text undoubled.
private func unquoted(source: string)->String
{
    var result = String.from(source[1 until source.count - 1])
    result.replace("\"\"", "\"")
    return result
}

// One end of an ODF reference such as `$'Q1 ''x'''.$A1`.
private struct CellPoint
{
    sheet:       String     // Empty for the sheet of the other end or of the formula.
    address:     Xlsx.Address
    fixedRow:    bool
    fixedColumn: bool
}

private struct CellReference
{
    first:  CellPoint
    last:   CellPoint
    ranged: bool
}

private impl CellPoint
{
    func parse(source: string)->CellPoint fail
    {
        var result: #returntype
        var cell = source
        let dot  = indexUnquoted(source, '.'_u8)
        if dot != Swag.U64.Max
        {
            var name = source[until dot]
            name = Utf8.startsWith(name, "$") ? name[1 to] : name
            if indexUnquoted(name, '#'_u8) != Swag.U64.Max
            {
                // The sheet of another document.
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            if Utf8.startsWith(name, "'") and name.count >= 2
            {
                result.sheet = name[1 until name.count - 1]
                result.sheet.replace("''", "'")
            }
            else
            {
                result.sheet = name
            }

            cell = source[dot + 1 to]
        }

        result.address     = try Xlsx.referenceAddress(cell)
        result.fixedColumn = cell[0] == '$'_u8
        result.fixedRow    = Utf8.contains(cell[1 to], "$")
        return result
    }

    mtd const text(rows, columns: s64)->String fail
    {
        let row    = cast(s64, .address.row) + (.fixedRow ? 0 : rows)
        let column = cast(s64, .address.column) + (.fixedColumn ? 0 : columns)
        if row < 0 or row >= 1_048_576 or column < 0 or column >= 16384
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        var result = String.from(.fixedColumn ? "$" : "")
        result += Xlsx.columnName(cast(u32, column))
        result += .fixedRow ? "$" : ""
        result += Format.toString("%", row + 1)
        return result
    }
}

private impl CellReference
{
    // `source` is a reference of a formula, in brackets, or of an address attribute.
    func parse(source: string)->CellReference fail
    {
        var result: #returntype
        let isFormula = Utf8.startsWith(source, "[") and Utf8.endsWith(source, "]")
        let inner     = isFormula ? source[1 until source.count - 1] : source
        let colon     = indexUnquoted(inner, ':'_u8)
        result.ranged = colon != Swag.U64.Max
        result.first  = try CellPoint.parse(result.ranged ? inner[until colon] : inner)
        result.last   = result.ranged ? try CellPoint.parse(inner[colon + 1 to]) : result.first
        if not result.last.sheet.isEmpty() and result.last.sheet != result.first.sheet
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return result
    }

    // The same reference as a workbook formula of the sheet `own` writes it, with its relative parts moved.
    mtd const text(own: string, rows: s64 = 0, columns: s64 = 0)->String fail
    {
        var result: #returntype
        if not .first.sheet.isEmpty() and .first.sheet != own
        {
            var name = .first.sheet
            name.replace("'", "''")
            result = Format.toString("'%'!", name)
        }

        result += try .first.text(rows, columns)
        if .ranged
        {
            result += ":"
            result += try .last.text(rows, columns)
        }

        return result
    }

    mtd const followsRow()->bool => not .first.fixedRow or not .last.fixedRow

    mtd const followsColumn()->bool => not .first.fixedColumn or not .last.fixedColumn
}

// Rewrites an OpenFormula expression with the references and separators of a workbook formula.
private func workbookFormula(source, own: string)->String fail
{
    var result: #returntype
    var text = Latin1.trim(source)
    for prefix in ["of:", "msoxl:", "oooc:", "="] where Utf8.startsWith(text, prefix)
    {
        text = text[prefix.count to]
    }

    var quoted = false
    var index  = 0_u64
    while index < text.count
    {
        let byte = text[index]
        if byte == '['_u8 and not quoted
        {
            let length = indexUnquoted(text[index to], ']'_u8)
            if length == Swag.U64.Max
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            let reference = try CellReference.parse(text[index until index + length + 1])
            result += try reference.text(own)
            index  += length + 1
            continue
        }

        if byte == '"'_u8
        {
            quoted = not quoted
        }

        result += byte == ';'_u8 and not quoted ? ','_u8 : byte
        index  += 1
    }

    return result
}

// A list of ranges such as `'Q 1'.B2:'Q 1'.B8 Rules.D1`, as `B2:B8 D1`.
private func rangeList(source: string)->String fail
{
    var result: #returntype
    for item in splitArguments(source, ' '_u8) where item.count
    {
        let reference = try CellReference.parse(item)
        if not result.isEmpty()
        {
            result += " "
        }

        result += try reference.text(reference.first.sheet)
    }

    result.replace("$", "")
    return result
}

// The address that opens a list of `rangeList`.
private func firstCell(ranges: string)->string
{
    let end = Utf8.indexOfAny(ranges, [':'_rune, ' '_rune])
    return end == Swag.U64.Max ? ranges : ranges[until end]
}

private func holdsNumber(sheet: *const Xlsx.Sheet, ranges: string)->bool
{
    for range in Xlsx.worksheetRangeList(ranges)
    {
        for index in sheet.findRow(range.first.row) until sheet.rows.count
        {
            let row = ref sheet.rows[index]
            if row.index > range.last.row
            {
                break
            }

            for ref cell in row.cells where cell.numeric and
                                            cell.column >= range.first.column and
                                            cell.column <= range.last.column
            {
                return true
            }
        }
    }

    return false
}

private struct Validation
{
    values:     Array!{String}
    reference:  CellReference
    source:     String           // A named range or another formula.
    base:       Xlsx.Address     // The cell that `reference` counts from.
    listed:     bool             // The cells offer choices.
    referenced: bool             // `reference` holds the cells of the choices.
    sorted:     bool
}

// Consecutive cells that share a style or a validation.
private struct CellRun
{
    id:    u32
    range: Xlsx.MergedCells
}

private struct CellRuns
{
    runs:   Array!{CellRun}
    latest: HashTable!{u64, u64}
    full:   bool
}

private impl CellRuns
{
    mtd add(id, row, rows, column, columns: u32)
    {
        let key = cast(u64, id) << 32 | cast(u64, column) << 16 | columns
        if let entry = .latest.tryFind(key)
        {
            let range = ref .runs[entry.value].range
            if range.last.row + 1 == row
            {
                range.last.row += rows
                return
            }
        }

        if .runs.count >= MaxCellRuns
        {
            .full = true
            return
        }

        .latest.add(key, .runs.count)
        .runs.add(CellRun{id, {{row, column}, {row + rows - 1, column + columns - 1}}})
    }
}

// A scale or an icon rule, which the shared reader leaves out in silence when it cannot show it.
private struct SampledRule
{
    priority: u32
    ranges:   String
}

private struct SheetRules
{
    conditional:    String     // The rules of the sheet as `conditionalFormatting` elements.
    sparklines:     String     // The sparklines of the sheet as `sparklineGroup` elements.
    sampled:        Array!{SampledRule}
    priority:       u32
    bars:           u32
    hasFormats:     bool
    limited:        bool
    styleRuns:      CellRuns
    validationRuns: CellRuns
    lists:          Array!{u32}     // For each validation list of the sheet, the validation it comes from.
}

// Reads what a sheet draws beside its cell styles, and hands it to the readers that the workbook viewer has for it.
struct RuleReader
{
    late styles:   *const Styles
    validations:   Array!{Validation}
    validationIds: HashTable!{String, u32}
    names:         Array!{Xlsx.DefinedName}
    looks:         Array!{Xlsx.DifferentialStyle}
    lookIds:       HashTable!{String, u64}
    sheets:        Array!{SheetRules}
    sheet:         SheetRules
}

impl RuleReader
{
    mtd readValidations(source: string)
        where ends .validations
    {
        func parse(token: *const Package.Token)->Validation
        {
            const Prefix = "cell-content-is-in-list("

            var result: #returntype
            let display = token.attribute("display-list") orelse "unsorted"
            var text    = token.attribute("condition") orelse ""
            text = Utf8.startsWith(text, "of:") ? text[3 to] : text
            if not Utf8.startsWith(text, Prefix) or
               not Utf8.endsWith(text, ")") or
               display == "no" or
               display == "none"
            {
                return result
            }

            let choices = splitArguments(text[Prefix.count until text.count - 1], ';'_u8)
            let single  = choices[0]
            result.listed = true
            result.sorted = display == "sort-ascending"
            if choices.count == 1 and
               not isQuoted(single) and
               not Math.isFinite(catch StrConv.toF64(single) orelse Swag.F64.NaN)
            {
                result.reference = catch CellReference.parse(single)
                {
                    result.source = catch workbookFormula(single, "") orelse single
                    return result
                }

                let base = catch CellReference.parse(token.attribute("base-cell-address") orelse "") orelse {}
                result.base       = base.first.address
                result.referenced = true
                return result
            }

            for choice in choices
            {
                result.values.add(isQuoted(choice) ? unquoted(choice) : String.from(choice))
            }

            return result
        }

        var scan = Package.Scanner.create(source)
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind == .Start and token.isElement("content-validation")
            {
                .validationIds.add(token.attribute("name") orelse "", cast(u32, .validations.count))
                .validations.add(parse(ref token))
            }
        }
    }

    // `sheet` is the index of the sheet that owns the names, or `Swag.U64.Max` for the names of the workbook.
    mtd readNames(source: string, sheet: u64)
        where ends .names
    {
        var scan = Package.Scanner.create(source)
        var token: Package.Token
        while scan.next(ref token) and .names.count < 1024
        {
            if token.kind != .Start
            {
                continue
            }

            var value: String
            if token.isElement("named-range")
            {
                let reference = catch CellReference.parse(token.attribute("cell-range-address") orelse "") { continue }
                value = catch reference.text("") { continue }
            }
            else if token.isElement("named-expression")
            {
                value = catch workbookFormula(token.attribute("expression") orelse "", "") { continue }
            }
            else
            {
                continue
            }

            .names.add(Xlsx.DefinedName{token.attribute("name") orelse "", value, sheet})
        }
    }

    // The validation and the conditional style of the cell run that starts at `address`.
    mtd noteCells(address: Xlsx.Address, rows, columns, style: u32, validation: maybe string)
    {
        let count = Math.min(columns, 16384 - address.column)
        if style < .styles.conditions.count and .styles.conditions[style] != Swag.U64.Max
        {
            .sheet.styleRuns.add(cast(u32, .styles.conditions[style]), address.row, rows, address.column, count)
        }

        if let name = validation
        {
            if let entry = .validationIds.tryFind(String.from(name))
            {
                if .validations[entry.value].listed
                {
                    .sheet.validationRuns.add(entry.value, address.row, rows, address.column, count)
                }
            }
        }
    }

    // The index of a named style among the looks that rules apply, or `Swag.U64.Max` when the file lacks it.
    private mtd lookId(name: string)->u64
    {
        let saved = String.from(name)
        if let entry = .lookIds.tryFind(saved)
        {
            return entry.value
        }

        var id   = Swag.U64.Max
        var look = .styles.differential(name)
        if look.found
        {
            id = .looks.count
            .looks.add(#move look.style)
        }

        .lookIds.add(saved, id)
        return id
    }

    // Adds a condition as a rule of the open `conditionalFormatting`. Every condition this cannot write is a limit.
    private mtd addCondition(condition, style, anchor, own: string)
    {
        struct Rule
        {
            kind:     string = ""
            settings: String
            formulas: [2] String
        }

        // `anchor` is the cell that the relative references of the condition count from.
        func translate(condition, anchor, own: string)->Rule fail
        {
            let comparisons = [{token: "<=", name: "lessThanOrEqual"},
                               {token: ">=", name: "greaterThanOrEqual"},
                               {token: "!=", name: "notEqual"},
                               {token: "<>", name: "notEqual"},
                               {token: "<", name: "lessThan"},
                               {token: ">", name: "greaterThan"},
                               {token: "=", name: "equal"}]

            var result: #returntype
            for comparison in comparisons where Utf8.startsWith(condition, comparison.token)
            {
                let operand = Latin1.trim(condition[comparison.token.count to])
                result.kind     = "cellIs"
                result.settings = Format.toString(" operator=\"%\"", comparison.name)
                if isQuoted(operand) and not Utf8.contains(operand, "\"&")
                {
                    var literal = unquoted(operand)
                    literal.replace("\"", "\"\"")
                    result.formulas[0] = Format.toString("\"%\"", literal)
                }
                else
                {
                    result.formulas[0] = try workbookFormula(operand, own)
                }

                return result
            }

            let opening = Utf8.indexOf(condition, '('_rune)
            let isCall  = opening != Swag.U64.Max and Utf8.endsWith(condition, ")")
            let name    = isCall ? condition[until opening] : condition
            let content = isCall ? condition[opening + 1 until condition.count - 1] : ""
            switch name
            {
            case "between", "not-between":
                let limits = splitArguments(content, ','_u8)
                if limits.count == 2
                {
                    result.kind        = "cellIs"
                    result.settings    = Format.toString(" operator=\"%\"", name == "between" ? "between" : "notBetween")
                    result.formulas[0] = try workbookFormula(limits[0], own)
                    result.formulas[1] = try workbookFormula(limits[1], own)
                }

            case "formula-is":
                result.kind        = "expression"
                result.formulas[0] = try workbookFormula(content, own)

            case "duplicate":
                result.kind = "duplicateValues"

            case "unique":
                result.kind = "uniqueValues"

            case "top-elements", "bottom-elements", "top-percent", "bottom-percent":
                result.kind     = "top10"
                result.settings = Format.toString(" rank=\"%\" bottom=\"%\" percent=\"%\"",
                                                  try StrConv.toU32(content),
                                                  Utf8.startsWith(name, "bottom") ? 1 : 0,
                                                  Utf8.endsWith(name, "percent") ? 1 : 0)

            case "above-average", "below-average", "above-equal-average", "below-equal-average":
                result.kind     = "aboveAverage"
                result.settings = Format.toString(" aboveAverage=\"%\" equalAverage=\"%\"",
                                                  Utf8.startsWith(name, "above") ? 1 : 0,
                                                  Utf8.contains(name, "equal") ? 1 : 0)

            case "is-error":
                result.kind        = "containsErrors"
                result.formulas[0] = Format.toString("ISERROR(%)", anchor)

            case "is-no-error":
                result.kind        = "notContainsErrors"
                result.formulas[0] = Format.toString("NOT(ISERROR(%))", anchor)

            case "begins-with", "ends-with", "contains-text", "not-contains-text":
                if isQuoted(content)
                {
                    switch name
                    {
                    case "begins-with":   result.kind = "beginsWith"
                    case "ends-with":     result.kind = "endsWith"
                    case "contains-text": result.kind = "containsText"
                    default: result.kind = "notContainsText"
                    }

                    result.settings = " text=\""
                    Package.appendHtmlEscaped(ref result.settings, unquoted(content))
                    result.settings += "\""
                }
            }

            return result
        }

        let rule = catch translate(Latin1.trim(condition), anchor, own) orelse {}
        if not rule.kind.count
        {
            .sheet.limited = true
            return
        }

        .openRule(rule.kind, rule.settings, style, anchor)
        for ref formula in rule.formulas where not formula.isEmpty()
        {
            .sheet.conditional += "<formula>"
            Package.appendHtmlEscaped(ref .sheet.conditional, formula.toString())
            .sheet.conditional += "</formula>"
        }

        .sheet.conditional += "</cfRule>"
    }

    // `settings` holds the attributes that only this kind of rule has.
    private mtd openRule(kind, settings, style, anchor: string)
    {
        let look = .lookId(style)
        .sheet.priority    += 1
        .sheet.conditional += Format.toString("<cfRule type=\"%\" priority=\"%\" anchor=\"%\"%",
                                              kind,
                                              .sheet.priority,
                                              anchor,
                                              settings)
        if look == Swag.U64.Max
        {
            .sheet.limited = true
        }
        else
        {
            .sheet.conditional += Format.toString(" dxfId=\"%\"", look)
        }

        .sheet.conditional += ">"
    }

    private mtd openRanges(ranges: string)
    {
        .sheet.conditional += Format.toString("<conditionalFormatting sqref=\"%\" firstMatchOnly=\"1\">", ranges)
    }

    // Reads a color scale, a data bar or an icon set, and advances `scan` past it.
    private mtd addSampledRule(scan: *Package.Scanner, first: *const Package.Token, ranges, own: string)
    {
        func hexColor(value: maybe string)->String
        {
            let rgb = Odf.rgb(value orelse "")
            return rgb.isEmpty() ? String{} : Format.toString("rgb=\"FF%\"", rgb)
        }

        let isBar     = first.isElement("data-bar")
        let isScale   = first.isElement("color-scale")
        let showValue = first.attribute("show-value") == "false" ? 0 : 1
        let kind      = isBar ? "dataBar" : isScale ? "colorScale" : "iconSet"
        var settings: String
        var trailer:  String     // Colors follow the limits.
        if isBar
        {
            settings = Format.toString(" minLength=\"%\" maxLength=\"%\" showValue=\"%\" gradient=\"%\"",
                                       first.attribute("min-length") orelse "0",
                                       first.attribute("max-length") orelse "100",
                                       showValue,
                                       first.attribute("gradient") == "false" ? 0 : 1)
            trailer = Format.toString("<color %/>", hexColor(first.attribute("positive-color")))
            let negative = hexColor(first.attribute("negative-color"))
            if not negative.isEmpty()
            {
                trailer += Format.toString("<negativeFillColor %/>", negative)
            }
        }
        else if not isScale
        {
            settings = Format.toString(" iconSet=\"%\" showValue=\"%\" reverse=\"%\"",
                                       first.attribute("icon-set-type") orelse "",
                                       showValue,
                                       first.attribute("reverse") == "true" ? 1 : 0)
        }

        var limits: String
        var count   = 0
        var known   = true
        let body    = drawingSource(scan, first)
        var entries = Package.Scanner.create(body)
        var token:  Package.Token
        while entries.next(ref token)
        {
            if token.kind != .Start
            {
                continue
            }

            count += 1
            var saved = token.attribute("type") orelse ""
            var value = String.from(token.attribute("value") orelse "")
            switch saved
            {
            case "minimum":      saved = "min"
            case "maximum":      saved = "max"
            case "auto-minimum": saved = "autoMin"
            case "auto-maximum": saved = "autoMax"
            case "number":       saved = "num"

            case "formula": value = catch workbookFormula(value, own) orelse {}
                if Math.isFinite(catch StrConv.toF64(value) orelse Swag.F64.NaN)
                {
                    saved = "num"
                }

                known = known and not value.isEmpty()

            default: known = known and (saved == "percent" or saved == "percentile")
            }

            limits += Format.toString("<cfvo type=\"%\" gte=\"%\" val=\"", saved, token.attribute("gte") == "false" ? 0 : 1)
            Package.appendHtmlEscaped(ref limits, value)
            limits += "\"/>"
            if isScale
            {
                trailer += Format.toString("<color %/>", hexColor(token.attribute("color")))
            }
        }

        if not count
        {
            // Calc draws nothing for a rule without limits.
            return
        }

        .sheet.priority += 1
        .sheet.limited  = .sheet.limited or not known
        if isBar
        {
            .sheet.bars += 1
        }
        else
        {
            .sheet.sampled.add(SampledRule{.sheet.priority, ranges})
        }

        .sheet.conditional += Format.toString("<cfRule type=\"%\" priority=\"%\"><%", kind, .sheet.priority, kind)
        .sheet.conditional += settings
        .sheet.conditional += ">"
        .sheet.conditional += limits
        .sheet.conditional += trailer
        .sheet.conditional += Format.toString("</%></cfRule>", kind)
    }

    // Reads the `conditional-formats` of the sheet named `own`.
    mtd readFormats(source, own: string)
        where ends .sheet.sampled
    {
        const Periods = [["today", "today"],
                         ["yesterday", "yesterday"],
                         ["tomorrow", "tomorrow"],
                         ["last-7-days", "last7Days"],
                         ["this-week", "thisWeek"],
                         ["last-week", "lastWeek"],
                         ["next-week", "nextWeek"],
                         ["this-month", "thisMonth"],
                         ["last-month", "lastMonth"],
                         ["next-month", "nextMonth"],
                         ["this-year", "thisYear"],
                         ["last-year", "lastYear"],
                         ["next-year", "nextYear"]]

        var scan = Package.Scanner.create(source)
        var token:  Package.Token
        var ranges: String
        while scan.next(ref token)
        {
            if token.isElement("conditional-format")
            {
                if token.kind == .Start
                {
                    ranges            = catch rangeList(token.attribute("target-range-address") orelse "") orelse {}
                    .sheet.hasFormats = true
                    .sheet.limited    = .sheet.limited or ranges.isEmpty()
                    .openRanges(ranges)
                }

                if token.kind == .End or token.empty
                {
                    .sheet.conditional += "</conditionalFormatting>"
                }
            }
            else if token.kind != .Start
            {
                continue
            }
            else if token.isElement("condition")
            {
                let base = catch rangeList(token.attribute("base-cell-address") orelse "") orelse {}
                .addCondition(token.attribute("value") orelse "",
                              token.attribute("apply-style-name") orelse "",
                              base.isEmpty() ? firstCell(ranges) : base.toString(),
                              own)
            }
            else if token.isElement("date-is")
            {
                var period = ""
                for pair in Periods where token.attribute("date") == pair[0]
                {
                    period = pair[1]
                }

                .openRule("timePeriod",
                          Format.toString(" timePeriod=\"%\"", period),
                          token.attribute("style") orelse "",
                          firstCell(ranges))
                .sheet.conditional += "</cfRule>"
            }
            else if token.isElement("color-scale") or
                    token.isElement("data-bar") or
                    token.isElement("icon-set")
            {
                .addSampledRule(ref scan, ref token, ranges, own)
            }
            else
            {
                .sheet.limited = true
            }
        }
    }

    // Reads the `sparkline-groups` of the sheet named `own`, and returns the rows and columns that they need.
    mtd readSparklines(source, own: string)->struct {rows: u32, columns: u32}
    {
        const Attributes = [["type", "type"],
                            ["display-empty-cells-as", "displayEmptyCellsAs"],
                            ["markers", "markers"],
                            ["high", "high"],
                            ["low", "low"],
                            ["first", "first"],
                            ["last", "last"],
                            ["negative", "negative"],
                            ["display-x-axis", "displayXAxis"],
                            ["display-hidden", "displayHidden"],
                            ["right-to-left", "rightToLeft"],
                            ["min-axis-type", "minAxisType"],
                            ["max-axis-type", "maxAxisType"],
                            ["manual-min", "manualMin"],
                            ["manual-max", "manualMax"]]
        const Colors = [["color-series", "colorSeries"],
                        ["color-negative", "colorNegative"],
                        ["color-axis", "colorAxis"],
                        ["color-markers", "colorMarkers"],
                        ["color-first", "colorFirst"],
                        ["color-last", "colorLast"],
                        ["color-high", "colorHigh"],
                        ["color-low", "colorLow"]]

        var result: #returntype
        var saved = ref .sheet.sparklines
        var scan  = Package.Scanner.create(source)
        var token:  Package.Token
        while scan.next(ref token)
        {
            if token.isElement("sparkline-group") and token.kind == .Start and not token.empty
            {
                saved += "<sparklineGroup"
                for pair in Attributes
                {
                    if let value = token.attribute(pair[0])
                    {
                        saved += Format.toString(" %=\"", pair[1])
                        Package.appendHtmlEscaped(saved, value)
                        saved += "\""
                    }
                }

                let width = Odf.points(token.attribute("line-width") orelse "")
                if width.valid
                {
                    saved += Format.toString(" lineWeight=\"%\"", width.value)
                }

                saved += ">"
                for pair in Colors
                {
                    let rgb = Odf.rgb(token.attribute(pair[0]) orelse "")
                    if not rgb.isEmpty()
                    {
                        saved += Format.toString("<% rgb=\"FF%\"/>", pair[1], rgb)
                    }
                }
            }
            else if token.isElement("sparkline-group") and token.kind == .End
            {
                saved += "</sparklineGroup>"
            }
            else if token.isElement("sparkline") and token.kind == .Start
            {
                let host = catch CellReference.parse(token.attribute("cell-address") orelse "")
                {
                    .sheet.limited = true
                    continue
                }

                let data = catch CellReference.parse(token.attribute("data-range") orelse "")
                {
                    .sheet.limited = true
                    continue
                }

                if host.first.address.column >= 512
                {
                    .sheet.limited = true
                    continue
                }

                saved += "<sparkline><f>"
                Package.appendHtmlEscaped(saved, catch data.text(own) orelse {})
                saved          += Format.toString("</f><sqref>%</sqref></sparkline>", host.first.address.label())
                result.rows    = Math.max(result.rows, host.first.address.row + 1)
                result.columns = Math.max(result.columns, host.first.address.column + 1)
            }
        }

        return result
    }

    // Closes the rules of the current sheet. Its name is `own`.
    mtd finishSheet(own: string)
        where ends .sheets
    {
        // Rewrites a `style:map` condition, such as `cell-content()>40`, as a conditional format has it.
        func formatCondition(source: string)->String
        {
            var result = String.from(source)
            for pair in [["cell-content()", ""],
                         ["cell-content-is-between(", "between("],
                         ["cell-content-is-not-between(", "not-between("],
                         ["is-true-formula(", "formula-is("]]
            {
                if Utf8.startsWith(source, pair[0])
                {
                    result = pair[1]
                    result += source[pair[0].count to]
                }
            }

            return result
        }

        // Calc repeats its conditional formats in the cell styles for older readers. Other writers have only these.
        if not .sheet.hasFormats and not .sheet.styleRuns.runs.isEmpty()
        {
            .sheet.styleRuns.runs.sort(func(a, b) => a.id == b.id ? a.range.first.row <=> b.range.first.row : a.id <=> b.id)
            var first = 0_u64
            while first < .sheet.styleRuns.runs.count
            {
                let id   = .sheet.styleRuns.runs[first].id
                var last = first
                var ranges: String
                while last < .sheet.styleRuns.runs.count and .sheet.styleRuns.runs[last].id == id
                {
                    let range = .sheet.styleRuns.runs[last].range
                    ranges += Format.toString("%:% ", range.first.label(), range.last.label())
                    last   += 1
                }

                .openRanges(ranges)
                for ref map in .styles.names[id].maps
                {
                    let base = catch rangeList(map.anchor) orelse {}
                    .addCondition(formatCondition(map.condition),
                                  map.style,
                                  base.isEmpty() ? firstCell(ranges) : base.toString(),
                                  own)
                }

                .sheet.conditional += "</conditionalFormatting>"
                first = last
            }

            .sheet.limited = .sheet.limited or .sheet.styleRuns.full
        }

        .sheet.limited = .sheet.limited or .sheet.validationRuns.full
        .sheets.add(#move .sheet)
        .sheet = {}
    }

    // Binds the rules to the cells they read. Every sheet of the workbook has been read.
    mtd bind(workbook: *Xlsx.Workbook)
    {
        let theme  = Package.OfficeTheme.defaults()
        let colors = catch Xlsx.CellColors.parse("<styles/>", ref theme)
        {
            return
        }
        var budget = ruleModelBytes()
        for ref sheet, index in workbook.sheets
        {
            let rules = ref .sheets[index]
            catch sheet.readSparklines(rules.sparklines, ref colors, ruleModelBytes()) { rules.limited = true }
            .bindConditional(workbook, index, ref colors)
            .addValidationLists(workbook, index)
        }

        workbook.bindSparklines(ref budget)
        workbook.bindValidationSources(.names.toSlice())
        for ref sheet, index in workbook.sheets
        {
            let rules = ref .sheets[index]
            for ref spark in sheet.sparklines where spark.values.isEmpty()
            {
                rules.limited = true
            }

            .finishValidationLists(workbook, index)
            sheet.simplifiedStyles = sheet.simplifiedStyles or rules.limited
        }
    }

    private mtd bindConditional(workbook: *Xlsx.Workbook, index: u64, colors: *const Xlsx.CellColors)
    {
        let rules = ref .sheets[index]
        if rules.conditional.isEmpty()
        {
            return
        }

        let sheet = ref workbook.sheets[index]
        sheet.visualRules = Xlsx.readVisualRules(rules.conditional, colors, sheet, .looks.toSlice())
        for ref sampled in rules.sampled
        {
            var shown = false
            for ref rule in sheet.visualRules where rule.priority == sampled.priority
            {
                shown = true
            }

            rules.limited = rules.limited or (not shown and holdsNumber(sheet, sampled.ranges))
        }

        var drafts = Xlsx.readDataBars(rules.conditional, colors)
        rules.limited = rules.limited or drafts.count != rules.bars
        for ref draft in drafts
        {
            let bars = Xlsx.resolveDataBars(Swag.makeSlice(draft, 1), .names.toSlice(), workbook.sheets.toSlice(), index)
            for bar in bars
            {
                sheet.dataBars.add(bar)
            }

            rules.limited = rules.limited or (bars.isEmpty() and holdsNumber(sheet, draft.ranges))
        }
    }

    // Gives each group of cells that offers the same choices its list. A relative reference moves with the cell.
    private mtd addValidationLists(workbook: *Xlsx.Workbook, index: u64)
    {
        let rules = ref .sheets[index]
        let sheet = ref workbook.sheets[index]
        var lists: HashTable!{u64, u64}
        for run in rules.validationRuns.runs
        {
            let validation    = ref .validations[run.id]
            let followsRow    = validation.referenced and validation.reference.followsRow()
            let followsColumn = validation.referenced and validation.reference.followsColumn()
            if not followsRow and not followsColumn
            {
                if let entry = lists.tryFind(run.id)
                {
                    sheet.validationLists[entry.value].ranges.add(run.range)
                    continue
                }

                lists.add(run.id, sheet.validationLists.count)
                var list: Xlsx.ValidationList
                list.ranges.add(run.range)
                list.source = validation.source
                if validation.referenced
                {
                    list.source = catch validation.reference.text(sheet.name) orelse {}
                }

                list.savedRange  = list.source.isEmpty()
                list.savedValues = validation.values
                sheet.validationLists.add(#move list)
                rules.lists.add(run.id)
                continue
            }

            let rows    = followsRow ? run.range.last.row - run.range.first.row + 1 : 1
            let columns = followsColumn ? run.range.last.column - run.range.first.column + 1 : 1
            for row in rows
            {
                for column in columns
                {
                    if sheet.validationLists.count >= MaxRelativeLists
                    {
                        rules.limited = true
                        return
                    }

                    let first = Xlsx.Address{run.range.first.row + row, run.range.first.column + column}
                    let last  = Xlsx.Address{followsRow ? first.row : run.range.last.row,
                                             followsColumn ? first.column : run.range.last.column}
                    let source = catch validation.reference.text(sheet.name,
                                                                 cast(s64, first.row) - validation.base.row,
                                                                 cast(s64, first.column) - validation.base.column)
                    {
                        rules.limited = true
                        continue
                    }

                    var list: Xlsx.ValidationList
                    list.ranges.add(Xlsx.MergedCells{first, last})
                    list.source = source
                    sheet.validationLists.add(#move list)
                    rules.lists.add(run.id)
                }
            }
        }
    }

    // Orders the choices that Calc sorts, and marks the lists whose choices cannot be read.
    private mtd finishValidationLists(workbook: *Xlsx.Workbook, index: u64)
    {
        // Numbers come before text, each in its own order.
        func compareChoices(a, b: string)->s32
        {
            let left  = catch StrConv.toF64(a) orelse Swag.F64.Inf
            let right = catch StrConv.toF64(b) orelse Swag.F64.Inf
            return left == right ? Utf8.compare(a, b, .UnicodeNoCase) : left <=> right
        }

        let rules = ref .sheets[index]
        let sheet = ref workbook.sheets[index]
        for ref list, at in sheet.validationLists
        {
            if not list.savedRange and list.vector.sheet >= workbook.sheets.count
            {
                rules.limited = true
                continue
            }

            if not .validations[rules.lists[at]].sorted
            {
                continue
            }

            if not list.savedRange
            {
                let source = ref workbook.sheets[list.vector.sheet]
                for offset in Math.min(list.vector.count(), cast(u32, MaxSortedChoices))
                {
                    if let cell = source.cellAt(list.vector.address(offset))
                    {
                        list.savedValues.add(cell.text)
                    }
                }

                list.savedRange = true
            }

            list.savedValues.sort(func(a, b) => compareChoices(a, b))
        }
    }
}
