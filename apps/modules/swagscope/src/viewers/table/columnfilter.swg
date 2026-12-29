#global internal
#global namespace Viewers.Table

using Core, Core.Errors

// What a column filter asks of the cells it keeps.
enum FilterTest
{
    Contains
    Excludes
    Equals
    Differs
    Less
    LessEqual
    Greater
    GreaterEqual
    Matches
}

// One condition on the cells of one column. The filters in force all apply together.
struct ColumnFilter
{
    column:  u32
    test:    FilterTest
    operand: String
}

private const FilterPatternLimits = Parser.RegExpCompileLimits{patternBytes: 512, expansionSteps: 16 * 1024}

private const FilterPrefixes: [7] struct {text: string, test: FilterTest} = [
    {">=", .GreaterEqual},
    {"<=", .LessEqual},
    {"!=", .Differs},
    {">",  .Greater},
    {"<",  .Less},
    {"=",  .Equals},
    {"!",  .Excludes}]

// Reads a filter as a reader types it: a comparison sign and its value, `!` and the text to leave
// out, a regular expression between slashes, or plain text to look for. `=` and `!=` alone test
// for an empty cell. A quantity or a date column only compares with a value of its own kind.
func parseColumnFilter(column: u32, text: string, kind: ColumnKind)->struct {valid: bool, filter: ColumnFilter}
{
    var filter = ColumnFilter{column, .Contains, text}
    if text.count > 2 and text[0] == '/' and text[text.count - 1] == '/'
    {
        filter.test    = .Matches
        filter.operand = text[1 until text.count - 1]
        var expression: Parser.RegExp
        catch expression.compile(filter.operand, FilterPatternLimits, ignoreCase: true) { return {false, filter} }
        return {true, #move filter}
    }

    for prefix in FilterPrefixes where Utf8.startsWith(text, prefix.text)
    {
        filter.test    = prefix.test
        filter.operand = text[prefix.text.count to]
        break
    }

    var valid = true
    switch #complete filter.test
    {
    case .Equals, .Differs, .Matches:
        break

    case .Contains, .Excludes:
        valid = not filter.operand.isEmpty()

    case .Less, .LessEqual, .Greater, .GreaterEqual:
        filter.operand = String.from(Latin1.trim(filter.operand.toString()))
        switch #complete kind
        {
        case .Text:
            valid = not filter.operand.isEmpty()

        case .Integer, .Decimal:
            var quantity: f64
            valid = quantityOf(filter.operand, ref quantity)

        case .Date:
            valid = isDay(filter.operand)
        }
    }

    return {valid, #move filter}
}

// A date filter compares whole days, so a time after the day has no meaning in it.
private func isDay(text: string)->bool => text.count == 10 and isDateCell(text)

impl ColumnFilter
{
    // Words the filter for its chip, under the name of its column.
    mtd const label(name: string)->String
    {
        let strings = texts()
        let value   = cellLabel(.operand)
        if .operand.isEmpty()
        {
            return Format.toString(.test == .Equals ? strings.ui_FilterEmpty : strings.ui_FilterNotEmpty, name)
        }

        switch #complete .test
        {
        case .Contains:     return Format.toString(strings.ui_FilterContains, name, value)
        case .Excludes:     return Format.toString(strings.ui_FilterExcludes, name, value)
        case .Matches:      return Format.toString("% /%/", name, value)
        case .Equals:       return Format.toString("% = %", name, value)
        case .Differs:      return Format.toString("% ≠ %", name, value)
        case .Less:         return Format.toString("% < %", name, value)
        case .LessEqual:    return Format.toString("% ≤ %", name, value)
        case .Greater:      return Format.toString("% > %", name, value)
        case .GreaterEqual: return Format.toString("% ≥ %", name, value)
        }
    }

    mtd const same(other: *const ColumnFilter)->bool
    {
        return .column == other.column and .test == other.test and .operand == other.operand
    }
}

// A filter prepared for a scan: its operand is read and its expression compiled once.
struct FilterMatcher
{
    filter:     ColumnFilter
    typed:      bool     // Whether cells compare by the quantity or the day they spell.
    day:        bool
    quantity:   f64
    words:      Text.NameMatcher
    expression: Parser.RegExp
}

impl FilterMatcher
{
    // Work one cell may cost a regular expression, so a hostile cell ends the scan with a reason.
    private const CellBudget = Parser.RegExpSearchBudget{stepsRemaining: 4 * 1024 * 1024, stackEntries: 8 * 1024}

    func create(filter: ColumnFilter, kind: ColumnKind)->FilterMatcher fail
    {
        var result: #returntype
        result.filter = filter
        switch filter.test
        {
        case .Contains, .Excludes:
            result.words = try Text.NameMatcher.create(filter.operand)

        case .Matches:
            try result.expression.compile(filter.operand, FilterPatternLimits, ignoreCase: true)

        default:
            if kind == .Date
            {
                result.day      = true
                result.typed    = isDay(filter.operand)
                result.quantity = cast(f64, dateKey(filter.operand))
            }
            else if kind != .Text
            {
                result.typed = quantityOf(filter.operand, ref result.quantity)
            }
        }

        return result
    }

    mtd accepts(cell: string)->bool fail
        where .expression keeps cell
        where .words keeps cell
        where ends .expression
        where ends .words
        where ends any Parser.RegExp
    {
        switch #complete .filter.test
        {
        case .Contains:     return .words.isMatch(cell)
        case .Excludes:     return not .words.isMatch(cell)
        case .Matches:      return try .matches(cell)
        case .Equals:       return .equals(cell)
        case .Differs:      return not .equals(cell)
        case .Less:         return .compares(cell, func(order) => order < 0)
        case .LessEqual:    return .compares(cell, func(order) => order <= 0)
        case .Greater:      return .compares(cell, func(order) => order > 0)
        case .GreaterEqual: return .compares(cell, func(order) => order >= 0)
        }
    }

    private mtd matches(cell: string)->bool fail
    {
        var budget = CellBudget
        switch .expression.find(cell, 0, ref budget).status
        {
        case .Match:     return true
        case .Exhausted: fail UnsupportedFormatError{Errors.mkString(texts().err_FilterTooComplex)}
        default:         return false
        }
    }

    // Reads the quantity or the day `cell` spells, and reports whether it spells one.
    private mtd const valueOf(cell: string, value: *f64)->bool
    {
        if not .day
        {
            return quantityOf(cell, value)
        }

        deref value = cast(f64, dateKey(cell))
        return isDateCell(cell)
    }

    private mtd const equals(cell: string)->bool
    {
        var value: f64
        if .typed and .valueOf(cell, ref value)
        {
            return value == .quantity
        }

        return .filter.operand == cell
    }

    // An empty cell, and one that is not of the kind compared, stand on neither side.
    private mtd const compares(cell: string, keeps: func(s32)->bool)->bool
    {
        if not cell.count
        {
            return false
        }

        if not .typed
        {
            return keeps(Text.compareNames(cell, .filter.operand.toString()))
        }

        var value: f64
        return .valueOf(cell, ref value) and keeps(value <=> .quantity)
    }
}
