#global internal
#global namespace Semantic

using Core

// Remembers that a source implements a type, which lets its code use what the type hides.
func addImplementation(program: *Program, owner: SymbolId, unit: u32)
{
    program.implementers.add(cast(u64, owner) << 32 | unit, true)
}

// Returns whether the code of `body` can use what the declaration `owner` of a type hides.
//
// The source that declares the type can, and so can those that implement it. An expression belongs
// to the source it is written in, wherever it is expanded. An `impl` in another module opens nothing.
func isInsideType(body: *Body, owner: SymbolId)->bool
{
    let program = body.program
    return program.symbols[owner].unit == body.unit or not isOfOther(body, owner) and isImplementer(program, owner, body.unit)
}

// Returns whether a source holds an `impl` of the declaration `owner` of a type.
func isImplementer(program: *const Program, owner: SymbolId, unit: u32)->bool
{
    return program.implementers.contains(cast(u64, owner) << 32 | unit)
}

// Refuses a member that a type does not have, or that it does not show to the code.
func rejectMember(body: *Body, what: string, type: TypeId, name: NameId, node: NodeId)->Operand
{
    let program = body.program
    let text    = program.names.get(name)
    let owner   = body.kindOf(type) == .Struct
                  ? program.types.structOf(type).symbol
                  : body.kindOf(type) == .Enum ? program.types.enumOf(type).symbol : 0_u32
    let hidden = owner == 0 or isOfOther(body, owner) ? 0_u32 : program.find(owner, name)
    if hidden != 0 and program.symbols[hidden].isPrivate and program.symbols[hidden].kind == .Function
    {
        return body.reject(.SemaErrMethodPrivate, node, {"sym", text}, {"type", program.typeName(type)})
    }

    let id   = unknownMemberOf(body, type)
    let near = id == .SemaErrUnknownSymbol ? nearestMember(body, owner, type, name) : ""
    return near.count == 0
           ? body.reject(id, node, {"what", what}, {"type", program.typeName(type)}, {"sym", text})
           : body.reject(id, node, {"what", what}, {"type", program.typeName(type)}, {"sym", text}, {"value", near})
}

// Returns whether a source can use a private declaration of another one, which is a member of a type that both of
// them implement or declare.
func sharesHidden(program: *const Program, unit: u32, id: SymbolId)->bool
{
    let symbol = ref program.symbols[id]
    let owner  = ref program.symbols[symbol.parent]
    let kind   = owner.kind
    if kind != .Struct and kind != .Enum and kind != .Implementation or program.units[unit].module != program.units[symbol.unit].module
    {
        return false
    }

    return owner.unit == unit or program.implementers.contains(cast(u64, symbol.parent) << 32 | unit)
}

// Returns whether the code of `body` can use what the struct `type` hides.
func reachesHidden(body: *Body, type: TypeId)->bool
{
    let owner = body.program.types.structOf(type).symbol
    return owner == 0 or body.receiver == type and not isOfOther(body, owner) or isInsideType(body, owner)
}

// ------------------------------------------------------------------------------------------------
// Private names

// Reports a name that only another source of the module can use, and returns whether there is one.
//
// `space` is the only place to look in, or zero for the code of `body`. What a source hides outside of any
// namespace is as if it did not exist.
func reportHidden(body: *Body, node: NodeId, name: NameId, space: SymbolId)->bool
{
    let program = body.program
    var hidden  = space != 0 ? findHidden(body, space, name) : 0_u32
    var around  = space != 0 ? 0_u32 : body.parent
    while hidden == 0 and around != 0
    {
        hidden = around != RootSymbol and not isModuleSpace(program, around) ? findHidden(body, around, name) : 0
        for i in program.usings.count where hidden == 0
        {
            let item = program.usings[i]
            hidden = item.place == around and isLentTo(program, item, body.unit) ? findHidden(body, item.from, name) : 0
        }

        around = around == RootSymbol ? 0 : program.symbols[around].parent
    }

    if hidden == 0
    {
        return false
    }

    let symbol = deref ref program.symbols[hidden]
    let text   = program.names.get(name)
    body.report(.SemaErrSymbolPrivate, node, {"sym", text}, {"value", Path.fileName(program.units[symbol.unit].source.path) orelse ""})
    program.reportToken(symbol.unit, .SemaNotePrivateSymbolDeclaredHere, symbol.token, {"sym", text})
    return true
}

// Returns the declaration of a scope that another source of the same module keeps for itself, or zero.
private func findHidden(body: *const Body, space: SymbolId, name: NameId)->SymbolId
{
    let program = body.program
    var symbol  = program.find(space, name)
    while symbol != 0
    {
        let item = ref program.symbols[symbol]
        if item.isPrivate and
           item.unit != body.unit and
           item.token != NoToken and
           not program.units[item.unit].isOwn and
           program.units[item.unit].module == program.units[body.unit].module
        {
            return symbol
        }

        symbol = item.next
    }

    return 0
}

// Returns whether the declaration of a struct has errors, which leaves its methods without a meaning.
func isBroken(program: *const Program, type: TypeId)->bool
{
    let layout = program.types.structOf(type)
    if layout.state == .Failed
    {
        return true
    }

    let last = Math.min(cast(u64, layout.firstField) + layout.fieldCount, program.types.fields.count)
    for i in layout.firstField until last where program.types.fields[i].type == Native.Invalid
    {
        return true
    }

    return false
}
