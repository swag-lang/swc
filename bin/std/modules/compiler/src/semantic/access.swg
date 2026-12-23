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
    return program.symbols[owner].unit == body.unit or
           not isOfOther(body, owner) and
           program.implementers.contains(cast(u64, owner) << 32 | body.unit)
}

// Returns whether a source can use a private declaration of another one, which is a member of a type that both of
// them implement or declare.
func sharesHidden(program: *const Program, unit: u32, id: SymbolId)->bool
{
    let symbol = ref program.symbols[id]
    let owner  = ref program.symbols[symbol.parent]
    let kind   = owner.kind
    if kind != .Struct and kind != .Enum and kind != .Implementation or
       program.units[unit].module != program.units[symbol.unit].module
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
