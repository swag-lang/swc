#global internal
#global namespace Semantic

using Core

// Remembers which described types can hold a value of a given type.
//
// The function that looks for a type in a dynamic value is written again each time that an evaluation needs it and
// that types were described since. Few of these can hold the type, and the answer never changes once their fields are
// known.
struct ViewCandidates
{
    settled: Array!{u32}     // Places of those that can, in [[TypeInfoTable.order]] before `count`
    count:   u64             // Number of described types that were judged
    seen:    u64             // Number of described types at the last request
}

// Returns the places in [[TypeInfoTable.order]] of the types to look at for a value of type `goal`, in ascending order.
//
// A type that comes for the first time is always among them.
func viewCandidates(program: *Program, function: u32, goal: TypeId)->Array!{u32}
{
    if not program.viewed.contains(function)
    {
        program.viewed.add(function, {})
    }

    let order = ref program.infos.order
    let known = ref program.viewed.find(function).value
    while known.count < known.seen and isSettled(program, cast #wrap (u32, order[known.count]))
    {
        if canHold(program, cast #wrap (u32, order[known.count]), goal)
        {
            known.settled.add(cast(u32, known.count))
        }

        known.count += 1
    }

    known.seen = order.count
    var result = known.settled
    for i in known.count until order.count
    {
        result.add(cast(u32, i))
    }

    return result
}

// Returns whether the fields of a type, or of what it points at, no longer change.
private func isSettled(program: *const Program, type: TypeId)->bool
{
    let types  = ref program.types
    let record = types.get(type)
    let inner  = record.kind == .Pointer and record.element != Native.Invalid ? types.get(record.element) : record
    if inner.kind != .Struct
    {
        return true
    }

    let state = types.structs[inner.index].state
    return state == .Done or state == .Failed
}

// Returns whether a type can hold a value of type `goal`, itself or in what it points at.
private func canHold(program: *Program, type, goal: TypeId)->bool
{
    func isInside(program: *Program, type, goal: TypeId)->bool
    {
        var offset = 0_u64
        let types  = ref program.types
        return types.withoutFlags(type, .Maybe) == types.withoutFlags(goal, .Maybe) or findBase(program, type, goal, ref offset)
    }

    let record = deref program.types.get(type)
    return record.kind == .Interface or
           isInside(program, type, goal) or
           record.kind == .Pointer and
           record.element != Native.Invalid and
           isInside(program, record.element, goal)
}
