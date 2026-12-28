#global internal
#global namespace Semantic

using Core

// Which places can have changed.
//
// A proof lasts until the path is assigned again or its address is taken where the proof was made:
// a call ends none. A field can have two names, its own and the one that goes through the `using` field it
// comes from: places are compared once every name is written.

// Longest way through `using` fields, which can come back to where they start.
private const UsingLimit = 8_u32

// Returns the struct whose fields a value of type `type` gives, itself or behind pointers, or `Invalid`.
private func holderOf(program: *const Program, type: TypeId)->TypeId
{
    var result = type
    for _ in UsingLimit
    {
        let record = program.types.get(result)
        switch record.kind
        {
        case .Struct, .Record:        return result
        case .Pointer, .BlockPointer: result = record.element
        default: return Native.Invalid
        }
    }

    return Native.Invalid
}

// Adds a field of `holder` to a place, after the `using` fields that lead to it. Returns its type, or
// `Invalid` when there is none.
private func addField(program: *const Program, holder: TypeId, name: NameId, place: *WrittenPlace, depth = 0_u32)->TypeId
{
    if holder == Native.Invalid or depth > UsingLimit
    {
        return Native.Invalid
    }

    let layout = deref program.types.structOf(holder)
    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        if field.name == name
        {
            place.names.add(name)
            place.holders.add(holder)
            return field.type
        }
    }

    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        let inner = field.isUsing ? holderOf(program, field.type) : Native.Invalid
        if inner == Native.Invalid
        {
            continue
        }

        place.names.add(field.name)
        place.holders.add(holder)
        let result = addField(program, inner, name, place, depth + 1)
        if result != Native.Invalid
        {
            return result
        }

        place.names.removeBack()
        place.holders.removeBack()
    }

    return Native.Invalid
}

// Adds the fields that names read one after the other from a value of type `type`. Returns the type of the
// last one, or `Invalid`.
func addFields(program: *const Program, type: TypeId, names: [..] const NameId, place: *WrittenPlace)->TypeId
    where ends place.holders
    where ends place.names
{
    var item = type
    for name in names
    {
        let holder = holderOf(program, item)
        item = addField(program, holder, name, place)
        if item == Native.Invalid
        {
            place.names.add(name)
            place.holders.add(holder)
        }
    }

    return item
}

// Forgets what was proven about the fields reached from a path under another name, and about the place itself
// with `isWhole`.
func forgetAliases(body: *Body, path: u32, isWhole: bool)
{
    if path == 0 or body.checked.isEmpty()
    {
        return
    }

    let root = rootOf(body, path)
    var place: WrittenPlace
    for var known = body.checked.after(0); known != 0; known = body.checked.after(known)
    {
        if isValueMark(body.paths[known - 1].name) or rootOf(body, known) != root
        {
            continue
        }

        if place.names.isEmpty()
        {
            place = placeOf(body, path)
        }

        let other = placeOf(body, known)
        let count = place.names.count
        if other.names.count < count or other.names.count == count and not isWhole
        {
            continue
        }

        if other.names.toSlice()[0 until count] == place.names.toSlice()
        {
            body.checked.remove(known)
        }
    }
}

// Returns whether a parameter of type `type` lets a function change what its argument points to.
func writesTarget(program: *const Program, type: TypeId)->bool
{
    let record = program.types.get(type)
    return (record.kind == .Pointer or record.kind == .BlockPointer) and not (record.flags & .Const)
}

// Forgets what was proven about the variables that a closure holds the address of, which any closure that is
// called can change.
func forgetShared(body: *Body)
{
    for var path = body.checked.after(0); path != 0; path = body.checked.after(path)
    {
        if not isValueMark(body.paths[path - 1].name) and body.locals[rootOf(body, path) - 1].isShared
        {
            body.checked.remove(path)
        }
    }
}
