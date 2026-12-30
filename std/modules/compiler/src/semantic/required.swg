#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

// Reports the types whose values cannot start as zeros.

// Reports a value that does not get everything its type needs.
func rejectDefault(body: *Body, type: TypeId, node: NodeId)->Operand
{
    body.report(.SemaErrTypeRequiresInit, node, {"type", body.program.typeName(type)})
    noteRequired(body, type)
    return Operand.error()
}

// Adds to an error the field that keeps a type from having a default value.
func noteRequired(body: *Body, type: TypeId)
{
    let program = body.program
    var inner   = type
    while program.types.kindOf(inner) == .Array
    {
        inner = program.types.get(inner).element
    }

    if program.types.kindOf(inner) != .Struct
    {
        return
    }

    let layout = deref program.types.structOf(inner)
    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        if isRequired(body, field)
        {
            noteField(program, layout, field)
            return
        }
    }
}

// Returns whether a value of a struct must give a field, which has no default value.
func isRequired(body: *Body, field: Field)->bool => field.init == 0 and not field.isLate and needsValue(body, field.type)

// Adds to an error the declaration of a field that needs a value.
func noteField(program: *Program, layout: StructLayout, field: Field)
{
    if layout.symbol == 0 or field.token == NoToken
    {
        return
    }

    let unit = program.symbols[layout.symbol].unit
    program.reportToken(unit, .SemaNoteRequiredStructFieldDeclaredHere, field.token, {"value", program.names.get(field.name)})
}

// Returns whether a function `opSet` leaves its value as it was, which has no meaning when the type needs one.
//
// Only one that never names its receiver is known to.
func leavesUnset(program: *Program, function: u32)->bool
{
    let info = deref program.function(function)
    let unit = program.symbols[info.symbol].unit
    let tree = program.treeOf(unit)
    if info.attributes.flags & .FullInit or
       tree.kindOf(info.node) != .FunctionDecl or
       tree.child(info.node, Slot.FunctionDecl.Body) == 0
    {
        return false
    }

    var first, last = NoToken
    program.extentOf(unit, tree.child(info.node, Slot.FunctionDecl.Body), ref first, ref last)
    for token in first until last
    {
        let kind = program.tokenKind(unit, token)
        if kind == .SymDot or kind == .Identifier and program.nameOf(unit, token) == ReceiverName
        {
            return false
        }
    }

    return true
}
