#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Tells what an expression that an error refuses is, for its message and its notes.

// Returns what a name stands for, with its article.
func articleOf(kind: SymbolKind)->String
{
    let what    = familyOf(kind)
    let isVowel = what.count != 0 and (what[0] == 'a' or what[0] == 'e' or what[0] == 'i')
    return Format.toString(isVowel ? "an %" : "a %", what)
}

// Returns what a type is, with its article.
func describeType(program: *Program, type: TypeId)->string
{
    let kind = program.types.kindOf(type)
    switch kind
    {
    case .Struct:           return "a struct"
    case .Record:           return "an anonymous struct"
    case .Enum:             return "an enum"
    case .Interface:        return "an interface"
    case .Bool:             return "a boolean"
    case .String, .CString: return "a string"
    case .Array:            return "an array"
    case .Slice:            return "a slice"
    default:                break
    }

    return TypeTable.isInteger(kind)
           ? "an integer"
           : TypeTable.isFloat(kind) ? "a floating-point number" : TypeTable.isAddress(kind) ? "a pointer" : "a value"
}

// Returns what an expression that is not a value names, and what this is, for a message. Both are empty when it
// names nothing.
private func describeName(body: *Body, value: Operand)->struct {name: String, family: String}
{
    let program = body.program
    switch value.kind
    {
    case .Type:
        return {program.typeName(value.type), String.from(describeType(program, value.type))}

    case .Scope, .Functions, .Generic:
        let symbol = ref program.symbols[value.first]
        return {String.from(program.names.get(symbol.name)), articleOf(symbol.kind)}

    default:
        return {String{}, String{}}
    }
}

// Reports that an expression names something that `id` refuses.
func rejectFamily(body: *Body, id: DiagnosticId, value: Operand, node: NodeId)->Operand
{
    let what = describeName(body, value)
    return what.name.isEmpty()
           ? body.reject(id, node)
           : body.reject(id, node, {"sym", what.name}, {"a-sym-fam", what.family})
}

// Reports an expression that is not a type, with what the name at its end stands for.
func rejectNotType(body: *Body, value: Operand, node: NodeId)->Operand
{
    let tree = body.tree()
    if value.kind == .Scope or value.kind == .Functions or not value.isValue()
    {
        return rejectFamily(body, .SemaErrNotType, value, node)
    }

    let isPath = tree.kindOf(node) == .MemberAccessExpr
    let last   = isPath ? tree.child(node, Slot.MemberAccessExpr.Name) : node
    if tree.kindOf(last) != .Identifier
    {
        return body.reject(.SemaErrNotType, node)
    }

    let name   = body.nameOf(last)
    let symbol = isPath or body.findLocal(name) != 0 ? 0_u32 : findSymbol(body, name)
    let isEnum = isPath and value.isKnown() and body.kindOf(value.type) == .Enum
    let what   = isEnum ? "an enum value" : isPath ? "a value" : "a variable"
    let family = symbol != 0 ? articleOf(body.program.symbols[symbol].kind) : String.from(what)
    return body.reject(.SemaErrNotType, node, {"sym", body.program.names.get(name)}, {"a-sym-fam", family})
}

// Returns the call, or the overloaded operator, whose result a place is a part of.
private func makerOf(tree: *const SyntaxTree, node: NodeId)->NodeId
{
    var inner = insideParens(tree, node)
    for
    {
        switch tree.kindOf(inner)
        {
        case .MemberAccessExpr: inner = tree.child(inner, Slot.MemberAccessExpr.Left)
        case .IndexExpr, .IndexListExpr: inner = tree.slot(inner, 0)
        default: return tree.kindOf(inner) == .CallExpr ? inner : 0_u32
        }

        inner = insideParens(tree, inner)
    }

    return 0
}

// Reports that a part of the result of a call is assigned, which nothing could read after.
func rejectTemporary(body: *Body, node: NodeId)->Operand
{
    let tree = body.tree()
    let made = makerOf(tree, node)
    if made == 0
    {
        return body.reject(.SemaErrAssignToTemporary, node)
    }

    let type = evaluateQuietly(body, made).type
    var name = insideParens(tree, tree.child(made, Slot.CallExpr.Callee))
    name = tree.kindOf(name) == .GenericArgListExpr ? tree.child(name, Slot.GenericArgListExpr.What) : name
    name = tree.kindOf(name) == .MemberAccessExpr ? tree.child(name, Slot.MemberAccessExpr.Name) : name
    if tree.kindOf(name) == .Identifier
    {
        body.report(.SemaErrAssignToTemporary, node, {"sym", body.program.names.get(body.nameOf(name))})
    }
    else
    {
        body.report(.SemaErrAssignToTemporary, node)
    }

    if type != Native.Invalid
    {
        body.report(.SemaNoteTemporaryCopyHere, made, {"type", body.program.typeName(type)})
    }

    return Operand.error()
}

// Reports an expression whose value has no address, at what asks for it.
func rejectAddress(body: *Body, asked, node: NodeId)->Operand
{
    discard body.rejectToken(.SemaErrTakeAddressNotLvalue, asked)
    body.report(.SemaNoteExpressionNotAddressable, node)
    return Operand.error()
}

// Reports an expression that only the running program knows, with the variable that it reads. `used` is the one that the
// functions it calls read, or zero.
func rejectNotConst(body: *Body, node: NodeId, used: SymbolId = 0)->Operand
{
    body.report(.SemaErrExprNotConst, node)
    let name = variableIn(body, node)
    if name != 0
    {
        body.report(.SemaNoteNotConstant, name, {"sym", body.program.names.get(body.nameOf(name))}, {"a-sym-fam", "a variable"})
    }
    else if used != 0
    {
        let symbol = deref ref body.program.symbols[used]
        body.program.reportToken(symbol.unit, .SemaNoteNotConstant, symbol.token, {"sym", body.program.names.get(symbol.name)}, {"a-sym-fam", "a variable"})
    }

    return Operand.error()
}

// Returns the first name of an expression that is a variable, or zero.
private func variableIn(body: *Body, node: NodeId)->NodeId
{
    let tree = body.tree()
    switch tree.kindOf(node)
    {
    case .Identifier:
        let name  = body.nameOf(node)
        let local = body.findLocal(name)
        if local != 0
        {
            return body.locals[local - 1].value.isKnown() ? 0_u32 : node
        }

        let symbol = findSymbol(body, name)
        return symbol != 0 and body.program.symbols[symbol].kind == .Global ? node : 0_u32

    case .MemberAccessExpr:
        return variableIn(body, tree.child(node, Slot.MemberAccessExpr.Left))

    case .NamedArgument:
        return variableIn(body, tree.child(node, Slot.NamedArgument.Value))

    case .ClosureExpr, .FunctionExpr, .CompilerCodeBlock, .CompilerCodeExpr:
        return 0

    default:
        break
    }

    var children: Array!{NodeId}
    tree.children(node, ref children)
    for child in children
    {
        let found = variableIn(body, child)
        if found != 0
        {
            return found
        }
    }

    return 0
}

// Adds to an error the `scope` around it.
func noteScope(body: *Body, scope_: *const JumpScope)
{
    if scope_.node != 0
    {
        discard body.rejectToken(.SemaNoteEnclosingScopeHere, scope_.node)
    }
}

// Reports a value given to a field that a struct does not have.
func reportMissingField(body: *Body, type: TypeId, layout: StructLayout, given: NodeId)
    where ends any Program.kept
{
    let program = body.program
    let name    = program.names.get(body.nameOf(given))
    body.report(.SemaErrMissingStructMember, given, {"requested-type", program.typeName(type)}, {"value", name})
    noteFields(program, layout)
}

// Adds to an error the names of the fields of a struct.
private func noteFields(program: *Program, layout: StructLayout)
{
    var names: NameList
    for i in layout.fieldCount
    {
        let field = ref program.types.fields[layout.firstField + i]
        if field.name != 0 and not field.isPrivate
        {
            names.add(program.names.get(field.name))
        }
    }

    if names.count != 0
    {
        program.explain(.SemaNoteAvailableStructFields, {"values", names.text})
    }
}
