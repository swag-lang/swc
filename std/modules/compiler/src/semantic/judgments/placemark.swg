#global internal
#global namespace Semantic

using Core

// Tells the analysis of the views that the variable just declared has a place of its own.
func nameLocal(body: *Body)
{
    let local   = body.locals.backPtr()
    let value   = local.value
    let program = body.program
    local.uses = body.localUses
    if local.uses != 0 and value.kind == .Place
    {
        body.builder.marks.strict.add(StrictMark{.Level, value.first, 0, local.uses, cast(u32, value.bits)})
    }

    let isHeld = value.kind == .Place or value.kind == .Value and holdsAddress(program, value.type)
    if not isHeld or local.token == NoToken
    {
        return
    }

    // The variable that every `return` names is the result itself.
    if value.kind == .Place and (value.bits != 0 or value.first == body.resultAddress)
    {
        return
    }

    let position  = positionOfToken(program, local.source, local.token)
    let isDropped = value.kind == .Place and
                    lifetimeOf(program, value.type) & .Drop != .Zero and
                    not isCaughtError(program, value.type)
    let isBox = body.framed.contains(local.name) and holdsAddress(program, value.type)
    body.builder.markPlace(isBox ? .Frame : .Named, value.first, value.type, position, local.name, isDropped)
}

// Returns whether a type is `Swag.Error`: what runs at its end frees its text, and takes back no address.
private func isCaughtError(program: *Program, type: TypeId)->bool
{
    let id = librarySymbol(program, "Error")
    return id != 0 and program.symbols[id].type == type
}

// Tells the same for a parameter. The value of the caller serves when it is in memory.
func nameParam(body: *Body, local: *const Local, isCopied: bool)
    where ends body.builder.marks.places
    where ends body.builder.marks.strict
{
    if local.value.kind != .Place or local.token == NoToken
    {
        return
    }

    let program  = body.program
    let position = positionOfToken(program, local.source, local.token)
    let isBox    = body.framed.contains(local.name) and holdsAddress(program, local.value.type)
    let kind     = isBox ? PlaceMarkKind.Frame : isCopied ? PlaceMarkKind.Named : PlaceMarkKind.Parameter
    body.builder.markPlace(kind, local.value.first, local.value.type, position, local.name)
}

// Tells that the error at `state` lives as long as the handler that names it.
func nameState(body: *Body, state: IrValue, token: TokenId)
    where ends body.builder.marks.places
    where ends body.builder.marks.strict
{
    let position = positionOfToken(body.program, body.unit, token)
    let name     = body.program.nameOf(body.unit, token)
    body.builder.markPlace(.Caught, state, 0, position, name)
}

// Returns whether a value in registers is an address.
private func holdsAddress(program: *const Program, type: TypeId)->bool
{
    let kind = program.types.storageKind(type)
    return TypeTable.isPair(kind) or TypeTable.isAddress(kind)
}

// Tells the checkers of strict safety that the code has an operation that nothing proves. One of a macro is where the macro has it.
func markRaw(body: *Body, kind: RawKind, node: NodeId, value = NoValue)
{
    let program = body.program
    if not body.builder.isStrict or body.builder.isDead or not program.units[body.unit].isStrict
    {
        return
    }

    let place = program.placeOf(body.unit, node)
    body.builder.marks.raws.add({cast(u32, body.builder.target.code.count), body.unit, place.start, place.length, kind, value})
}

// Tells the same of an object taken for an allocator: strict code counts on an `IAllocator` to keep what it gives as long as somebody owns
// it, and one that gives back everything at once does not. In a macro of another source, the call is what to trust.
func markRawAllocator(body: *Body, target: TypeId, node: NodeId)
{
    let program = body.program
    if not body.builder.isStrict or body.builder.isDead
    {
        return
    }

    let allocator = findAllocator(program)
    if allocator == 0 or program.types.interfaceOf(target).type != program.types.interfaceOf(allocator).type
    {
        return
    }

    let own    = body.expansions.isEmpty() ? body.unit : body.expansions[0].unit
    var place  = node
    var number = body.unit != own ? program.expansion : 0_u32
    while number != 0
    {
        let call = ref program.expansionCalls[number - 1]
        if call.unit == own
        {
            place = call.node
        }

        number = call.outer
    }

    let known = program.placeOf(own, place)
    body.builder.marks.raws.add({cast(u32, body.builder.target.code.count), own, known.start, known.length, .Allocator, NoValue})
}

// Tells the same of a cast that makes an address the language cannot answer for. A block of several objects without a bound is not trusted:
// each access to it is an operation of its own.
func markRawCast(body: *Body, source, target: TypeId, isUnconst: bool, node: NodeId)
{
    if not body.builder.isStrict
    {
        return
    }

    if isUnconst
    {
        markRaw(body, .Const, node)
        return
    }

    let types  = ref body.program.types
    let from   = deref types.get(types.plainOf(source))
    let into   = deref types.get(types.plainOf(target))
    let isView = into.kind == .Slice or into.kind == .CString
    if (into.kind == .Function or into.kind == .Closure) and from.kind != into.kind and TypeTable.isAddress(from.kind)
    {
        // What is there runs with the arguments of this type.
        markRaw(body, .Code, node)
        return
    }

    if into.kind != .Pointer and not isView
    {
        return
    }

    if TypeTable.isInteger(types.storageKind(types.plainOf(source)))
    {
        markRaw(body, .Number, node)
        return
    }

    let isAddress = TypeTable.isPointer(from.kind)
    if isView and isAddress
    {
        markRaw(body, .Type, node)
        return
    }

    if not isAddress and from.kind != .Slice and from.kind != .Array and from.kind != .Function
    {
        return
    }

    // The bytes of a number can be read one by one, but not as something that has fewer values than a byte. An address without type tells
    // nothing.
    let goal = into.element
    let item = from.element
    if from.kind != .Function and
       (types.plainOf(goal) == Native.Void or
        types.plainOf(goal) == types.plainOf(item) or
        types.kindOf(item) == .Array and
        types.plainOf(goal) == types.plainOf(types.leafOf(item)) or
        pointsAlike(body.program, item, goal) or
        into.flags & .Const and
        types.sizeOf(goal) == 1 and
        TypeTable.isInteger(types.kindOf(goal)) and
        isNumber(body.program, item))
    {
        return
    }

    var offset = 0_u64
    if not findBase(body.program, item, goal, ref offset)
    {
        markRaw(body, .Type, node)
    }
}

// Returns whether the values of a type are numbers, which show nothing even when they are made from an address.
func isNumber(program: *const Program, type: TypeId)->bool
{
    let kind = program.types.storageKind(type)
    return kind >= .Bool and kind <= .FloatLiteral
}

// Returns whether any bytes are a value of a type: a number, or a structure or an array of numbers. A boolean, a rune and an enumeration have fewer
// values than their bytes, and a structure answers for the fields that only it can write.
func acceptsAnyBytes(types: *const TypeTable, type: TypeId)->bool
{
    let plain = types.plainOf(type)
    let kind  = types.kindOf(plain)
    if kind == .Array
    {
        return acceptsAnyBytes(types, types.get(plain).element)
    }

    if not TypeTable.hasFields(kind)
    {
        return TypeTable.isInteger(kind) or TypeTable.isFloat(kind)
    }

    let layout = types.structOf(plain)
    for ref field in types.fieldsOf(layout)
    {
        if field.isPrivate or field.isReadOnly or not acceptsAnyBytes(types, field.type)
        {
            return false
        }
    }

    return true
}

// Returns whether a type is an address without a type, of which only trusted code makes something again.
func isBareAddress(types: *const TypeTable, type: TypeId)->bool
{
    let record = types.get(types.plainOf(type))
    return TypeTable.isPointer(record.kind) and types.plainOf(record.element) == Native.Void
}

// Returns whether nothing tells how much is at an address of this type.
func isOpenAddress(types: *const TypeTable, type: TypeId)->bool => types.storageKind(type) == .BlockPointer or isBareAddress(types, type)

const TrustedBlockExtent = "the block length this function assumes"

// A trusted implementation may use the extent of a block pointer given by its caller.
func needsBlockTrust(program: *const Program, info: *const FunctionInfo)->bool
{
    if isTrustedWhole(info) and program.units[info.unit].isStrict
    {
        for param in program.paramsOf(info) where program.types.storageKind(param.type) == .BlockPointer
        {
            return true
        }
    }

    return false
}

// Marks a call or function address whose use needs trust.
func markDanger(body: *Body, function: u32, node: NodeId, takesAddress = false)
{
    let program = body.program
    let info    = program.function(function)
    if program.rareOf(ref info.attributes).danger != 0
    {
        markRaw(body, .Danger, node, function)
    }
    else if body.builder.isStrict and needsBlockTrust(program, info) and (takesAddress or not countsBytes(program, info))
    {
        markRaw(body, .BlockExtent, node)
    }
}

// Returns whether the code of a function is in a library that no source describes. The sources of a library that the compiler made describe it.
func isForeignCode(program: *const Program, info: *const FunctionInfo)->bool
{
    if info.kind == .Foreign
    {
        return true
    }

    let module = program.units[info.unit].module
    return info.kind == .Normal and
           program.rareOf(ref info.attributes).foreign != 0 and
           (module == NoModule or not program.modules[module].isLibrary)
}

// Tells that a call wrote its result in `place`: a structure ends with the statement that built it, and an
// array stays as long as the variables of the block.
func nameResult(body: *Body, place: Operand)
    where ends body.builder.marks.places
    where ends body.builder.marks.strict
{
    if place.kind != .Place or place.first == body.resultAddress or not body.isAggregate(place.type)
    {
        return
    }

    let kind     = body.kindOf(place.type)
    let isStruct = TypeTable.hasFields(kind)
    body.builder.markPlace(isStruct ? .Temporary : .Frame, place.first, place.type, body.builder.position)
}

// Tells that a value without name stays as long as the variables of the block, unless something runs at its end.
func keepInFrame(body: *Body, place: Operand)
{
    let isAlone = place.kind == .Place and place.flags & .Temporary != .Zero and place.first != body.resultAddress
    if isAlone and lifetimeOf(body.program, place.type) & .Drop == .Zero and place.local == 0
    {
        body.builder.markPlace(.Frame, place.first, place.type, body.builder.position)
    }
}

// Tells the analyses which field of a value the code names.
//
// What the field points to ends with the value around it when it is the buffer of a type that releases it, or when the program
// says so with `Swag.Owns`.
func nameField(body: *Body, subject: Operand, field: *const Field)
{
    if body.builder.isStrict and subject.kind == .Place
    {
        body.builder.markField({
            at: cast(u32, body.builder.target.code.count),
            address: subject.first,
            offset: subject.bits + field.offset,
            place: field.offset,
            owner: subject.type,
            type: field.type,
            name: field.name,
            uses: field.uses,
            position: body.builder.position})
    }

    let program = body.program
    let kind    = program.types.kindOf(field.type)
    let owner   = program.types.kindOf(subject.type)
    if subject.kind != .Place or owner != .Struct or kind != .BlockPointer and (kind != .Pointer or field.uses == 0)
    {
        return
    }

    if isOwnedTarget(program, subject.type, field)
    {
        body.builder.markOwned(subject.first, subject.bits + field.offset)
    }
}

// Returns whether what a pointer field shows ends with the value of the type around it.
func isOwnedTarget(program: *Program, owner: TypeId, field: *const Field)->bool
{
    switch program.types.kindOf(field.type)
    {
    case .BlockPointer: return lifetimeOf(program, owner) & .Drop != .Zero
    case .Pointer:      return hasOwner(program, field)
    default:            return false
    }
}

func hasOwner(program: *const Program, field: *const Field)->bool => findUse(program, field.uses, "Owns") != null
