#global internal
#global namespace Semantic

using Core

// Reports the names that stand for several declarations, and shows these.

// Returns what a declaration is, such as `function`.
func familyOf(kind: SymbolKind)->string
{
    switch kind
    {
    case .Namespace:        return "namespace"
    case .Struct, .Generic: return "struct"
    case .Enum:             return "enum"
    case .Interface:        return "interface"
    case .Alias:            return "alias"
    case .Constant:         return "constant"
    case .Global:           return "variable"
    case .Function:         return "function"
    case .Attribute:        return "attribute"
    case .Group:            return "group"
    default:                return ""
    }
}

// Reports a call of a function declared in a block that a function of the same name around the block would answer.
func rejectOuterCall(body: *Body, node: NodeId, local, outer: SymbolId)->Operand
{
    let program = body.program
    let text    = program.names.get(program.symbols[local].name)
    body.report(.SemaErrAmbiguousOuterCall, node, {"sym", text})
    for symbol in [local, outer]
    {
        let item = deref ref program.symbols[symbol]
        if item.token != NoToken
        {
            program.reportToken(item.unit, .SemaNoteCouldBe, item.token, {"sym", text}, {"a-sym-fam", articleOf(item.kind)})
        }
    }

    return Operand.error()
}

// Reports a name that several declarations have, each one in a note.
func rejectAmbiguous(body: *Body, node: NodeId, name: NameId, choices: [..] const SymbolId)->Operand
{
    let program = body.program
    let text    = program.names.get(name)
    var family  = choices.count != 0 ? familyOf(program.symbols[choices[0]].kind) : ""
    for symbol in choices where familyOf(program.symbols[symbol].kind) != family
    {
        family = ""
    }

    body.report(.SemaErrAmbiguousSymbol, node, {"what", family.count != 0 ? Format.toString("% name", family) : "name"}, {"sym", text})
    for symbol in choices
    {
        let item = deref ref program.symbols[symbol]
        let what = familyOf(item.kind)
        if item.token == NoToken or what.count == 0
        {
            continue
        }

        program.reportToken(item.unit, .SemaNoteCouldBe, item.token, {"sym", text}, {"a-sym-fam", articleOf(item.kind)})
    }

    return Operand.error()
}
