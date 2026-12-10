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
}

private struct ConditionalReference
{
    address: Address
    fixedRow: bool
    fixedColumn: bool
}

struct ConditionalExpression
{
    kind: ConditionalExpressionKind
    left: ConditionalReference
    right: ConditionalReference
    op: string = ""
    factor: f64 = 1
}

private func conditionalReference(source: string)->ConditionalReference fail
{
    var result: #returntype
    var plain: String
    var columnDone = false
    for byte, index in source
    {
        if byte == '$'
        {
            if index == 0
            {
                result.fixedColumn = true
            }
            else if not columnDone and plain.count and index + 1 < source.count and Latin1.isDigit(source[index + 1])
            {
                result.fixedRow = true
                columnDone = true
            }
            else
            {
                fail Errors.InvalidFormatError{}
            }

            continue
        }

        columnDone = columnDone or Latin1.isDigit(byte)
        plain += byte
    }

    result.address = try Address.parse(plain)
    return result
}

// Compile bounded row parity, cached Boolean references and comparisons of cached values.
func parseConditionalExpression(source: string)->ConditionalExpression
{
    var result: #returntype
    if not source.count or source.count > 128
    {
        return result
    }

    var formula: String
    for byte in source where not Latin1.isSpace(byte)
    {
        formula += Latin1.toUpper(byte)
    }

    let text = formula.toString()
    switch text
    {
    case "MOD(ROW(),2)=0": result.kind = .EvenRow; return result
    case "MOD(ROW(),2)=1": result.kind = .OddRow; return result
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
        case "<": result.op = "lessThan"
        case "<=": result.op = "lessThanOrEqual"
        case ">": result.op = "greaterThan"
        case ">=": result.op = "greaterThanOrEqual"
        case "=": result.op = "equal"
        case "<>": result.op = "notEqual"
        default: return {}
        }

        let right = text[end to]
        let scale = Utf8.indexOf(right, '*'_rune)
        result.left = catch conditionalReference(text[until at]) { return {}; }
        result.right = catch conditionalReference(scale == Swag.U64.Max ? right : right[until scale]) { return {}; }
        if scale != Swag.U64.Max
        {
            result.factor = catch StrConv.toF64(right[scale + 1 to]) { return {}; }
            if not Math.isFinite(result.factor)
            {
                return {}
            }
        }

        result.kind = .Compare
        return result
    }

    result.left = catch conditionalReference(text) { return {}; }
    result.kind = .BooleanCell
    return result
}

private func referencedCell(reference: ConditionalReference, address, anchor: Address, sheet: *const Sheet)->maybe *const Cell
{
    var row = cast(s64, reference.address.row)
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

impl ConditionalExpression
{
    mtd const valid()->bool => .kind != .None

    mtd const isReference()->bool => .kind == .BooleanCell

    mtd const matchesCellComparison(address, anchor: Address, sheet: *const Sheet, op: string)->bool
    {
        let left = sheet.cellAt(address)
        let right = referencedCell(.left, address, anchor, sheet)
        if not left or not right
        {
            return false
        }

        if left.numeric and right.numeric
        {
            return Math.isFinite(left.number) and Math.isFinite(right.number) and
                   compareConditionalValues(op, left.number, right.number)
        }

        if left.numeric or right.numeric or left.boolean or right.boolean or
           not left.text.count or not right.text.count
        {
            return false
        }

        let equal = Utf8.compare(left.text, right.text, .UnicodeNoCase) == 0
        return (op == "equal" and equal) or (op == "notEqual" and not equal)
    }

    mtd const matches(address, anchor: Address, sheet: *const Sheet)->bool
    {
        switch .kind
        {
        case .None: return false
        case .EvenRow: return address.row % 2 == 1
        case .OddRow: return address.row % 2 == 0
        case .BooleanCell:
            if let cell = referencedCell(.left, address, anchor, sheet)
            {
                return cell.boolean and cell.number != 0
            }

            return false

        case .Compare:
            let left = referencedCell(.left, address, anchor, sheet)
            let right = referencedCell(.right, address, anchor, sheet)
            if not left or not right or not left.numeric or not right.numeric
            {
                return false
            }

            let scaled = right.number * .factor
            return Math.isFinite(left.number) and Math.isFinite(scaled) and compareConditionalValues(.op, left.number, scaled)
        }
    }
}
