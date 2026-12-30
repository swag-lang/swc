#global #[Swag.StrictSafety]
#global internal
#global namespace Doc

using Core

// Names what is known of a constant.
private enum ConstantKind: u8
{
    Unknown
    Bool
    Integer
    Name     // A text, or the value of an enum
}

private struct Constant
{
    kind:   ConstantKind
    number: s64             // Value, one for `true`
    name:   string = ""     // The text, or the last part of the name of the value
}

// Reads the constants that a reader of the source could compute: numbers, targets, and what combines them.
private struct ConstantReader
{
    #[Swag.View]
    table: *const ScopeTable
    depth: u32
}

private const MaxConstantDepth = 32_u32

// Returns whether a condition of the source holds.
func evaluateCondition(table: *const ScopeTable, file: u32, place: DeclId, node: NodeId)->Answer
{
    var reader = ConstantReader{table: table}
    let value  = reader.read(file, place, node)
    if value.kind == .Bool
    {
        return value.number ? .Yes : .No
    }

    return table.semantics and table.files[file].module == 0 ? table.semantics.evaluate(file, node) : .Unknown
}

// Returns the value of an integer, unless only a compilation can tell.
func evaluateInteger(table: *const ScopeTable, file: u32, place: DeclId, node: NodeId)->struct { value: s64, isKnown: bool }
{
    var reader = ConstantReader{table: table}
    let value  = reader.read(file, place, node)
    return {value.number, value.kind == .Integer}
}

private impl ConstantReader
{
    mtd read(file: u32, place: DeclId, node: NodeId)->Constant
    {
        if .depth >= MaxConstantDepth
        {
            return {}
        }

        .depth += 1
        defer
        {
            .depth -= 1
        }

        let tree  = .table.tree(file)
        let token = tree.node(node).token
        switch tree.kindOf(node)
        {
        case .BoolLiteral:
            return {.Bool, .table.textOf(file, token) == "true" ? 1 : 0}

        case .IntegerLiteral, .HexaLiteral, .BinaryLiteral:
            return readNumber(.table.textOf(file, token))

        case .SuffixLiteral, .ParenExpr, .CompilerExpression, .CompilerRunExpr, .InitializerExpr:
            return .read(file, place, tree.slot(node, 0))

        case .CastExpr:
            return .read(file, place, Semantic.child(tree, node, Slot.CastExpr.Value))

        case .UnaryExpr:
            let value = .read(file, place, Semantic.child(tree, node, Slot.UnaryExpr.Value))
            let sign  = .table.textOf(file, token)
            if value.kind == .Bool and sign == "not"
            {
                return {.Bool, 1 - value.number}
            }

            return value.kind == .Integer and sign == "-" ? exactly(widen(value.number).negated()) : {}

        case .LogicalExpr:
            let left  = .read(file, place, Semantic.child(tree, node, Slot.LogicalExpr.Left))
            let right = .read(file, place, Semantic.child(tree, node, Slot.LogicalExpr.Right))
            let isOr  = .table.textOf(file, token) == "or"
            if left.kind == .Bool and (left.number != 0) == isOr
            {
                return left
            }

            return left.kind == .Bool ? right : {}

        case .RelationalExpr:
            return compareConstants(.table.textOf(file, token),
                                    .read(file, place, Semantic.child(tree, node, Slot.RelationalExpr.Left)),
                                    .read(file, place, Semantic.child(tree, node, Slot.RelationalExpr.Right)))

        case .BinaryExpr:
            return combineConstants(.table.textOf(file, token),
                                    .read(file, place, Semantic.child(tree, node, Slot.BinaryExpr.Left)),
                                    .read(file, place, Semantic.child(tree, node, Slot.BinaryExpr.Right)))

        case .Identifier, .MemberAccessExpr:
            return .readName(file, place, node)

        case .AutoMemberAccessExpr:
            return {.Name, 0, .table.textOf(file, tree.node(tree.slot(node, 0)).token)}

        case .StringLiteral:
            return {.Name, 0, .table.textOf(file, token)}

        case .CompilerCall:

            // Only the presence of a tag is known, so it has the value that the source gives instead.
            let values = Semantic.childList(tree, node, Slot.CompilerCall.Children)
            return .table.textOf(file, token) == "#gettag" and values.count == 3 ? .read(file, place, values[2]) : {}

        case .CompilerCallOne:
            return .table.textOf(file, token) == "#hastag" ? .readTag(file, tree.slot(node, 0)) : {}

        case .CompilerLiteral:
            return .readTarget(.table.textOf(file, token))

        default:
            return {}
        }
    }

    // Returns whether the compilation defines the tag that a literal names.
    mtd const readTag(file: u32, node: NodeId)->Constant
    {
        let tree = .table.tree(file)
        var name = node
        while tree.kindOf(name) == .CompilerExpression or
              tree.kindOf(name) == .ParenExpr or
              tree.kindOf(name) == .InitializerExpr
        {
            name = tree.slot(name, 0)
        }

        let text  = .table.textOf(file, tree.node(name).token)
        let isSet = text.count > 1 and Slice.findLinear(.table.tags, text[1 until text.count - 1]) != Swag.U64.Max
        return {.Bool, isSet ? 1 : 0}
    }

    mtd readName(file: u32, place: DeclId, node: NodeId)->Constant
    {
        let id = .table.resolve(file, place, node)
        if id == 0
        {
            return .readCount(file, place, node)
        }

        let decl = ref .table.decls[id]
        let tree = .table.tree(decl.file)
        if decl.kind == .EnumValue
        {
            return {.Name, 0, .table.nameText(decl.name)}
        }

        if decl.kind != .Constant or tree.kindOf(decl.node) != .SingleVarDecl
        {
            return {}
        }

        return .read(decl.file, decl.parent, Semantic.child(tree, decl.node, Slot.SingleVarDecl.Init))
    }

    // Reads `Enum.count`.
    mtd readCount(file: u32, place: DeclId, node: NodeId)->Constant
    {
        let tree = .table.tree(file)
        if tree.kindOf(node) != .MemberAccessExpr
        {
            return {}
        }

        let name  = Semantic.child(tree, node, Slot.MemberAccessExpr.Name)
        let owner = .table.resolve(file, place, Semantic.child(tree, node, Slot.MemberAccessExpr.Left))
        if owner == 0 or
           .table.decls[owner].kind != .Enum or
           .table.textOf(file, tree.node(name).token) != "count"
        {
            return {}
        }

        var result = Constant{kind: .Integer}
        for i in owner + 1 until cast(u32, .table.decls.count)
        {
            let decl = ref .table.decls[i]
            if decl.parent != owner or decl.kind != .EnumValue
            {
                break
            }

            result.number += 1
        }

        return result
    }

    mtd const readTarget(word: string)->Constant
    {
        switch word
        {
        case "#os":      return {.Name, 0, .table.os == .Windows ? "Windows" : "Linux"}
        case "#arch":    return {.Name, 0, "X86_64"}
        case "#command": return {.Name, 0, "Build"}
        default:         return {}
        }
    }
}

private func readNumber(text: string)->Constant
{
    var value: Semantic.WideInteger
    return Semantic.parseInteger(text, ref value) ? exactly(value) : {}
}

private func widen(number: s64)->Semantic.WideInteger => Semantic.WideInteger.fromBits(cast #bit(u64, number), true)

// Returns a constant with this value, or nothing known when 64 bits do not hold it.
private func exactly(value: Semantic.WideInteger)->Constant
{
    return value.fits(.S64) ? Constant{.Integer, cast #bit(s64, value.toBits())} : {}
}

private func compareConstants(sign: string, left, right: Constant)->Constant
{
    if left.kind != right.kind or left.kind == .Unknown
    {
        return {}
    }

    let isSame = left.number == right.number and left.name == right.name
    switch sign
    {
    case "==": return {.Bool, isSame ? 1 : 0}
    case "!=": return {.Bool, isSame ? 0 : 1}
    case "<":  return left.kind == .Integer ? Constant{.Bool, left.number < right.number ? 1 : 0} : {}
    case ">":  return left.kind == .Integer ? Constant{.Bool, left.number > right.number ? 1 : 0} : {}
    case "<=": return left.kind == .Integer ? Constant{.Bool, left.number <= right.number ? 1 : 0} : {}
    case ">=": return left.kind == .Integer ? Constant{.Bool, left.number >= right.number ? 1 : 0} : {}
    default:   return {}
    }
}

private func combineConstants(sign: string, left, right: Constant)->Constant
{
    if left.kind != .Integer or right.kind != .Integer
    {
        return {}
    }

    let a    = left.number
    let b    = right.number
    var wide = widen(a)
    switch sign
    {
    case "+":  return wide.add(widen(b)) ? exactly(wide) : {}
    case "-":  return wide.add(widen(b).negated()) ? exactly(wide) : {}
    case "*":  return wide.multiply(widen(b)) ? exactly(wide) : {}
    case "/":  return b > 0 ? Constant{.Integer, a / b} : {}
    case "%":  return b > 0 ? Constant{.Integer, a % b} : {}
    case "|":  return {.Integer, a | b}
    case "&":  return {.Integer, a & b}
    case "<<": return 0 <= b and b < 63 and wide.shiftLeft(cast(u64, b)) ? exactly(wide) : {}
    case ">>": return 0 <= b and b < 63 ? Constant{.Integer, a >> cast(u32, b)} : {}
    default:   return {}
    }
}
