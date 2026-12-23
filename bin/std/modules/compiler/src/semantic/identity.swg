#global internal
#global namespace Semantic

using Core

// The values of a struct with `#[Swag.DynCast]` hold the address of a record that tells the type of the whole
// they are in, and where. It is in a part that a struct lends with `using`, which belongs to this whole. Any
// other field, and each element of an array, is a whole of its own.
//
// Making a value writes these words. Replacing the value of a place keeps them: the place does not move from
// one whole to another.

// Bytes of one record
private const RecordSize = cast(u64, #sizeof(Swag.DynamicStructInfo))

// Returns whether the values of a type hold such a word, wherever it is.
func holdsIdentity(types: *const TypeTable, type: TypeId)->bool
{
    var leaf = type
    while types.kindOf(leaf) == .Array
    {
        leaf = types.get(leaf).element
    }

    let kind = types.kindOf(leaf)
    return (kind == .Struct or kind == .Record) and types.structOf(leaf).holdsIdentity
}

// Adds the places of the words that belong to a struct itself, in the order of its fields.
func addIdentities(types: *const TypeTable, type: TypeId, base: u64, result: *Array!{u64})
{
    let layout = types.structOf(type)
    if not layout.isDynamic
    {
        return
    }

    if layout.ownsIdentity
    {
        result.add(base + layout.identity)
        return
    }

    for i in layout.fieldCount
    {
        let field = ref types.fields[layout.firstField + i]
        if field.isUsing and types.kindOf(field.type) == .Struct
        {
            addIdentities(types, field.type, base + field.offset, result)
        }
    }
}

// Returns the place in the module data of the records of a struct, one for each of its words.
func identityRecords(program: *Program, type: TypeId, places: [..] const u64)->u64
{
    let known = program.identities.tryFind(type)
    if known != null
    {
        return known.value
    }

    discard loadReflection(program)
    let result = program.addData(places.count * RecordSize, 8)
    program.identities.add(type, result)
    for place, i in places
    {
        let record = result + i * RecordSize
        program.relocate(record + #offsetof(Swag.DynamicStructInfo.type), describe(program, type))
        program.writeData(record + #offsetof(Swag.DynamicStructInfo.offset), 8, place)
    }

    return result
}

// Writes in the module data the words of a value of a struct, but not those of its other fields.
func writeIdentities(program: *Program, offset: u64, type: TypeId)
{
    var places: Array!{u64}
    addIdentities(ref program.types, type, 0, ref places)
    if places.isEmpty()
    {
        return
    }

    let records = identityRecords(program, type, places.toSlice())
    for place, i in places
    {
        program.relocate(offset + place, records + i * RecordSize)
    }
}

// Writes the words of a value of a struct, but not those of its other fields.
func stampWhole(body: *Body, target: Operand)
{
    let program = body.program
    let kind    = body.kindOf(target.type)
    if kind != .Struct and kind != .Record
    {
        return
    }

    var places: Array!{u64}
    addIdentities(ref program.types, target.type, 0, ref places)
    if places.isEmpty()
    {
        return
    }

    let records = identityRecords(program, target.type, places.toSlice())
    for place, i in places
    {
        body.builder.store(.I64, target.first, target.bits + place, body.builder.compute(.GlobalAddress, .I64, imm: records + i * RecordSize))
    }
}

// Writes every word of a value that was copied from another place.
private func stamp(body: *Body, target: Operand, isPart: bool)
{
    let types  = ref body.program.types
    let record = deref types.get(target.type)
    if not holdsIdentity(types, target.type)
    {
        return
    }

    if record.kind == .Array
    {
        let builder = ref body.builder
        let size    = types.sizeOf(record.element)
        if record.count == 0
        {
            return
        }

        let address = builder.newValue(.I64)
        let start   = body.addressOf(target)
        let last    = builder.addressAt(start, record.count * size)
        let next    = builder.addBlock()
        let after   = builder.addBlock()
        builder.copyTo(address, start)
        builder.jump(next)
        builder.begin(next)
        stamp(body, Operand.place(record.element, address), false)
        builder.copyTo(address, builder.addressAt(address, size))
        builder.branch(builder.compare(.Ne, .I64, address, last), next, after)
        builder.begin(after)
        return
    }

    if not isPart
    {
        stampWhole(body, target)
    }

    let layout = deref types.structOf(target.type)
    for i in layout.fieldCount
    {
        let field  = deref ref types.fields[layout.firstField + i]
        let isLent = field.isUsing and types.kindOf(field.type) == .Struct
        stamp(body, Operand.place(field.type, target.first, target.bits + field.offset), isLent)
    }
}

// Copies a value that holds such words. A place flagged as `Kept` keeps those that it has.
func storeWithIdentity(body: *Body, target, value: Operand)
{
    let builder = ref body.builder
    let types   = ref body.program.types
    let source  = body.placeOf(value)
    let kind    = types.kindOf(target.type)
    var places: Array!{u64}
    var words:  Array!{IrValue}
    if target.flags & .Kept and (kind == .Struct or kind == .Record)
    {
        addIdentities(types, target.type, 0, ref places)
        for place in places
        {
            words.add(builder.load(.I64, target.first, target.bits + place))
        }
    }

    builder.copyMemory(target.first, target.bits, source.first, source.bits, body.sizeOf(target.type))
    if value.kind != .Data
    {
        stamp(body, target, not places.isEmpty())
    }

    for place, i in places
    {
        builder.store(.I64, target.first, target.bits + place, words[i])
    }
}

// Returns a place whose value is replaced, flagged when it can be a part of something else: a variable is a whole.
func keepIdentity(body: *Body, target: Operand)->Operand
{
    var result = target
    if target.local != 0
    {
        let known = ref body.locals[target.local - 1].value
        if known.kind == .Place and
           known.type == target.type and
           known.first == target.first and
           known.bits == target.bits
        {
            return result
        }
    }

    result.flags |= holdsIdentity(ref body.program.types, target.type) ? .Kept : .Zero
    return result
}

// Reports the first field that holds such a word and shares its bytes with another one. Returns false after an error.
func checkIdentities(program: *Program, unit, index: u32)->bool
{
    let types  = ref program.types
    let layout = deref ref types.structs[index]
    let last   = layout.firstField + layout.fieldCount
    for i in layout.firstField until last
    {
        let field = deref ref types.fields[i]
        if field.type == Native.Invalid or not holdsIdentity(types, field.type)
        {
            continue
        }

        let end = field.offset + types.sizeOf(field.type)
        for j in layout.firstField until last where j != i and types.fields[j].type != Native.Invalid
        {
            let other = deref ref types.fields[j]
            if field.offset < other.offset + types.sizeOf(other.type) and other.offset < end
            {
                program.reportToken(unit, .SemaErrDynamicLayout, field.token)
                return false
            }
        }
    }

    if layout.isDynamic and (layout.identity & 7 or types.get(layout.type).align < 8)
    {
        // Every address of the module data is aligned.
        program.reportToken(unit, .SemaErrNotSupported, program.symbols[layout.symbol].token, {"what", "'Swag.DynCast' in a packed struct"})
        return false
    }

    return true
}

// Returns the address of the value of type `goal` around the part of type `source` at `value`, or null. The
// whole can hold several parts of this type.
func ownerOf(body: *Body, value: Operand, goal: TypeId, node: NodeId)->IrValue
{
    let program = body.program
    let source  = body.typeOf(value.type).element
    let info    = infoPointer(program)
    discard loadReflection(program)
    var places: Array!{u64}
    addIdentities(ref program.types, source, 0, ref places)
    let result = callLibrary(body,
                             "ownerOf",
                             [
                                 value,
                                 Operand.constant(Native.U64, places[0]),
                                 Operand.data(info, describe(program, source)),
                                 Operand.data(info, describe(program, goal))],
                             node)
    return body.scalar(result)
}
