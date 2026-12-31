#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Xlsx

using Core

enum FilterOperator
{
    Equal
    NotEqual
    Less
    LessEqual
    Greater
    GreaterEqual
}

struct FilterComparison
{
    op:      FilterOperator
    operand: String
    number:  f64
    numeric: bool
    pattern: bool
}

impl FilterComparison
{
    func create(op: FilterOperator, operand: string)->FilterComparison
    {
        let numeric = catch StrConv.toF64(operand) orelse Swag.F64.NaN
        return {op: op, operand: String.from(operand), number: numeric, numeric: Math.isFinite(numeric),
                pattern: Utf8.contains(operand, '*'_u8) or
                         Utf8.contains(operand, '?'_u8) or
                         Utf8.contains(operand, '~'_u8)}
    }

    mtd const matches(cell: maybe *const Cell)->bool
    {
        let text  = cell ? cell.text : ""
        var order = 0_s32
        if cell and cell.numeric and .numeric and Math.isFinite(cell.number)
        {
            order = cell.number < .number ? -1 : (cell.number > .number ? 1 : 0)
        }
        else if .pattern and (.op == .Equal or .op == .NotEqual)
        {
            order = wildcardMatches(text, .operand) ? 0 : 1
        }
        else
        {
            order = Utf8.compare(text, .operand.toString(), .UnicodeNoCase)
        }

        switch .op
        {
        case .Equal:        return order == 0
        case .NotEqual:     return order != 0
        case .Less:         return order < 0
        case .LessEqual:    return order <= 0
        case .Greater:      return order > 0
        case .GreaterEqual: return order >= 0
        }
    }

    mtd const label()->String
    {
        var prefix: string
        switch .op
        {
        case .Equal:        prefix = "="
        case .NotEqual:     prefix = "<>"
        case .Less:         prefix = "<"
        case .LessEqual:    prefix = "<="
        case .Greater:      prefix = ">"
        case .GreaterEqual: prefix = ">="
        }

        var result = String.from(prefix)
        result += .operand
        return result
    }
}

private func wildcardMatches(text, pattern: string)->bool
{
    var t        = 0_u64
    var p        = 0_u64
    var star     = Swag.U64.Max
    var consumed = 0_u64
    while t < text.count
    {
        let letter = Utf8.decodeRune(text[t to])
        if p < pattern.count
        {
            if pattern[p] == '*'_u8
            {
                p        += 1
                star     = p
                consumed = t
                continue
            }

            var escaped = false
            if pattern[p] == '~'_u8 and
               p + 1 < pattern.count and
               (pattern[p + 1] == '*'_u8 or pattern[p + 1] == '?'_u8 or pattern[p + 1] == '~'_u8)
            {
                p       += 1
                escaped = true
            }

            let token = Utf8.decodeRune(pattern[p to])
            if (not escaped and token.c == '?'_rune) or
               Utf8.compare(text[t until t + letter.eat], pattern[p until p + token.eat], .UnicodeNoCase) == 0
            {
                t += letter.eat
                p += token.eat
                continue
            }
        }

        if star == Swag.U64.Max
        {
            return false
        }

        consumed += Utf8.decodeRune(text[consumed to]).eat
        t        = consumed
        p        = star
    }

    while p < pattern.count and pattern[p] == '*'_u8
    {
        p += 1
    }

    return p == pattern.count
}

struct FilterDateGroup
{
    label:   String
    value:   u64
    divisor: u64
}

impl FilterDateGroup
{
    func parse(text: string)->FilterDateGroup fail
    {
        let limits     = [9999_u32, 12, 31, 23, 59, 59]
        let separators = ['-'_u8, '-'_u8, '-'_u8, 'T'_u8, ':'_u8, ':'_u8]
        if text.count < 4 or text.count > 19 or (text.count - 4) % 3
        {
            fail Errors.InvalidFormatError{}
        }

        let fields  = (text.count - 4) / 3 + 1
        var divisor = 1_u64
        var value   = 0_u64
        for index in 0_u64 until 6
        {
            if index >= fields
            {
                divisor *= 100
                continue
            }

            var field: u32
            if not index
            {
                field = try StrConv.toU32(text[until 4])
            }
            else
            {
                let at       = 4 + (index - 1) * 3
                let expected = separators[index]
                if text[at] != expected
                {
                    fail Errors.InvalidFormatError{}
                }

                field = try StrConv.toU32(text[at + 1 until at + 3])
            }

            if field > limits[index] or (index < 3 and not field)
            {
                // Excel can represent serial zero as January 0, but it is not a date group.
                fail Errors.InvalidFormatError{}
            }

            value = value * 100 + field
        }

        return {String.from(text), value, divisor}
    }

    mtd const matches(key: u64)->bool => key != 0 and key / .divisor == .value
}

func filterDateKey(cell: *const Cell, date1904: bool)->u64
{
    if cell.numeric and cell.calendarDate and Math.isFinite(cell.number)
    {
        let date = catch excelDate(cell.number, date1904) { return 0 }
        return (((((cast(u64, date.year) * 100 + date.month) * 100 + date.day) * 100 + date.hour) * 100 + date.minute) * 100 + date.second)
    }

    if cell.calendarDate and not cell.numeric and cell.text.count >= 10
    {
        let length = cell.text.count >= 19 ? 19 : 10
        let date   = catch FilterDateGroup.parse(cell.text[until length]) { return 0 }
        return date.value * date.divisor
    }

    return 0
}

func savedFilterOperator(name: string)->FilterOperator fail
{
    switch name
    {
    case "equal":              return FilterOperator.Equal
    case "notEqual":           return FilterOperator.NotEqual
    case "lessThan":           return FilterOperator.Less
    case "lessThanOrEqual":    return FilterOperator.LessEqual
    case "greaterThan":        return FilterOperator.Greater
    case "greaterThanOrEqual": return FilterOperator.GreaterEqual
    default:                   fail Errors.InvalidFormatError{}
    }
}

func parseFilterComparison(text: string)->FilterComparison fail
{
    let prefixes  = ["<>", ">=", "<=", "=", ">", "<"]
    let operators = [FilterOperator.NotEqual, .GreaterEqual, .LessEqual, .Equal, .Greater, .Less]
    for prefix, index in prefixes where Utf8.startsWith(text, prefix)
    {
        return FilterComparison.create(operators[index], Latin1.trim(text[prefix.count to]))
    }

    fail Errors.InvalidFormatError{}
}

func savedDateGroup(token: *const Package.Token)->FilterDateGroup fail
{
    let names      = ["year", "month", "day", "hour", "minute", "second"]
    let precision  = token.attribute("dateTimeGrouping") orelse ""
    let separators = ["", "-", "-", "T", ":", ":"]
    var label: String
    for name, index in names
    {
        let field = try StrConv.toU32(token.attribute(name) orelse "")
        label += separators[index]
        label += index ? Format.toString("%{02}", field) : Format.toString("%{04}", field)
        if name == precision
        {
            return try FilterDateGroup.parse(label)
        }
    }

    fail Errors.InvalidFormatError{}
}
