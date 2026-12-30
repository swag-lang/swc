#global internal
#global namespace Semantic

using Core

// Tells what runs when a value of a type ends, which no line of the source shows.
struct TypeEnd
{
    types: Array!{TypeId}     // Types with a function `opDrop` whose values can end, each one once
    never: Effects            // What none of these functions does, as their signatures say
}

impl TypeEnd
{
    // Returns whether a value of `type` can end.
    mtd const contains(type: TypeId)->bool => Slice.contains(.types.toSlice(), type)
}

// Returns what the end of a value of a type does.
//
// This comes from its own `opDrop`, from its fields and from what they own: the elements of a collection, what a field
// marked with `Swag.Owns` shows, and the types that `drops` names in a signature.
//
// An owner can hold an object that only starts with the type that it knows, as `Core.Own` does. The rest of this object is not
// in the result.
func endOf(program: *Program, type: TypeId)->TypeEnd
    where ends program.names
{
    var result = TypeEnd{never: cast(Effects, Swag.U32.Max)}
    var seen:    HashSet!{u32}
    var waiting: Array!{TypeId}
    waiting.add(type)
    while not waiting.isEmpty()
    {
        let item = waiting.popBack()
        let kind = program.types.kindOf(item)
        if kind == .Array
        {
            waiting.add(program.types.get(item).element)
            continue
        }

        if kind != .Struct and kind != .Record or not (lifetimeOf(program, item) & .Drop) or seen.contains(item)
        {
            continue
        }

        discard seen.add(item)

        let layout = deref program.types.structOf(item)
        for i in layout.fieldCount
        {
            let field = deref ref program.types.fields[layout.firstField + i]
            waiting.add(isOwnedTarget(program, item, ref field) ? program.types.get(field.type).element : field.type)
        }

        let symbol = kind == .Struct ? hookOf(program, item, .Drop) : 0_u32
        if symbol == 0
        {
            continue
        }

        let index = program.symbols[symbol].index
        resolveSignature(program, index)
        let info = deref program.function(index)
        result.types.add(item)
        result.never &= info.never
        for i in info.firstClause until info.firstClause + info.clauseCount where program.clauses[i].kind == .Drops
        {
            waiting.add(program.clausePlaces[program.clauses[i].firstPlace].type)
        }
    }

    return result
}

// Returns whether the clauses of a function say that it ends a value of a type.
func dropsType(program: *const Program, function: u32, type: TypeId)->bool
{
    let info = ref program.functions[function]
    for i in info.firstClause until info.firstClause + info.clauseCount where program.clauses[i].kind == .Drops
    {
        if program.types.plainOf(program.clausePlaces[program.clauses[i].firstPlace].type) == type
        {
            return true
        }
    }

    return false
}
