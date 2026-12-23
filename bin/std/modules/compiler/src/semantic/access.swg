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
// to the source it is written in, wherever it is expanded.
func isInsideType(body: *Body, owner: SymbolId)->bool
{
    let program = body.program
    return program.symbols[owner].unit == body.unit or
           program.implementers.contains(cast(u64, owner) << 32 | body.unit)
}

// Returns whether the code of `body` can use what the struct `type` hides.
func reachesHidden(body: *Body, type: TypeId)->bool
{
    let owner = body.program.types.structOf(type).symbol
    return body.receiver == type or owner == 0 or isInsideType(body, owner)
}
