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
