#global internal
#global namespace Semantic

using Core, Swag

// Finds what a dot gives after a value, a type or a namespace.

// Evaluates what is on the left of the dot. The name of several namespaces stands for the one with the member.
func evaluateOwner(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    let tree    = body.tree()
    let subject = tree.child(node, Slot.MemberAccessExpr.Left)
    let name    = tree.child(node, Slot.MemberAccessExpr.Name)
    let isPlain = tree.kindOf(subject) == .Identifier and tree.kindOf(name) == .Identifier
    program.askedMember = isPlain ? body.nameOf(name) : 0_u32
    let owner = evaluatePlace(body, subject)
    program.askedMember = 0
    return owner
}

// Returns how many elements an array has, which its type tells even when its value is not known, or `Nothing`.
private func lengthOfArray(body: *Body, subject, name: NodeId)->Operand
{
    let kind = body.tree().kindOf(subject)
    if kind != .Identifier and kind != .MemberAccessExpr or body.program.names.get(body.nameOf(name)) != "count"
    {
        return Operand.nothing()
    }

    let value = lookQuietly(body, subject)
    return value.isValue() and value.kind != .Data and body.kindOf(value.type) == .Array ? countOf(body, value, subject) : Operand.nothing()
}

func evaluateMember(body: *Body, node: NodeId)->Operand
{
    let tree = body.tree()
    if tree.node(node).flags & NodeFlag.MemberOptional != 0
    {
        let left = requirePresent(body, node)
        let name = tree.child(node, Slot.MemberAccessExpr.Name)
        if left.isError()
        {
            return left
        }

        return tree.kindOf(name) == .Identifier ? memberOf(body, left, name, node) : body.unsupported(name, "this member access")
    }

    let subject = tree.child(node, Slot.MemberAccessExpr.Left)
    let name    = tree.child(node, Slot.MemberAccessExpr.Name)
    let length  = body.isConstant and tree.kindOf(name) == .Identifier ? lengthOfArray(body, subject, name) : Operand.nothing()
    if length.kind != .Nothing
    {
        return length
    }

    let local = tree.kindOf(subject) == .Identifier ? body.findLocal(body.nameOf(subject)) : 0_u32
    if local != 0 and
       body.locals[local - 1].isUnset and
       body.isAggregate(body.locals[local - 1].value.type)
    {
        let value = memberOf(body, useLocal(body, local), name, node)
        return value.flags & .Late or requireAssigned(body, local, body.nameOf(name), node) ? value : Operand.error()
    }

    let isFresh = local != 0 and body.locals[local - 1].isFresh
    let left    = evaluateOwner(body, node)
    if left.isError()
    {
        return left
    }

    if tree.kindOf(name) == .GenericArgListExpr
    {
        let what = tree.child(name, Slot.GenericArgListExpr.What)
        return specialize(body, memberOf(body, left, what, node), name)
    }

    if tree.kindOf(name) != .Identifier
    {
        return body.unsupported(name, "this member access")
    }

    let value = memberOf(body, left, name, node)
    if not isFresh or not value.isValue()
    {
        return value
    }

    let known = ref body.locals[local - 1]
    known.isFresh = true
    if value.flags & .Late and
       body.slotNode != node and
       not body.isLooking and
       known.jumpCount == body.jumps.count
    {
        let field = body.program.names.get(body.nameOf(name))
        return body.reject(.SemaErrLateReadNeverSet, node, {"value", field}, {"sym", body.program.names.get(known.name)})
    }

    return value
}

// Returns the member of `left` that the identifier `node` names.
func memberOf(body: *Body, left: Operand, node: NodeId, access: NodeId = 0)->Operand
{
    let program = body.program
    let name    = body.nameOf(node)
    let text    = program.names.get(name)
    switch left.kind
    {
    case .Scope:
        let found = findVisible(program, body.unit, left.first, name)
        if found != 0
        {
            return symbolOperand(body, found, node)
        }

        let lent = findLent(program, body.unit, left.first, name)
        if lent.symbol != 0 or lent.owner != Native.Invalid
        {
            return foundOperand(body, lent, node)
        }

        if loadMissing(program, left.first, text)
        {
            return memberOf(body, left, node, access)
        }

        let shown = findShownType(program, body.unit, left.first, name)
        if shown != 0
        {
            return symbolOperand(body, shown, node)
        }

        if program.quiet == 0 and reportHidden(body, node, name, left.first)
        {
            return Operand.error()
        }

        let owner = isModuleSpace(program, left.first) ? program.fullName(left.first) : withoutModule(program, left.first, program.fullName(left.first).toString())
        let near  = nearestMember(body, left.first, Native.Invalid, name)
        return near.count == 0
               ? body.reject(.SemaErrUnknownSymbol, node, {"what", "namespace"}, {"type", owner}, {"sym", text})
               : body.reject(.SemaErrUnknownSymbol, node, {"what", "namespace"}, {"type", owner}, {"sym", text}, {"value", near})

    case .Type:
        return left.first != 0 ? memberOfInfo(body, left.type, node, access) : typeMember(body, left.type, node)

    case .Generic:
        let shared = findVisible(program, body.unit, left.first, name)
        if shared != 0
        {
            return symbolOperand(body, shared, node)
        }

        let type = bareStruct(body, left.first, access != 0 ? access : node)
        return type == Native.Invalid ? Operand.error() : typeMember(body, type, node)

    case .Functions, .Nothing:
        return rejectNonValue(body, left, node)

    default:
        break
    }

    if text == "count"
    {
        let kind = body.kindOf(left.type)
        if isListed(body, left.type)
        {
            return Operand.constant(Native.U64, program.types.structOf(left.type).fieldCount)
        }

        if kind == .Array or kind == .CString or TypeTable.isPair(kind) and not TypeTable.isDynamic(kind)
        {
            return countOf(body, left, node)
        }

        let isCounted = specialOwner(program, left) != Native.Invalid or
                        kind == .Interface or
                        TypeTable.isAddress(kind)
        if kind == .Enum
        {
            return countOf(body, left, node)
        }

        let hasFields = kind == .Struct or kind == .Record
        if not isCounted and not hasFields and kind != .Any and kind != .Null and kind != .Invalid
        {
            let isAccess = access != 0 and body.tree().kindOf(access) == .MemberAccessExpr
            return countOfNumber(body, left, isAccess ? body.tree().child(access, Slot.MemberAccessExpr.Left) : node)
        }
    }

    if (text == "count" or text == "buffer") and
       specialOwner(program, left) != Native.Invalid and
       not hasMember(body, left, name)
    {
        let told = tellSpecial(body, left, text == "count" ? "opCount" : "opData", node)
        if told.kind != .Nothing
        {
            return told
        }
    }

    if text == "buffer" and
       body.kindOf(left.type) != .Variadic and
       (body.kindOf(left.type) == .Array or
        body.kindOf(left.type) == .CString or
        body.isPair(left.type))
    {
        // An empty collection can have no address: what receives it is not proven.
        var result = bufferOf(body, left, node)
        result.flags |= .Unproven
        return result
    }

    let subject = followPointer(body, left, access != 0 ? access : node)
    if subject.isError()
    {
        return subject
    }

    if isVector(program, subject.type)
    {
        let lanes = namedLanes(body, subject, name, node)
        if lanes.kind != .Nothing
        {
            return lanes
        }
    }

    let kind = body.kindOf(subject.type)
    if kind == .Interface
    {
        return memberOfInterface(body, subject, node, access != 0 ? access : node)
    }

    if kind == .Struct or kind == .Record
    {
        let field = fieldOf(body, subject, name, node)
        if field.kind != .Nothing
        {
            return subject.path == 0 ? field : withPath(body, field, pathOfField(body, subject.path, name))
        }

        if kind == .Struct
        {
            let owner  = program.types.structOf(subject.type).symbol
            let method = findOwned(body, owner, name)
            if method != 0
            {
                return ownedOperand(body, owner, method, name, node)
            }

            let place = implementationOf(body, subject, name)
            if place.kind != .Nothing
            {
                return place
            }
        }

        let what = kind == .Struct ? "struct" : "type"
        return rejectMember(body, what, subject.type, name, node)
    }

    let record = deref body.typeOf(left.type)
    if TypeTable.isAddress(record.kind) and TypeTable.isAddress(body.kindOf(record.element))
    {
        return body.reject(.SemaErrMemberNeedsDeref, node, {"sym", text}, {"type", program.typeName(left.type)})
    }

    return body.reject(.SemaErrUnknownSymbol, node, {"what", "type"}, {"type", program.typeName(left.type)}, {"sym", text})
}

// Returns what a pointer to a struct or to a vector points at, and any other value as it is.
func followPointer(body: *Body, value: Operand, node: NodeId)->Operand
{
    let record = deref body.typeOf(value.type)
    if record.kind != .Pointer and record.kind != .BlockPointer
    {
        return value
    }

    let kind = body.kindOf(record.element)
    if kind != .Struct and kind != .Record and not isVector(body.program, record.element)
    {
        return value
    }

    if record.flags & .Maybe and not (value.flags & .Checked) and value.kind != .Data
    {
        let isAccess = body.tree().kindOf(node) == .MemberAccessExpr
        return body.reject(.SemaErrNullableMemberAccess, isAccess ? body.tree().slot(node, 0) : node, {"type", body.program.typeName(value.type)})
    }

    completeType(body.program, record.element)
    return pointedBy(body, value, node)
}

// Returns the place a pointer refers to.
func pointedBy(body: *Body, value: Operand, node: NodeId)->Operand
{
    let record = body.typeOf(value.type)
    let flags  = record.flags & .Const ? OperandFlags.Zero : OperandFlags.Mutable
    if value.kind == .Data and not isShaderRecord(body.program, value.bits)
    {
        var known = body.loadData(record.element, value.bits)
        known.path = value.path
        return known
    }

    body.locate(node)
    var result = Operand.place(record.element, body.scalar(value), flags: flags)
    if record.kind == .BlockPointer
    {
        markRaw(body, .Index, node, result.first)
    }

    result.path = value.path
    return result
}

// Returns a field of a struct, or `Nothing` when it has none of this name.
func fieldOf(body: *Body, subject: Operand, name: NameId, node: NodeId)->Operand
{
    let program = body.program
    let layout  = deref program.types.structOf(subject.type)
    let text    = program.names.get(name)
    let isTuple = body.typeOf(subject.type).flags & .Tuple
    let own     = directField(program, layout, name)
    var lending = Lending{first: NoValue, other: NoValue}
    if not isTuple and not own
    {
        lending = findLending(body, subject.type, name, ref declaresField)
        if lending.other != NoValue
        {
            return rejectLending(body, subject.type, name, lending, node)
        }
    }

    for i in layout.fieldCount
    {
        // The own field of a struct hides the ones that it borrows.
        let known = ref program.types.fields[layout.firstField + i]
        if not isTuple and known.name != name and (own or not known.isUsing)
        {
            continue
        }

        let field = deref known
        let isIt  = isTuple ? Format.toString("item%", i) == text : field.name == name
        if not isIt
        {
            if not field.isUsing or own or lending.first != NoValue and i != lending.first
            {
                continue
            }

            var part = readLate(body, placeOfField(body, subject, ref field), 0)
            part = subject.path == 0 ? part : withPath(body, part, findPath(body, subject.path, field.name))

            // Strict code leaves the numbers beside a block to the functions of the type, lent or not.
            if body.builder.isStrict and
               isOfBlock(body, subject.type, ref field) and
               not reachesHidden(body, subject.type)
            {
                part.flags &= ~OperandFlags.Mutable
                part.flags |= .Guarded
            }

            // What is borrowed through a pointer that can be null asks for no proof.
            part.flags |= .Checked
            let inner = followPointer(body, part, node)
            if inner.isError()
            {
                return inner
            }

            let kind = body.kindOf(inner.type)
            if kind == .Struct or kind == .Record
            {
                let found = fieldOf(body, inner, name, node)
                if found.kind != .Nothing
                {
                    return found
                }
            }

            continue
        }

        let isOwner = canWrite(body, subject.type, ref field)
        if field.isPrivate and not isOwner
        {
            return body.reject(.SemaErrFieldPrivate, node, {"sym", text}, {"type", program.typeName(subject.type)})
        }

        if isForeign(body, program.types.structOf(subject.type), ref field)
        {
            return body.reject(.SemaErrFieldInternal, node, {"sym", text}, {"type", program.typeName(subject.type)})
        }

        if not program.units[body.unit].isOwn and isForgotten(program, layout, text)
        {
            return body.unsupported(node, "this field of the context")
        }

        if body.caught != NoValue and
           text == "curError" and
           not program.units[body.unit].isOwn and
           layout.symbol != 0 and
           program.symbols[layout.symbol].unit == program.library.processUnit
        {
            // Only the handler of an error can find it there.
            return convert(body, caughtValue(body, body.caught), field.type, node)
        }

        if layout.tag != Native.Invalid and not requireCase(body, subject, ref layout, i, node)
        {
            return Operand.error()
        }

        // The bytes of a union come from any of its fields, and only a number takes all of them.
        if body.builder.isStrict and
           layout.tag == Native.Invalid and
           body.typeOf(layout.type).flags & .Union and
           not acceptsAnyBytes(ref program.types, field.type)
        {
            markRaw(body, .Union, node)
        }

        if body.isConstant and
           subject.kind == .Data and
           not requireWholeAddresses(body, field.type, subject.bits + field.offset, body.sizeOf(field.type), node)
        {
            return Operand.error()
        }

        var result = placeOfField(body, subject, ref field)
        result.flags |= field.isUsing ? .Lending : .Zero
        let held = body.typeOf(field.type)
        if i + 1 == layout.fieldCount and held.kind == .Array and held.count == 1
        {
            result.flags |= .Trailing
        }

        if not isOwner
        {
            result.flags &= ~OperandFlags.Mutable
            result.flags |= .Guarded
        }

        return result
    }

    return Operand.nothing()
}

// Returns whether a struct has a field of this name, without those that it borrows.
func declaresField(body: *Body, type: TypeId, name: NameId)->bool
{
    let kind = body.kindOf(type)
    return (kind == .Struct or kind == .Record) and directField(body.program, body.program.types.structOf(type), name)
}

// Returns whether a struct has a declaration of this name, without those of what it borrows.
private func declaresMember(body: *Body, type: TypeId, name: NameId)->bool
{
    let program = body.program
    return program.types.kindOf(type) == .Struct and
           findVisible(program, body.unit, program.types.structOf(type).symbol, name) != 0
}

// Returns whether a struct has a field of its own with that name.
private func directField(program: *const Program, layout: StructLayout, name: NameId)->bool
{
    for i in layout.fieldCount
    {
        if program.types.fields[layout.firstField + i].name == name
        {
            return true
        }
    }

    return false
}

// Returns `part`, a constant read from a larger one, which stays named when the whole is.
func partOf(whole, part: Operand)->Operand
{
    var result = part
    if part.kind == .Data and (whole.local != 0 or whole.flags & .Let)
    {
        result.flags |= .Let
    }

    return result
}

// Returns whether a number would be read where the module data holds an address, or anything where it holds a part of one.
private func readsAddress(body: *Body, type: TypeId, offset: u64)->bool
{
    let kind  = body.program.types.storageKind(type)
    let known = body.program.relocationAt(offset & ~7_u64)
    return known != null and (TypeTable.isNumeric(kind) or known.parts != 0xFF)
}

// Returns the place, or the constant, of a field of `subject`.
func placeOfField(body: *Body, subject: Operand, field: *const Field)->Operand
{
    // The declaration of the field already failed.
    if field.type == Native.Invalid
    {
        return Operand.error()
    }

    let type = field.isLate ? body.program.types.withFlags(field.type, .Maybe) : field.type
    let mark = field.isLate ? OperandFlags.Late : .Zero
    if body.typeOf(subject.type).flags & .Union and
       isNumber(body.program, type) and
       showsAddress(body.program, subject.type)
    {
        body.builder.target.readsDigits = true
    }

    if subject.kind == .Data
    {
        if body.typeOf(subject.type).flags & .Union and readsAddress(body, type, subject.bits + field.offset)
        {
            // Another field put there an address, which only the program knows.
            return Operand.place(type, body.builder.compute(.GlobalAddress, .I64, imm: subject.bits), field.offset)
        }

        var part = partOf(subject, body.loadData(type, subject.bits + field.offset))
        part.flags |= mark
        return part
    }

    nameField(body, subject, field)
    if body.builder.isStrict
    {
        markAllocator(body, subject)
    }

    let flags = subject.flags & ~(OperandFlags.Checked | .Owned | .Moved | .Guarded | .Lending)
    return Operand.place(type, subject.first, subject.bits + field.offset, flags | mark)
}

// Returns the member a type gives by name: an enum value, a constant or a function.
// Finds a name in the types of the fields that a struct declares with `using`, which lend theirs, or `Nothing`.
private func lentMember(body: *Body, type: TypeId, name: NameId, node: NodeId, depth = 0_u32)->Operand
{
    let program = body.program
    completeType(program, type)
    let lending = findLending(body, type, name, ref declaresMember)
    if lending.other != NoValue
    {
        return rejectLending(body, type, name, lending, node)
    }

    if lending.first == NoValue or depth == 8
    {
        return Operand.nothing()
    }

    let layout = program.types.structOf(type)
    let held   = lentType(program, program.types.fields[layout.firstField + lending.first].type)
    return declaresMember(body, held, name)
           ? symbolOperand(body, findVisible(program, body.unit, program.types.structOf(held).symbol, name), node)
           : lentMember(body, held, name, node, depth + 1)
}

func typeMember(body: *Body, type: TypeId, node: NodeId)->Operand
{
    let program = body.program
    let kind    = program.types.kindOf(type)
    let name    = body.nameOf(node)
    let text    = program.names.get(name)
    var owner   = 0_u32
    if kind == .Enum
    {
        completeType(program, type)
        let value = enumValue(program, program.types.plainOf(type), name)
        if value.kind != .Nothing
        {
            return value
        }

        if text == "count"
        {
            return Operand.constant(Native.IntegerLiteral, program.types.enumOf(type).memberCount)
        }

        owner = program.types.enumOf(type).symbol
    }
    else if kind == .Struct
    {
        owner = program.types.structOf(type).symbol
    }
    else if kind == .Interface
    {
        owner = program.types.interfaceOf(type).symbol
    }

    let found = owner == 0 ? 0 : findVisible(program, body.unit, owner, name)
    if found != 0
    {
        return symbolOperand(body, found, node)
    }

    let place = implementationOf(body, Operand.typeName(type), name)
    if place.kind != .Nothing
    {
        return place
    }

    // What only looks at an expression can name a field without a value that holds it.
    if body.isLooking and kind == .Struct
    {
        completeType(program, type)
        let field = fieldOf(body, Operand.place(type, body.builder.constant(.I64, 0)), name, node)
        if field.kind != .Nothing
        {
            return field
        }
    }

    if kind == .Struct
    {
        let lent = lentMember(body, type, name, node)
        if lent.kind != .Nothing
        {
            return lent
        }
    }

    let what = kind == .Enum ? "enum" : kind == .Struct ? "struct" : kind == .Interface ? "interface" : "type"
    return rejectMember(body, what, type, name, node)
}

// Returns the value of a member of an enum, as one of type `type`.
func memberValue(type: TypeId, member: *const EnumMember)->Operand
{
    return member.isData ? Operand.data(type, member.bits, member.count) : Operand.constant(type, member.bits)
}

// Returns a value of an enum, or `Nothing` when it has none of this name.
func enumValue(program: *const Program, type: TypeId, name: NameId)->Operand
{
    let types = ref program.types
    let index = types.get(type).index
    let place = types.findMember(index, name)
    return place == NoValue ? Operand.nothing() : memberValue(type, ref types.members[types.enums[index].firstMember + place])
}

// Returns the struct whose `impl` holds the code, or `Invalid`.
func implementedType(body: *const Body)->TypeId
{
    let program = body.program
    var place   = body.parent
    while place != 0 and program.symbols[place].kind != .Struct
    {
        place = program.symbols[place].kind == .Namespace ? 0 : program.symbols[place].parent
    }

    return place != 0 ? program.symbols[place].type : Native.Invalid
}

// Returns whether a struct has a field, its own or one that it lends with `using`.
func hasField(body: *Body, type: TypeId, name: NameId)->bool
{
    let program = body.program
    let kind    = body.kindOf(type)
    if kind != .Struct and kind != .Record
    {
        return false
    }

    // Its own layout has no use for the fields of a value.
    if program.types.structOf(type).state == .Running
    {
        return false
    }

    completeType(program, type)
    let layout = program.types.structOf(type)
    let first  = layout.firstField
    let count  = layout.fieldCount
    for i in first until first + count
    {
        // Looking inside a field can move the others.
        let field = ref program.types.fields[i]
        if field.name == name
        {
            return true
        }

        if not field.isUsing
        {
            continue
        }

        let whole = field.type
        let inner = TypeTable.isAddress(body.kindOf(whole)) ? body.typeOf(whole).element : whole
        if hasField(body, inner, name)
        {
            return true
        }
    }

    return false
}

// Returns whether something has a member: a field, or a declaration of its type.
func hasMember(body: *Body, subject: Operand, name: NameId)->bool
{
    let program = body.program
    var type    = subject.type
    if subject.kind == .Scope
    {
        return findVisible(program, body.unit, subject.first, name) != 0
    }

    if TypeTable.isAddress(body.kindOf(type))
    {
        type = body.typeOf(type).element
    }

    if body.kindOf(type) != .Struct and body.kindOf(type) != .Record
    {
        return false
    }

    if hasField(body, type, name)
    {
        return true
    }

    if program.types.structOf(type).symbol == 0
    {
        return false
    }

    return hasCallee(body, type, name) or hasImplementation(program, type, name)
}
