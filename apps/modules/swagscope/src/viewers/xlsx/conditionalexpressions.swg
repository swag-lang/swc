#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Xlsx

using Core

private enum ConditionalExpressionKind
{
    None
    EvenRow
    OddRow
    Compare
    BooleanCell
    Constant
    ErrorCell
    SoundCell
    TextLength
    CurrentMonth
    NumberLiteral
    TextLiteral
}

private struct ConditionalReference
{
    address:     Address
    fixedRow:    bool
    fixedColumn: bool
}

private struct ConditionalPredicate
{
    kind:    ConditionalExpressionKind
    left:    ConditionalReference
    right:   ConditionalReference
    op:      string = ""
    factor:  f64    = 1
    literal: String
}

private func conditionalReference(source: string)->ConditionalReference fail
{
    var result: #returntype
    var plain:  String
    var columnDone = false
    for byte, index in source
    {
        if byte == '$'
        {
            if index == 0
            {
                result.fixedColumn = true
            }
            else if not columnDone and
                    plain.count and
                    index + 1 < source.count and
                    Latin1.isDigit(source[index + 1])
            {
                result.fixedRow = true
                columnDone      = true
            }
            else
            {
                fail Errors.InvalidFormatError{}
            }

            continue
        }

        columnDone = columnDone or Latin1.isDigit(byte)
        plain      += byte
    }

    result.address = try Address.parse(plain)
    return result
}

struct ConditionalTextOperand
{
    value: String
    valid: bool
}

// Formula operands are decoded as text without trimming the characters inside the quotes.
func conditionalTextLiteral(source: string)->ConditionalTextOperand
{
    if source.count < 2 or source[0] != '"' or source[source.count - 1] != '"'
    {
        return {}
    }

    var result: #returntype
    var index = 1_u64
    while index < source.count - 1
    {
        let value = source[index]
        index += 1
        if value == '"'
        {
            if index >= source.count - 1 or source[index] != '"'
            {
                return {}
            }

            index += 1
        }

        result.value += value
    }

    result.valid = true
    return result
}

private func conditionalUngroup(source: string)->string
{
    var text = source
    while text.count > 2 and text[0] == '(' and text[text.count - 1] == ')'
    {
        var depth  = 0_s32
        var quoted = false
        for value, index in text
        {
            if value == '"'
            {
                quoted = not quoted
            }
            else if not quoted and value == '('
            {
                depth += 1
            }
            else if not quoted and value == ')'
            {
                depth -= 1
                if not depth and index + 1 < text.count
                {
                    return text
                }
            }
        }

        if depth
        {
            return text
        }

        text = text[1 until text.count - 1]
    }

    return text
}

private func parseConditionalPredicate(source: string)->ConditionalPredicate
{
    var result: #returntype
    let text     = conditionalUngroup(source)
    let constant = catch StrConv.toF64(text) orelse Swag.F64.NaN
    if Math.isFinite(constant)
    {
        result.kind   = .Constant
        result.factor = constant
        return result
    }

    if text == "TRUE()" or text == "FALSE()"
    {
        result.kind   = .Constant
        result.factor = text == "TRUE()" ? 1 : 0
        return result
    }

    if Utf8.startsWith(text, "NOT(ISERROR(") and Utf8.endsWith(text, "))")
    {
        result.left = catch conditionalReference(text[12 until text.count - 2]) { return {} }
        result.kind = .SoundCell
        return result
    }

    if Utf8.startsWith(text, "ISERROR(") and text[text.count - 1] == ')'
    {
        result.left = catch conditionalReference(text[8 until text.count - 1]) { return {} }
        result.kind = .ErrorCell
        return result
    }

    if Utf8.startsWith(text, "MONTH(")
    {
        let closing = Utf8.indexOf(text, ')'_rune)
        if closing != Swag.U64.Max and text[closing to ] == ")=MONTH(TODAY())"
        {
            result.left = catch conditionalReference(text[6 until closing]) { return {} }
            result.kind = .CurrentMonth
        }

        return result
    }

    switch text
    {
    case "MOD(ROW(),2)=0":
        result.kind = .EvenRow
        return result

    case "MOD(ROW(),2)=1":
        result.kind = .OddRow
        return result
    }

    for byte, at in text where byte == '<' or byte == '>' or byte == '='
    {
        var end = at + 1
        if end < text.count and (text[end] == '=' or (byte == '<' and text[end] == '>'))
        {
            end += 1
        }

        // Keep the operator in static storage after the formula buffer is released.
        switch text[at until end]
        {
        case "<":  result.op = "lessThan"
        case "<=": result.op = "lessThanOrEqual"
        case ">":  result.op = "greaterThan"
        case ">=": result.op = "greaterThanOrEqual"
        case "=":  result.op = "equal"
        case "<>": result.op = "notEqual"
        default:   return {}
        }

        let right = text[end to]
        let scale = Utf8.indexOf(right, '*'_rune)
        let left  = text[until at]
        if Utf8.startsWith(left, "LEN(") and left[left.count - 1] == ')'
        {
            result.left   = catch conditionalReference(left[4 until left.count - 1]) { return {} }
            result.factor = catch StrConv.toF64(right) { return {} }
            if Math.isFinite(result.factor)
            {
                result.kind = .TextLength
            }

            return result
        }

        result.left = catch conditionalReference(left) { return {} }
        let numeral = catch StrConv.toF64(right) orelse Swag.F64.NaN
        if Math.isFinite(numeral)
        {
            result.kind   = .NumberLiteral
            result.factor = numeral
            return result
        }

        var literal = conditionalTextLiteral(right)
        if literal.valid
        {
            result.kind    = .TextLiteral
            result.literal = #move literal.value
            return result
        }

        result.right = catch conditionalReference(scale == Swag.U64.Max ? right : right[until scale]) { return {} }
        if scale != Swag.U64.Max
        {
            result.factor = catch StrConv.toF64(right[scale + 1 to]) { return {} }
            if not Math.isFinite(result.factor)
            {
                return {}
            }
        }

        result.kind = .Compare
        return result
    }

    result.left = catch conditionalReference(text) { return {} }
    result.kind = .BooleanCell
    return result
}

private func referencedCell(reference: ConditionalReference, address, anchor: Address, sheet: *const Sheet)->maybe *const Cell
{
    var row    = cast(s64, reference.address.row)
    var column = cast(s64, reference.address.column)
    if not reference.fixedRow
    {
        row += cast(s64, address.row) - cast(s64, anchor.row)
    }

    if not reference.fixedColumn
    {
        column += cast(s64, address.column) - cast(s64, anchor.column)
    }

    if row < 0 or row >= sheet.rowCount or column < 0 or column >= cast(s64, sheet.columns.count)
    {
        return null
    }

    return sheet.cellAt({cast(u32, row), cast(u32, column)})
}

func compareConditionalText(cell: maybe *const Cell, literal, op: string)->bool
{
    if cell and cell.error
    {
        return false
    }

    let equal = (not cell and not literal.count) or
                (cell and
                 not cell.numeric and
                 not cell.boolean and
                 Utf8.compare(cell.text, literal, .UnicodeNoCase) == 0)
    return (op == "equal" and equal) or (op == "notEqual" and not equal)
}

private func compareStoredCells(left, right: maybe *const Cell, op: string, factor: f64)->bool
{
    if not left or not right or left.error or right.error
    {
        return false
    }

    if left.numeric and right.numeric
    {
        let scaled = right.number * factor
        return Math.isFinite(left.number) and
               Math.isFinite(scaled) and
               compareConditionalValues(op, left.number, scaled)
    }

    if factor != 1
    {
        return false
    }

    if left.boolean and right.boolean
    {
        return compareConditionalValues(op, left.number, right.number)
    }

    if not right.numeric and not right.boolean
    {
        return compareConditionalText(left, right.text, op)
    }

    return op == "notEqual"
}

private func conditionalTextLength(cell: maybe *const Cell)->f64
{
    if not cell
    {
        return 0
    }

    if cell.numeric
    {
        return cast(f64, generalNumber(cell.number).count)
    }

    if cell.boolean
    {
        return cell.number != 0 ? 4 : 5
    }

    return cast(f64, Utf8.countRunes(cell.text))
}

private impl ConditionalPredicate
{
    mtd const valid()->bool => .kind != .None

    mtd const isReference()->bool => .kind == .BooleanCell

    mtd const matchesCellComparison(address, anchor: Address, sheet: *const Sheet, op: string)->bool
    {
        let left  = sheet.cellAt(address)
        let right = referencedCell(.left, address, anchor, sheet)
        return compareStoredCells(left, right, op, 1)
    }

    mtd const matches(address, anchor: Address, sheet: *const Sheet, today: Time.DateTime)->bool
    {
        switch .kind
        {
        case .None:
            return false

        case .EvenRow:
            return address.row % 2 == 1

        case .OddRow:
            return address.row % 2 == 0

        case .Constant:
            return .factor != 0

        case .ErrorCell:
            let cell = referencedCell(.left, address, anchor, sheet)
            return cell and cell.error

        case .SoundCell:
            let cell = referencedCell(.left, address, anchor, sheet)
            return not cell or not cell.error

        case .TextLength:
            let cell = referencedCell(.left, address, anchor, sheet)
            return (not cell or not cell.error) and compareConditionalValues(.op, conditionalTextLength(cell), .factor)

        case .BooleanCell:
            if let cell = referencedCell(.left, address, anchor, sheet)
            {
                return cell.boolean and cell.number != 0
            }

            return false

        case .CurrentMonth:
            if let cell = referencedCell(.left, address, anchor, sheet)
            {
                if cell.numeric
                {
                    let date = catch excelDate(Math.floor(cell.number), sheet.autoFilter.date1904) { return false }
                    let now  = today.year ? today : Time.DateTime.now()
                    return date.isValid() and date.month == now.month
                }
            }

            return false

        case .NumberLiteral:
            if let cell = referencedCell(.left, address, anchor, sheet)
            {
                return cell.numeric and
                       Math.isFinite(cell.number) and
                       compareConditionalValues(.op, cell.number, .factor)
            }

            return false

        case .TextLiteral:
            let cell = referencedCell(.left, address, anchor, sheet)
            return compareConditionalText(cell, .literal, .op)

        case .Compare:
            let left  = referencedCell(.left, address, anchor, sheet)
            let right = referencedCell(.right, address, anchor, sheet)
            return compareStoredCells(left, right, .op, .factor)
        }
    }
}

struct ConditionalExpression
{
    private terms: Array!{ConditionalPredicate}
}

// Compile at most four independent conditions. No evaluation of workbook formula cells is involved.
func parseConditionalExpression(source: string)->ConditionalExpression
{
    var result: #returntype
    if not source.count or source.count > 128
    {
        return result
    }

    var normalized: String
    var quoted = false
    for byte in source
    {
        if byte == '"'
        {
            quoted = not quoted
        }

        if quoted or not Latin1.isSpace(byte)
        {
            normalized += quoted ? byte : Latin1.toUpper(byte)
        }
    }

    if quoted
    {
        return result
    }

    let expression = normalized.toString()
    let text       = conditionalUngroup(Utf8.startsWith(expression, "=") ? expression[1 to] : expression)
    if not Utf8.startsWith(text, "AND(")
    {
        let term = parseConditionalPredicate(text)
        if term.valid()
        {
            result.terms.add(term)
        }

        return result
    }

    if text[text.count - 1] != ')'
    {
        return result
    }

    let arguments = text[4 until text.count - 1]
    var depth     = 0_s32
    var start     = 0_u64
    for index in 0 until arguments.count + 1
    {
        if index < arguments.count
        {
            let byte = arguments[index]
            if byte == '"'
            {
                quoted = not quoted
            }

            if quoted
            {
                continue
            }

            if byte == '('
            {
                depth += 1
            }
            else if byte == ')'
            {
                depth -= 1
                if depth < 0
                {
                    return {}
                }
            }

            if byte != ',' or depth != 0
            {
                continue
            }
        }

        if depth or result.terms.count == 4
        {
            return {}
        }

        let term = parseConditionalPredicate(arguments[start until index])
        if not term.valid()
        {
            return {}
        }

        result.terms.add(term)
        start = index + 1
    }

    return result
}

impl ConditionalExpression
{
    mtd const valid()->bool => not .terms.isEmpty()

    mtd const isReference()->bool => .terms.count == 1 and .terms[0].isReference()

    mtd const matchesCellComparison(address, anchor: Address, sheet: *const Sheet, op: string)->bool
    {
        return .isReference() and .terms[0].matchesCellComparison(address, anchor, sheet, op)
    }

    mtd const matches(address, anchor: Address, sheet: *const Sheet, today: Time.DateTime)->bool
    {
        for ref term in .terms
        {
            if not term.matches(address, anchor, sheet, today)
            {
                return false
            }
        }

        return .valid()
    }
}
