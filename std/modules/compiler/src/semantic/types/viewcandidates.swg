#global internal
#global namespace Semantic

using Core

// Finds the described types that can hold a value of a given type.
//
// The function that looks for a type in a dynamic value is written again each time that an evaluation needs it and
// that types were described since. Few of these can hold the type, and what a type can hold never changes once its fields
// are known: each one is only read once, whatever the number of these functions.
struct ViewCandidates
{
    private
    {
        links:   Array!{HolderLink}
        last:    HashTable!{TypeId, u32}     // Last link of each type that another one can hold plus one
        aliases: Array!{u32}     // Places of the strict aliases of interfaces, which any value can be
        waiting: Array!{u32}     // Places of the types that are not settled yet
        seen:    u64             // Number of described types that were looked at
    }
}

// Tells that a described type can hold a value of another one.
private struct HolderLink
{
    place:    u32     // Of the type that holds it, in [[TypeInfoTable.order]]
    previous: u32     // Link of the same type before this one plus one, or zero
}

impl ViewCandidates
{
    // Returns the places in [[TypeInfoTable.order]] of the types to look at for a value of type `goal`. One of them can be
    // there twice.
    //
    // A type whose fields are not known yet is always among them.
    mtd placesOf(program: *Program, goal: TypeId)->Array!{u32}
    {
        .readTypes(program)
        var result: Array!{u32} = .aliases
        result.add(.waiting.toSlice())
        let known = .last.tryFind(program.types.withoutFlags(goal, .Maybe))
        var at    = known ? known.value : 0_u32
        while at != 0
        {
            let link = .links[at - 1]
            result.add(link.place)
            at = link.previous
        }

        return result
    }

    // Reads the types that are settled since the last time.
    private mtd readTypes(program: *Program)
    {
        let order = ref program.infos.order
        var count = 0_u64
        for i in .waiting.count
        {
            let place = .waiting[i]
            if not .read(program, place)
            {
                .waiting[count] = place
                count += 1
            }
        }

        .waiting.truncate(count)
        while .seen < order.count
        {
            let place = cast(u32, .seen)
            if not .read(program, place)
            {
                .waiting.add(place)
            }

            .seen += 1
        }
    }

    // Notes what a type can hold, or returns false when this is not known yet.
    private mtd read(program: *Program, place: u32)->bool
    {
        let types  = ref program.types
        let type   = cast #wrap (u32, program.infos.order[place])
        let record = deref types.get(type)
        if record.kind == .Interface
        {
            if record.strict != 0
            {
                .aliases.add(place)
            }

            return true
        }

        let isPointer = record.kind == .Pointer and record.element != Native.Invalid
        if not isSettled(types, type) or isPointer and not isSettled(types, record.element)
        {
            return false
        }

        .addHeld(types, place, type)
        if isPointer
        {
            .addHeld(types, place, record.element)
        }

        return true
    }

    // Notes that a type can hold `held`, and all that this one lends with `using`.
    private mtd addHeld(types: *TypeTable, place: u32, held: TypeId, depth = 0)
    {
        let entry = .last.findOrAdd(types.withoutFlags(held, .Maybe))
        .links.add({place, entry.value})
        entry.value = cast(u32, .links.count)
        if types.kindOf(held) != .Struct or depth > MaxBaseDepth
        {
            return
        }

        let layout = types.structOf(held)
        if not layout.isLending
        {
            return
        }

        for ref field in types.fields.toSlice()[layout.firstField until layout.firstField + layout.fieldCount] where field.isUsing
        {
            .addHeld(types, place, field.type, depth + 1)
        }
    }
}

// Returns whether what a type is made of no longer changes.
private func isSettled(types: *const TypeTable, type: TypeId)->bool
{
    let record = types.get(type)
    let state  = record.kind == .Struct
                 ? types.structs[record.index].state
                 : record.kind == .Enum
                 ? types.enums[record.index].state
                 : ResolveState.Done
    return state == .Done or state == .Failed
}
