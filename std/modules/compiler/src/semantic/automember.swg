#global internal
#global namespace Semantic

using Core

// Finds what a dot gives without a name before it, in the type that is expected or in the subjects around.

// Returns whether `.name` is a member of a value around it, which needs no expected type.
func isAroundMember(body: *Body, node: NodeId)->bool
{
    let id = body.nameOf(body.tree().child(node, Slot.AutoMemberAccessExpr.Name))
    if body.owner != Native.Invalid and enumValue(body.program, body.owner, id).kind != .Nothing
    {
        return true
    }

    for subject in body.subjects
    {
        if hasMember(body, subject, id)
        {
            return true
        }
    }

    let self = body.findReceiver()
    return self != 0 and hasMember(body, body.locals[self - 1].value, id)
}

// Marks what a dot without a name before it gives, when it is only read.
private func dotted(value: Operand)->Operand
{
    var result = value
    if value.kind == .Place and not (value.flags & .Mutable)
    {
        result.flags |= .Dotted
    }

    return result
}

func evaluateAutoMember(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let program = body.program
    let name    = body.tree().child(node, Slot.AutoMemberAccessExpr.Name)
    let id      = body.nameOf(name)
    if isTagged(program, expected) and namesCase(program, expected, id)
    {
        return buildCase(body, node, expected, id, 0)
    }

    if body.owner != Native.Invalid and enumValue(program, body.owner, id).kind != .Nothing
    {
        return enumValue(program, body.owner, id)
    }

    if body.kindOf(expected) == .Enum
    {
        completeType(program, expected)
        let value = enumValue(program, expected, id)
        if value.kind != .Nothing
        {
            return requireUnambiguousEnumMember(body, node, id, expected) ? value : Operand.error()
        }
    }

    // The innermost `with` that has the member, then the receiver.
    var i = body.subjects.count
    while i != 0
    {
        i -= 1
        let subject = body.subjects[i]
        if hasMember(body, subject, id)
        {
            if not requireInnermost(body, i + 1, subject.type, node) or not requireUnambiguousSubject(body, node, id, subject, i)
            {
                return Operand.error()
            }

            return dotted(memberOf(body, subject, name))
        }
    }

    let self = body.findReceiver()
    if self != 0 and hasMember(body, body.locals[self - 1].value, id)
    {
        let subject = useLocal(body, self)
        return requireInnermost(body, 0, subject.type, node) ? dotted(memberOf(body, subject, name)) : Operand.error()
    }

    let text = program.names.get(id)
    if body.kindOf(expected) == .Enum
    {
        if self != 0 or body.subjects.count != 0
        {
            return rejectAutoScope(body, node, id, expected)
        }

        body.report(.SemaErrAutoScopeMissingEnumValue, node, {"requested-type", program.typeName(expected)}, {"value", text})
        explainMembers(program, expected)
        return Operand.error()
    }

    // A function without a receiver reaches the other ones of its type.
    let around = self == 0 ? implementedType(body) : Native.Invalid
    if around != Native.Invalid and hasMember(body, Operand.typeName(around), id)
    {
        return typeMember(body, around, name)
    }

    // Then the enum of a `switch` around it.
    for item in body.openEnums.toSlice().reversed()
    {
        let value = enumValue(program, item, id)
        if value.kind != .Nothing
        {
            return value
        }
    }

    return rejectAutoName(body, node, id)
}

// The two readings here both give a value of the exact same type. This proof uses only
// accessible, direct fields of completed types; it does not execute the access or rank a call.
private func selectableFieldType(body: *Body, subject: Operand, name: NameId)->TypeId
{
    if not subject.isValue() or mayBeNull(body.typeOf(subject.type), subject)
    {
        return Native.Invalid
    }

    let program = body.program
    let source  = body.typeOf(subject.type)
    let type    = source.kind == .Pointer or source.kind == .BlockPointer ? source.element : subject.type
    let record  = body.typeOf(type)
    if (record.kind != .Struct and record.kind != .Record) or record.flags & (TypeFlags.Union | .Tuple)
    {
        return Native.Invalid
    }

    let layout = program.types.structOf(type)
    if layout.state != .Done
    {
        return Native.Invalid
    }

    let index = findField(ref program.types, deref layout, name)
    if index == NoValue
    {
        return Native.Invalid
    }

    let field    = ref program.types.fields[index]
    let hidden   = field.isPrivate and not canWrite(body, type, field) or isForeign(body, layout, field)
    let reserved = not program.units[body.unit].isOwn and isForgotten(program, deref layout, program.names.get(name))
    return hidden or reserved ? Native.Invalid : field.type
}

private func requireUnambiguousEnumMember(body: *Body, node: NodeId, name: NameId, type: TypeId)->bool
{
    if body.expansion != 0 or body.program.quiet != 0
    {
        return true
    }

    let self    = body.findReceiver()
    let isMe    = body.subjects.isEmpty() and self != 0
    let subject = not body.subjects.isEmpty() ? body.subjects.back() :
                  isMe ? body.locals[self - 1].value : Operand.nothing()
    return selectableFieldType(body, subject, name) != type or
           rejectCompetingField(body, node, name, type, Operand.typeName(type), subject, isMe)
}

private func requireUnambiguousSubject(body: *Body, node: NodeId, name: NameId, subject: Operand, depth: u64)->bool
{
    let self = body.findReceiver()
    if body.expansion != 0 or body.program.quiet != 0 or (depth == 0 and self == 0)
    {
        return true
    }

    let type = selectableFieldType(body, subject, name)
    if type == Native.Invalid
    {
        return true
    }

    func competes(body: *Body, first, other: Operand, name: NameId, type: TypeId)->bool
    {
        // The same captured value cannot change the binding.
        let isSame = first.kind == other.kind and first.type == other.type and first.first == other.first and first.bits == other.bits
        return not isSame and selectableFieldType(body, other, name) == type
    }

    for i in reversed(depth)
    {
        let other = body.subjects[i]
        if competes(body, subject, other, name, type)
        {
            return rejectCompetingField(body, node, name, type, subject, other, false)
        }
    }

    if self != 0
    {
        let other = body.locals[self - 1].value
        if competes(body, subject, other, name, type)
        {
            return rejectCompetingField(body, node, name, type, subject, other, true)
        }
    }

    return true
}

// Gives an explicit spelling for a subject when it can be named directly.
private func dotChoice(body: *Body, subject: Operand, member, description: string, isMe = false)->String
{
    let program = body.program
    if subject.kind == .Type or isMe
    {
        let name = isMe ? "me" : program.typeName(subject.type)
        return String.join("'", name, ".", member, "'")
    }

    if subject.path != 0
    {
        let path = body.paths[subject.path - 1]
        if path.parent == 0 and path.name != 0 and path.name <= body.locals.count
        {
            let local = ref body.locals[path.name - 1]
            if body.findLocal(local.name) == path.name
            {
                return String.join("'", program.names.get(local.name), ".", member, "'")
            }
        }
    }

    return Format.toString("% of type '%'", description, program.typeName(targetOfSubject(body, subject.type)))
}

private func rejectCompetingField(body: *Body, node: NodeId, name: NameId, type: TypeId, first, second: Operand, isMe: bool)->bool
{
    let program = body.program
    let member  = program.names.get(name)
    let left    = dotChoice(body, first, member, "the current 'with' target")
    let label   = first.kind == .Type ? "the current 'with' target" : "an enclosing 'with' target"
    let right   = dotChoice(body, second, member, label, isMe)
    body.report(.SemaErrAutoScopeCompetingMember, node, {"value", member}, {"left", left.toString()}, {"right", right.toString()}, {"type", program.typeName(type)})
    return false
}

// Reports a name after a dot that nothing around has.
func rejectAutoName(body: *Body, node: NodeId, id: NameId)->Operand
{
    // One subject alone tells what the member was looked for in.
    let program = body.program
    let name    = body.tree().child(node, Slot.AutoMemberAccessExpr.Name)
    let self    = body.findReceiver()
    if body.subjects.count + (self != 0 ? 1_u64 : 0_u64) == 1
    {
        let subject = self != 0 ? useLocal(body, self) : body.subjects[0]
        let owner   = scopeOfType(program, targetOfSubject(body, subject.type))
        if owner != 0 and program.find(owner, id) != 0
        {
            // Something keeps it from being used here.
            return dotted(memberOf(body, subject, name))
        }

        let kind = body.kindOf(targetOfSubject(body, subject.type))
        if kind == .Struct or kind == .Record
        {
            return rejectAutoMember(body, targetOfSubject(body, subject.type), name, id)
        }
    }

    return rejectAutoScope(body, node, id, Native.Invalid)
}

// Reports a name after a dot that none of the places it can come from has, and names these.
private func rejectAutoScope(body: *Body, node: NodeId, name: NameId, expected: TypeId)->Operand
    where ends any Program.kept
{
    let program = body.program
    var types: Array!{TypeId}
    if expected != Native.Invalid
    {
        types.add(expected)
    }

    for subject in body.subjects.toSlice().reversed()
    {
        types.add(targetOfSubject(body, subject.type))
    }

    let self = body.findReceiver()
    if self != 0
    {
        types.add(targetOfSubject(body, body.locals[self - 1].value.type))
    }

    if types.isEmpty() and node == body.untyped
    {
        return body.reject(.SemaErrCannotInferAggregateFieldType, node)
    }

    body.report(.SemaErrCannotComputeAutoScope, node, {"value", program.names.get(name)})
    for type in types where types.count > 1
    {
        program.explain(.SemaNoteAutoScopeHint, {"type", program.typeName(type)})
    }

    return Operand.error()
}

// Returns the type that the members of a subject belong to.
func targetOfSubject(body: *Body, type: TypeId)->TypeId
{
    return TypeTable.isAddress(body.kindOf(type)) ? body.typeOf(type).element : type
}

// Reports a member that a dot does not find in the only subject around.
private func rejectAutoMember(body: *Body, type: TypeId, node: NodeId, name: NameId)->Operand
{
    let text = body.program.names.get(name)
    body.report(.SemaErrAutoScopeMissingStructMember, node, {"requested-type", body.program.typeName(type)}, {"value", text})
    explainMembers(body.program, type)
    return Operand.error()
}

// Checks that the subject which has a member is the innermost one, since a dot that goes on to the one around
// would hide a mistake. `depth` is the place of the subject from the outermost one, and zero for `me`.
//
// The code of a macro also sees the subjects of its caller, which nothing there tells apart.
private func requireInnermost(body: *Body, depth: u64, type: TypeId, node: NodeId)->bool
    where ends any Program.kept
{
    if depth == body.subjects.count or body.expansion != 0 or body.subjects.back().kind == .Scope
    {
        return true
    }

    let program = body.program
    let inner   = program.typeName(targetOfSubject(body, body.subjects.back().type))
    body.report(.SemaErrAutoScopeNotInnermost, node, {"type", inner}, {"value", program.names.get(body.nameOf(body.tree().child(node, Slot.AutoMemberAccessExpr.Name)))})
    program.explain(.SemaNoteAutoScopeHint, {"type", program.typeName(targetOfSubject(body, type))})
    return false
}
