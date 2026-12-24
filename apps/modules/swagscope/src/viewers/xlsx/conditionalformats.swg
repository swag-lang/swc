#global internal
#global namespace Viewers.Xlsx

using Core, Pixel

private const MaxVisualRules   = 256
private const MaxVisualSamples = 1_000_000

private enum VisualRuleKind
{
    None
    Scale
    Icons
    CellComparison
    ContainsText
    Duplicate
    Ranked
    Average
    CalendarPeriod
    Differential
}

private enum CalendarPeriod
{
    None
    Today
    Yesterday
    Tomorrow
    LastSevenDays
    ThisWeek
    LastWeek
    NextWeek
    ThisMonth
    LastMonth
    NextMonth
    ThisYear
    LastYear
    NextYear
}

enum ConditionalIconSet
{
    None
    TrafficLights
    BorderedLights
    Arrows
    Symbols
    Quarters
}

private struct VisualLimit
{
    kind:      String
    value:     f64
    exclusive: bool
}

struct VisualRule
{
    kind:         VisualRuleKind
    ranges:       Array!{MergedCells}
    anchor:       Address     // The cell that relative references count from.
    choice:       u32         // Of the rules that share a nonzero value, only the first match applies.
    priority:     u32
    stops:        [5] f64
    colors:       [3] u32
    exclusive:    [5] bool
    count:        u32
    reverse:      bool
    showValue:    bool = true
    iconSet:      ConditionalIconSet
    op:           String
    expression:   ConditionalExpression
    style:        DifferentialStyle
    stopOnMatch:  bool
    hasStyle:     bool
    text:         String
    textOperand:  bool
    duplicates:   HashSet!{u64}
    unique:       bool     // `duplicates` holds the values that occur once.
    rank:         u32
    percentage:   bool
    bottom:       bool
    equalAverage: bool
    period:       CalendarPeriod
}

struct ConditionalVisual
{
    fill:      u32
    style:     maybe *const DifferentialStyle
    iconSet:   ConditionalIconSet
    iconIndex: u32
    showValue: bool = true
}

private func visualNumber(value: string)->f64
{
    return catch StrConv.toF64(value) orelse Swag.F64.NaN
}

private func visualLimit(limit: VisualLimit, values: [..] const f64)->f64
{
    if limit.kind == "num"
    {
        return limit.value
    }

    if not values.count
    {
        return Swag.F64.NaN
    }

    let low  = values[0]
    let high = values[values.count - 1]
    switch limit.kind.toString()
    {
    case "min":
        return low

    case "max":
        return high

    case "percent", "percentile":
        if not Math.isFinite(limit.value) or limit.value < 0 or limit.value > 100
        {
            return Swag.F64.NaN
        }

        let fraction = limit.value / 100
        if limit.kind == "percent"
        {
            return Math.lerp(low, high, fraction)
        }

        let position = cast(f64, values.count - 1) * fraction
        let first    = cast(u64, position)
        let last     = Math.min(first + 1, values.count - 1)
        return Math.lerp(values[first], values[last], position - cast(f64, first))
    }

    return Swag.F64.NaN
}

private struct DuplicateValue
{
    address: u64
    kind:    u8
    number:  f64
    text:    string = ""
}

private func compareDuplicate(a, b: *const DuplicateValue)->s32
{
    if a.kind != b.kind
    {
        return a.kind <=> b.kind
    }

    return a.kind != 0 ? a.number <=> b.number : Utf8.compare(a.text, b.text, .UnicodeNoCase)
}

private func resolveDuplicates(rule: *VisualRule, sheet: *const Sheet)->bool
{
    var values:  Array!{DuplicateValue}
    var visited: HashSet!{u64}
    for range in rule.ranges
    {
        for index in sheet.findRow(range.first.row) until sheet.rows.count
        {
            let row = ref sheet.rows[index]
            if row.index > range.last.row
            {
                break
            }

            for ref cell in row.cells where cell.column >= range.first.column and
                                            cell.column <= range.last.column and
                                            cell.text.count and
                                            (not cell.numeric or Math.isFinite(cell.number))
            {
                let key = (cast(u64, row.index) << 32) | cell.column
                if visited.contains(key)
                {
                    continue
                }

                if values.count == 65536
                {
                    return false
                }

                visited.add(key)
                let kind = cell.numeric ? 1_u8 : cell.boolean ? 2_u8 : 0_u8
                values.add(DuplicateValue{key, kind, cell.number, cell.text})
            }
        }
    }

    values.sort(func(a, b) => compareDuplicate(ref a, ref b))
    for ref item, index in values
    {
        let repeated = (index > 0 and compareDuplicate(item, ref values[index - 1]) == 0) or
                       (index + 1 < values.count and compareDuplicate(item, ref values[index + 1]) == 0)
        if repeated != rule.unique
        {
            rule.duplicates.add(item.address)
        }
    }

    return true
}

private func resolveVisualRule(rule: *VisualRule, rangeSource: string, limits: [..] const VisualLimit, colorCount: u32, sheet: *const Sheet)->bool
{
    var start = 0_u64
    for at in 0 until rangeSource.count + 1
    {
        if at < rangeSource.count and not Latin1.isSpace(rangeSource[at])
        {
            continue
        }

        if at > start
        {
            if rule.ranges.count >= MaxVisualRules
            {
                return false
            }

            let range = catch conditionalRange(rangeSource[start until at]) { return false; }
            rule.ranges.add(range)
        }

        start = at + 1
    }

    if rule.ranges.isEmpty() or rule.kind == .None
    {
        return false
    }

    if rule.anchor == UnsetWorksheetAddress
    {
        rule.anchor = rule.ranges[0].first
    }

    if rule.kind == .Differential
    {
        return rule.expression.valid()
    }

    if rule.kind == .CellComparison
    {
        return Math.isFinite(rule.stops[0]) or rule.textOperand or rule.expression.isReference()
    }

    if rule.kind == .CalendarPeriod
    {
        return rule.hasStyle and rule.period != .None
    }

    if rule.kind == .Duplicate
    {
        return rule.hasStyle and resolveDuplicates(rule, sheet)
    }

    if rule.kind == .ContainsText
    {
        return rule.hasStyle and
               not rule.text.isEmpty() and
               not Utf8.contains(rule.text, '*'_rune) and
               not Utf8.contains(rule.text, '?'_rune) and
               not Utf8.contains(rule.text, '~'_rune)
    }

    if (rule.kind == .Scale and (limits.count != colorCount or limits.count < 2)) or
       (rule.kind == .Icons and (rule.iconSet == .None or limits.count != (rule.iconSet == .Quarters ? 5 : 3)))
    {
        return false
    }

    var needsSamples = rule.kind == .Ranked or rule.kind == .Average
    for limit in limits where limit.kind != "num"
    {
        needsSamples = true
        break
    }

    var values: Array!{f64}
    if needsSamples
    {
        for range in rule.ranges
        {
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
                    if values.count >= MaxVisualSamples
                    {
                        return false
                    }

                    values.add(cell.number)
                }
            }
        }

        values.sort(func(a, b) => a <=> b)
    }

    if rule.kind == .Ranked or rule.kind == .Average
    {
        if values.isEmpty() or not rule.hasStyle
        {
            return false
        }

        if rule.kind == .Ranked
        {
            if not rule.rank or (rule.percentage and rule.rank > 100)
            {
                return false
            }

            let count = rule.percentage ? Math.max(values.count * rule.rank / 100, 1) : Math.min(values.count, rule.rank)
            rule.stops[0] = values[rule.bottom ? count - 1 : values.count - count]
        }
        else
        {
            var mean = 0.0_f64
            for value in values
            {
                mean += value / cast(f64, values.count)
            }

            if not Math.isFinite(mean)
            {
                return false
            }

            rule.stops[0] = mean
        }

        return true
    }

    rule.count = cast(u32, limits.count)
    for limit, index in limits
    {
        let value = visualLimit(limit, values.toSlice())
        if not Math.isFinite(value) or (rule.kind == .Scale and index > 0 and value < rule.stops[index - 1])
        {
            return false
        }

        rule.stops[index]     = value
        rule.exclusive[index] = limit.exclusive
    }

    return true
}

func readVisualRules(source: string, colors: *const CellColors, sheet: *Sheet, differential: [..] const DifferentialStyle)->Array!{VisualRule}
{
    var result:       #returntype
    var scan                     = Package.Scanner.create(source)
    var token:        Package.Token
    var ranges:       String
    var rule:         VisualRule = {}
    var limits:       [5] VisualLimit
    var limitCount               = 0_u32
    var colorCount               = 0_u32
    var formula                  = false
    var operand:      String
    var lowerOperand: String
    var duplicateAddresses       = 0_u64
    var choice                   = 0_u32     // The current block's group of exclusive rules, or 0.
    var choices                  = 0_u32
    var styleId                  = Swag.U64.Max
    while scan.next(ref token) and result.count < MaxVisualRules
    {
        if token.kind == .Start
        {
            if token.isElement("conditionalFormatting")
            {
                ranges = token.attribute("sqref") orelse ""
                choice = 0
                if token.attribute("firstMatchOnly") == "1"
                {
                    choices += 1
                    choice  = choices
                }
            }
            else if not ranges.isEmpty() and token.isElement("cfRule")
            {
                rule        = {}
                rule.anchor = catch Address.parse(token.attribute("anchor") orelse "") orelse UnsetWorksheetAddress
                rule.choice = choice
                limitCount  = 0
                colorCount  = 0
                operand.clear()
                lowerOperand.clear()
                styleId          = catch StrConv.toU64(token.attribute("dxfId") orelse "") orelse Swag.U64.Max
                rule.stopOnMatch = token.attribute("stopIfTrue") == "1" or token.attribute("stopIfTrue") == "true"
                rule.priority    = catch StrConv.toU32(token.attribute("priority") orelse "") orelse Swag.U32.Max
                switch token.attribute("type") orelse ""
                {
                case "colorScale":
                    rule.kind = .Scale

                case "iconSet":
                    rule.kind = .Icons

                case "expression", "containsErrors", "notContainsErrors":
                    rule.kind = .Differential

                case "cellIs":
                    if rule.stopOnMatch or styleId != Swag.U64.Max
                    {
                        rule.kind = .CellComparison
                        rule.op   = token.attribute("operator") orelse ""
                    }

                case "timePeriod":
                    rule.kind = .CalendarPeriod
                    switch token.attribute("timePeriod") orelse ""
                    {
                    case "today":     rule.period = .Today
                    case "yesterday": rule.period = .Yesterday
                    case "tomorrow":  rule.period = .Tomorrow
                    case "last7Days": rule.period = .LastSevenDays
                    case "thisWeek":  rule.period = .ThisWeek
                    case "lastWeek":  rule.period = .LastWeek
                    case "nextWeek":  rule.period = .NextWeek
                    case "thisMonth": rule.period = .ThisMonth
                    case "lastMonth": rule.period = .LastMonth
                    case "nextMonth": rule.period = .NextMonth
                    case "thisYear":  rule.period = .ThisYear
                    case "lastYear":  rule.period = .LastYear
                    case "nextYear":  rule.period = .NextYear
                    }

                case "top10":
                    rule.kind       = .Ranked
                    rule.rank       = catch StrConv.toU32(token.attribute("rank") orelse "") orelse 0
                    rule.percentage = token.attribute("percent") == "1" or token.attribute("percent") == "true"
                    rule.bottom     = token.attribute("bottom") == "1" or token.attribute("bottom") == "true"

                case "aboveAverage":
                    if (token.attribute("stdDev") orelse "0") == "0"
                    {
                        rule.kind         = .Average
                        rule.bottom       = token.attribute("aboveAverage") == "0" or token.attribute("aboveAverage") == "false"
                        rule.equalAverage = token.attribute("equalAverage") == "1" or token.attribute("equalAverage") == "true"
                    }
                    else
                    {
                        sheet.simplifiedStyles = true
                    }

                case "duplicateValues", "uniqueValues":
                    rule.kind   = .Duplicate
                    rule.unique = token.attribute("type") == "uniqueValues"

                case "containsText", "notContainsText", "beginsWith", "endsWith":
                    rule.kind = .ContainsText
                    rule.op   = token.attribute("type") orelse ""
                    rule.text = token.attribute("text") orelse ""
                }
            }
            else if rule.kind == .Icons and token.isElement("iconSet")
            {
                switch token.attribute("iconSet") orelse "3TrafficLights1"
                {
                case "3TrafficLights1": rule.iconSet = .TrafficLights
                case "3TrafficLights2": rule.iconSet = .BorderedLights
                case "3Arrows":         rule.iconSet = .Arrows
                case "3Symbols2":       rule.iconSet = .Symbols
                case "5Quarters":       rule.iconSet = .Quarters
                default:                rule.kind = .None
                }

                rule.reverse   = token.attribute("reverse") == "1" or token.attribute("reverse") == "true"
                rule.showValue = token.attribute("showValue") != "0" and token.attribute("showValue") != "false"
            }
            else if (rule.kind == .Scale or rule.kind == .Icons) and token.isElement("cfvo")
            {
                if limitCount < limits.count
                {
                    let exclusive = token.attribute("gte") == "0" or token.attribute("gte") == "false"
                    limits[limitCount] = VisualLimit{String.from(token.attribute("type") orelse ""), visualNumber(token.attribute("val") orelse ""), exclusive}
                }

                limitCount += 1
            }
            else if rule.kind == .Scale and token.isElement("color")
            {
                if colorCount < rule.colors.count
                {
                    let color = colors.color(ref token)
                    if not color.valid
                    {
                        rule.kind = .None
                    }

                    rule.colors[colorCount] = color.argb
                }

                colorCount += 1
            }
            else if (rule.kind == .CellComparison or rule.kind == .Differential) and token.isElement("formula")
            {
                if not operand.isEmpty()
                {
                    // A range comparison saves its lower and upper limits as two formulas.
                    if rule.kind == .CellComparison and
                       (rule.op == "between" or rule.op == "notBetween") and
                       lowerOperand.isEmpty()
                    {
                        lowerOperand = operand
                        operand.clear()
                    }
                    else
                    {
                        rule.kind = .None
                    }
                }

                formula = not token.empty
            }
        }
        else if token.kind == .End
        {
            if token.isElement("formula")
            {
                formula = false
            }
            else if token.isElement("conditionalFormatting")
            {
                ranges.clear()
            }
        }
        else if formula and token.kind == .Text
        {
            operand += token.text
        }

        if (token.kind == .End or token.empty) and token.isElement("cfRule") and rule.kind != .None
        {
            let usesStyle = rule.kind == .CellComparison or
                            rule.kind == .ContainsText or
                            rule.kind == .Differential or
                            rule.kind == .Duplicate or
                            rule.kind == .Ranked or
                            rule.kind == .Average or
                            rule.kind == .CalendarPeriod
            if not usesStyle
            {
                rule.choice = 0
            }
            else if styleId < differential.count
            {
                rule.hasStyle = true
                rule.style    = differential[styleId]
            }

            if rule.kind == .CellComparison
            {
                operand.trim()
                lowerOperand.trim()
                rule.stops[0] = visualNumber(lowerOperand.isEmpty() ? operand : lowerOperand)
                if not lowerOperand.isEmpty()
                {
                    rule.stops[1] = visualNumber(operand)
                    if not Math.isFinite(rule.stops[1])
                    {
                        rule.stops[0] = Swag.F64.NaN
                    }
                }
                else if rule.op == "between" or rule.op == "notBetween"
                {
                    rule.stops[0] = Swag.F64.NaN
                }

                if not Math.isFinite(rule.stops[0]) and
                   lowerOperand.isEmpty() and
                   rule.op != "between" and
                   rule.op != "notBetween"
                {
                    var literal = conditionalTextLiteral(operand)
                    if literal.valid
                    {
                        rule.textOperand = true
                        rule.text        = #move literal.value
                    }
                    else
                    {
                        rule.expression = parseConditionalExpression(operand)
                    }
                }
            }
            else if rule.kind == .Differential and rule.hasStyle
            {
                rule.expression = parseConditionalExpression(operand)
            }

            var valid = limitCount <= limits.count and resolveVisualRule(ref rule, ranges, limits[until limitCount], colorCount, sheet)
            if valid and rule.kind == .Duplicate
            {
                duplicateAddresses += rule.duplicates.count
                valid = duplicateAddresses <= 262144
            }

            if usesStyle
            {
                sheet.simplifiedStyles = sheet.simplifiedStyles or
                                         not valid or
                                         rule.style.limited or
                                         (styleId != Swag.U64.Max and not rule.hasStyle)
            }

            if valid
            {
                sheet.hasDifferentialStyles = sheet.hasDifferentialStyles or rule.hasStyle
                result.add(#move rule)
            }

            rule = {}
        }
    }

    result.sort(func(a, b) => a.priority <=> b.priority)
    return result
}

private func scaleColor(rule: *const VisualRule, number: f64)->u32
{
    if number <= rule.stops[0]
    {
        return rule.colors[0]
    }

    for index in 1 until rule.count
    {
        if number <= rule.stops[index]
        {
            let from  = rule.stops[index - 1]
            let span  = rule.stops[index] - from
            let ratio = span > 0 ? cast(f32, (number - from) / span) : 1
            return Color.lerpRgb(Color.fromArgb(rule.colors[index - 1]), Color.fromArgb(rule.colors[index]), ratio).argb
        }
    }

    return rule.colors[rule.count - 1]
}

func compareConditionalValues(op: string, value, operand: f64)->bool
{
    switch op
    {
    case "greaterThan":        return value > operand
    case "greaterThanOrEqual": return value >= operand
    case "lessThan":           return value < operand
    case "lessThanOrEqual":    return value <= operand
    case "equal":              return value == operand
    case "notEqual":           return value != operand
    }

    return false
}

// Weeks start on Sunday, as Excel and Calc count them.
private func isInPeriod(date, now: Time.DateTime, period: CalendarPeriod)->bool
{
    let years    = cast(s32, date.year) - cast(s32, now.year)
    let months   = years * 12 + cast(s32, date.month) - cast(s32, now.month)
    let midnight = Time.Timestamp.fromDateTime({year: now.year, month: now.month, day: now.day})
    let days     = cast(s32, Math.floor(Time.Timestamp.fromDateTime(date).totalDays() - midnight.totalDays()))
    let weekDay  = days + cast(s32, now.dayOfWeek())
    switch period
    {
    case .None:          return false
    case .Today:         return days == 0
    case .Yesterday:     return days == -1
    case .Tomorrow:      return days == 1
    case .LastSevenDays: return days > -7 and days <= 0
    case .ThisWeek:      return weekDay >= 0 and weekDay < 7
    case .LastWeek:      return weekDay >= -7 and weekDay < 0
    case .NextWeek:      return weekDay >= 7 and weekDay < 14
    case .ThisMonth:     return months == 0
    case .LastMonth:     return months == -1
    case .NextMonth:     return months == 1
    case .ThisYear:      return years == 0
    case .LastYear:      return years == -1
    case .NextYear:      return years == 1
    }
}

private impl VisualRule
{
    mtd const matches(address: Address, number: f64, sheet: *const Sheet, today: Time.DateTime)->bool
    {
        switch .kind
        {
        case .Differential:
            return .expression.matches(address, .anchor, sheet, today)

        case .CellComparison:
            if .textOperand
            {
                return compareConditionalText(sheet.cellAt(address), .text, .op)
            }

            if .expression.isReference()
            {
                return .expression.matchesCellComparison(address, .anchor, sheet, .op)
            }

            if .op == "between"
            {
                return Math.isFinite(number) and number >= .stops[0] and number <= .stops[1]
            }

            if .op == "notBetween"
            {
                return Math.isFinite(number) and (number < .stops[0] or number > .stops[1])
            }

            return Math.isFinite(number) and compareConditionalValues(.op, number, .stops[0])

        case .CalendarPeriod:
            let date = catch excelDate(Math.floor(number), sheet.autoFilter.date1904) { return false; }
            if not date.isValid()
            {
                return false
            }

            return isInPeriod(date, today.year ? today : Time.DateTime.now(), .period)

        case .Ranked, .Average:
            return Math.isFinite(number) and
                   ((number == .stops[0] and (.kind == .Ranked or .equalAverage)) or
                    (.bottom ? number < .stops[0] : number > .stops[0]))

        case .Duplicate:
            return .duplicates.contains((cast(u64, address.row) << 32) | address.column)

        case .ContainsText:
            let cell   = sheet.cellAt(address)
            let source = cell and not cell.numeric and not cell.boolean ? cell.text : ""
            switch .op.toString()
            {
            case "beginsWith":      return Utf8.startsWith(source, .text, .UnicodeNoCase)
            case "endsWith":        return Utf8.endsWith(source, .text, .UnicodeNoCase)
            case "notContainsText": return Utf8.indexOf(source, .text, comparisonType: .UnicodeNoCase) == Swag.U64.Max
            default:                return Utf8.indexOf(source, .text, comparisonType: .UnicodeNoCase) != Swag.U64.Max
            }

        default:
            break
        }

        return false
    }
}

impl Sheet
{
    mtd const conditionalVisual(address: Address, number: f64, today = Time.DateTime{})->ConditionalVisual
    {
        var result: #returntype
        var chosen = 0_u32
        for ref rule in .visualRules where not rule.choice or rule.choice != chosen
        {
            var contains = false
            for range in rule.ranges where address.row >= range.first.row and
                                           address.row <= range.last.row and
                                           address.column >= range.first.column and
                                           address.column <= range.last.column
            {
                contains = true
                break
            }

            if not contains
            {
                continue
            }

            if rule.kind == .Differential or
               rule.kind == .CellComparison or
               rule.kind == .ContainsText or
               rule.kind == .Duplicate or
               rule.kind == .Ranked or
               rule.kind == .Average or
               rule.kind == .CalendarPeriod
            {
                if rule.matches(address, number, me, today)
                {
                    chosen = rule.choice
                    if rule.hasStyle
                    {
                        if not result.style
                        {
                            result.style = ref rule.style
                        }

                        if not result.fill
                        {
                            result.fill = rule.style.fill
                        }
                    }

                    if rule.stopOnMatch
                    {
                        break
                    }
                }

                continue
            }

            if not Math.isFinite(number)
            {
                continue
            }

            if rule.kind == .Scale and not result.fill
            {
                result.fill = scaleColor(rule, number)
            }
            else if rule.kind == .Icons and result.iconSet == .None
            {
                var index = 0_u32
                for threshold in 1 until rule.count
                {
                    let stop = rule.stops[threshold]
                    if number > stop or (number == stop and not rule.exclusive[threshold])
                    {
                        index = threshold
                    }
                }

                result.iconSet   = rule.iconSet
                result.iconIndex = rule.reverse ? rule.count - 1 - index : index
                result.showValue = rule.showValue
            }
        }

        return result
    }
}
