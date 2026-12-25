#global internal
#global namespace Semantic

using Core

// A module does not show the fields of its opaque types to the others. When the default value of such a type holds an
// address, only the code of the module gives it: another module gets the value in a local variable, but can keep it neither
// in a constant nor in the first value of a global. The texts and the null pointers are plain values, that any module copies.

// Refuses consecutive values of type `type` of the module data where the default value of an opaque type of another module
// left an address, and returns whether there is none.
func requireKnownDefaults(body: *Body, type: TypeId, offset, size: u64, node: NodeId)->bool
{
    let program = body.program
    let end     = offset + size
    var place   = program.nextAddress(offset, end)
    while place < end
    {
        let width = body.sizeOf(type)
        let owner = opaqueOwner(program, program.units[body.unit].module, type, offset + (place - offset) / width * width, place)
        if owner != Native.Invalid
        {
            body.report(.SemaErrExprNotConst,
                        node,
                        {"because", Format.toString("the default value of the opaque type '%' holds an address that only its module gives", program.typeName(owner))})
            return false
        }

        place = program.nextAddress(place + 1, end)
    }

    return true
}

// Returns the opaque type of a module other than `module` whose default value gave the address at `place`, or `Invalid`.
//
// The value of type `type` that holds this address starts at `start`.
private func opaqueOwner(program: *const Program, module: u32, type: TypeId, start, place: u64)->TypeId
{
    let types  = ref program.types
    let record = deref types.get(type)
    switch types.storageKind(type)
    {
    case .Array:
        let width = types.sizeOf(record.element)
        return opaqueOwner(program, module, record.element, start + (place - start) / width * width, place)

    case .Struct, .Record:
        let layout = deref types.structOf(type)
        if isOpaqueFor(program, module, layout) and
           isDefaultAddress(program, layout, start, place) and
           not isText(types, type, place - start)
        {
            return type
        }

        for i in layout.fieldCount
        {
            let field = deref ref types.fields[layout.firstField + i]
            let first = start + field.offset
            let owner = place >= first and place < first + types.sizeOf(field.type) ? opaqueOwner(program, module, field.type, first, place) : Native.Invalid
            if owner != Native.Invalid
            {
                return owner
            }
        }

        return Native.Invalid

    default:
        return Native.Invalid
    }
}

// Returns whether a struct hides its fields from a module. The others need the fields of a generic one to make its instances.
private func isOpaqueFor(program: *const Program, module: u32, layout: StructLayout)->bool
{
    if layout.symbol == 0
    {
        return false
    }

    let symbol = ref program.symbols[layout.symbol]
    return symbol.attributes.flags & .Opaque != .Zero and
           symbol.index == 0 and
           program.units[symbol.unit].module != module
}

// Returns whether the address at `place`, in a value that starts at `start`, is the one of the default value of its type.
private func isDefaultAddress(program: *const Program, layout: StructLayout, start, place: u64)->bool
{
    if layout.defaultValue == NoValue
    {
        return false
    }

    let known = program.relocationAt(layout.defaultValue + (place - start))
    let found = program.relocationAt(place)
    return known != null and
           found != null and
           known.isFunction == found.isFunction and
           known.target == found.target
}

// Returns whether the bytes at `offset` of a type are always the start of a text. Nothing tells which field a union holds.
private func isText(types: *const TypeTable, type: TypeId, offset: u64)->bool
{
    let record = deref types.get(type)
    switch types.storageKind(type)
    {
    case .String:
        return offset == 0

    case .Array:
        return isText(types, record.element, offset % types.sizeOf(record.element))

    case .Struct, .Record:
        let layout = deref types.structOf(type)
        for i in layout.fieldCount where record.flags & .Union == .Zero
        {
            let field = deref ref types.fields[layout.firstField + i]
            if offset >= field.offset and offset < field.offset + types.sizeOf(field.type)
            {
                return isText(types, field.type, offset - field.offset)
            }
        }

        return false

    default:
        return false
    }
}
