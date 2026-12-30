#global internal
#global namespace Semantic

using Core

// Writes the default values of types in the module data.

// Size of the structs whose default value waits until something needs it.
//
// Each struct around a large one would have another copy of its default value.
const LateDefaultSize = 4096_u64

// Writes the default value of a struct in the module data, unless it is made of zeros.
func buildDefault(body: *Body, index: u32)
{
    let program = body.program
    let layout  = deref ref program.types.structs[index]
    let last    = layout.firstField + layout.fieldCount
    var isZero  = not layout.isDynamic
    for i in layout.firstField until last
    {
        let field = deref ref program.types.fields[i]
        isZero = isZero and field.init == 0 and not holdsDefaults(body, field.type)
    }

    if isZero
    {
        return
    }

    let record = deref program.types.get(layout.type)
    if record.size >= LateDefaultSize and not layout.isDynamic and not (record.flags & .Union)
    {
        buildParts(body, index)
        return
    }

    let offset = program.addData(record.size, record.align)
    program.types.structs[index].defaultValue = offset < NoValue ? cast(u32, offset) : NoValue
    for i in layout.firstField until last
    {
        let field = deref ref program.types.fields[i]
        if field.type == Native.Invalid
        {
            continue
        }

        if field.init == 0
        {
            writeDefault(body, field.type, offset + field.offset, NoToken)
            continue
        }

        let value = initialOf(body, ref field)
        if value.isError()
        {
            continue
        }

        if record.flags & .Union and not program.replaceAddresses(offset + field.offset, body.sizeOf(field.type), holdsAddress(program, value))
        {
            discard body.unsupported(field.init, "a constant that replaces a part of an address by another address")
            continue
        }

        body.storeData(offset + field.offset, value)
    }

    if layout.isDynamic
    {
        writeIdentities(program, offset, layout.type)
    }
}

// Returns the constant that a field is given.
private func initialOf(body: *Body, field: *const Field)->Operand
{
    body.locate(field.init)
    let result = requireKnown(body, evaluateInitial(body, field.init, field.type, field.name), field.init)
    body.locate(field.init)
    return result
}

// Writes the values that the fields of a struct are given in the module data, for [[defaultOf]] to put together.
private func buildParts(body: *Body, index: u32)
{
    let program = body.program
    let layout  = deref ref program.types.structs[index]
    var isZero  = true
    var size    = 0_u64
    for i in layout.firstField until layout.firstField + layout.fieldCount
    {
        let field = deref ref program.types.fields[i]
        if field.type == Native.Invalid
        {
            continue
        }

        let record = deref program.types.get(field.type)
        if field.init == 0
        {
            if holdsDefaults(body, field.type)
            {
                isZero = false
                size   += defaultCost(program, field.type)
            }

            continue
        }

        let value = initialOf(body, ref field)
        if value.isError()
        {
            continue
        }

        let offset = program.addData(record.size, record.align)
        body.storeData(offset, value)
        if not program.isZeroData(offset, record.size)
        {
            isZero = false
            size   += record.size + StoreCost
            program.types.fields[i].start = cast(u32, offset)
        }
    }

    program.types.structs[index].waits    = not isZero
    program.types.structs[index].partSize = cast(u32, Math.min(size, cast(u64, NoValue)))
}

// Returns the default value of a type as a constant.
func defaultOf(body: *Body, type: TypeId, token: TokenId)->Operand
{
    completeType(body.program, type)
    if not requireDefault(body, type, token)
    {
        return Operand.error()
    }

    let record = deref body.typeOf(type)
    let offset = body.program.addData(record.size, record.align)
    writeDefault(body, type, offset, NoToken)
    return body.loadData(type, offset)
}

// Returns where the module data holds the default value of a struct, or `NoValue` when it is all zeros.
//
// Nothing declares an unnamed struct, so its default value is made when one is first needed. That of a large struct
// waits too.
func defaultOf(body: *Body, type: TypeId)->u32
{
    let program = body.program
    let layout  = deref program.types.structOf(type)
    if layout.defaultValue != NoValue or not layout.waits and program.types.kindOf(type) != .Record
    {
        return layout.defaultValue
    }

    var isZero = not layout.waits
    for i in layout.fieldCount where isZero
    {
        let field = ref program.types.fields[layout.firstField + i]
        isZero = isZero and field.start == NoValue and not holdsDefaults(body, field.type)
    }

    if isZero
    {
        return NoValue
    }

    let record = deref program.types.get(type)
    let offset = program.addData(record.size, record.align)
    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        if field.start != NoValue
        {
            program.copyData(offset + field.offset, field.start, program.types.sizeOf(field.type))
            continue
        }

        writeDefault(body, field.type, offset + field.offset, NoToken)
    }

    let result = offset < NoValue ? cast(u32, offset) : NoValue
    program.types.structs[program.types.structIndex(type)].defaultValue = result
    return result
}

// Returns the default value of an enumeration that has no member worth zero, which is its first one, or `Nothing` when zero is its
// default. Such an enumeration holds only the values of its members, so zero is not one. Flags and open enumerations can hold other
// values, and zero is one of theirs.
func firstDefault(body: *Body, type: TypeId)->Operand
{
    let program = body.program
    if body.typeOf(type).kind != .Enum
    {
        return Operand.nothing()
    }

    completeType(program, type)
    let layout = program.types.enumOf(type)
    if layout.isFlags or layout.isOpen or layout.memberCount == 0
    {
        return Operand.nothing()
    }

    let isAggregate = body.isAggregate(type)
    let size        = program.types.sizeOf(type)
    for i in layout.firstMember until layout.firstMember + layout.memberCount
    {
        // A text in the data has an address, also when it is empty. An aggregate is read byte by byte.
        let member = ref program.types.members[i]
        if member.isData ? isAggregate and program.isZeroData(member.bits, size) : member.bits == 0
        {
            return Operand.nothing()
        }
    }

    return memberValue(type, ref program.types.members[layout.firstMember])
}

// Writes the default value of a type in zeroed module data.
//
// `token` is the declaration to report when the type has none, or `NoToken` to accept zeros.
func writeDefault(body: *Body, type: TypeId, offset: u64, token: TokenId)
{
    let program = body.program
    let record  = deref program.types.get(type)
    if token != NoToken and not requireDefault(body, type, token)
    {
        return
    }

    let first = firstDefault(body, type)
    if first.kind != .Nothing
    {
        body.storeData(offset, first)
        return
    }

    if record.kind == .Struct or record.kind == .Record
    {
        let source = defaultOf(body, type)
        if source != NoValue
        {
            program.copyData(offset, source, record.size)
        }

        return
    }

    if record.kind == .Array
    {
        let kind = program.types.kindOf(record.element)
        if kind == .Struct or kind == .Record or kind == .Array or holdsDefaults(body, record.element)
        {
            let size = program.types.sizeOf(record.element)
            for i in record.count
            {
                writeDefault(body, record.element, offset + i * size, NoToken)
            }
        }
    }
}

// Reports a variable that needs an initial value because zero is not valid for its type.
func requireDefault(body: *Body, type: TypeId, token: TokenId)->bool
{
    if not needsValue(body, type)
    {
        return true
    }

    body.program.reportToken(body.unit, .SemaErrTypeRequiresInit, token, {"type", body.program.typeName(type)})
    noteRequired(body, type)
    return false
}
