#global internal
#global namespace Semantic

using Core, Swag

// Holds what an expression tells about the case of a tagged union.
struct CaseTest
{
    unit:   u32        // Source of the expression
    node:   NodeId     // The expression: `is`, `Swag.kindOf` or the literal of a case
    path:   u32        // Path of the union, or zero when it is not followed
    type:   TypeId     // Its type
    member: u32        // Place of the case in the tag, or `NoValue` when the expression gives the tag
}

// States what is known of a member that `!` or `unwrap` applies to.
enum AssertedState: u8
{
    Other      // It does not belong to a tagged union
    Tested     // The program tests its case
    Proven     // Its case is known
}

// Holds the member that `!` or `unwrap` applies to.
struct AssertedMember
{
    node:  NodeId            // Its name, or zero
    state: AssertedState     // What is known of it
}

// ------------------------------------------------------------------------------------------------
// Types

// Returns whether a type is a tagged union.
func isTagged(program: *Program, type: TypeId)->bool
{
    let record = deref program.types.get(type)
    if record.kind != .Struct or not (record.flags & .Union)
    {
        return false
    }

    if program.types.structs[record.index].state == .Waiting
    {
        completeType(program, type)
    }

    return program.types.structs[record.index].tag != Native.Invalid
}

// Returns whether a type is a tagged union or a pointer to one.
func isTaggedSubject(program: *Program, type: TypeId)->bool
{
    let record = deref program.types.get(type)
    let isLink = record.kind == .Pointer or record.kind == .BlockPointer
    return isTagged(program, isLink ? record.element : type)
}

// Returns whether a tag has a value of this name.
func namesCase(program: *Program, type: TypeId, name: NameId)->bool
{
    return enumValue(program, program.types.structOf(type).tag, name).kind != .Nothing
}

// Returns the place in a tag of the first of its values with these bits, or `NoValue`.
func caseOf(program: *const Program, tag: TypeId, bits: u64)->u32
{
    let layout = program.types.enumOf(tag)
    for i in layout.memberCount
    {
        if program.types.members[layout.firstMember + i].bits == bits
        {
            return i
        }
    }

    return NoValue
}

// Returns the name of a value of a tag, after the name of the tag.
func caseName(program: *const Program, tag: TypeId, member: u32)->String
{
    let layout = program.types.enumOf(tag)
    let name   = member < layout.memberCount ? program.names.get(program.types.members[layout.firstMember + member].name) : "?"
    return Format.toString("%.%", program.typeName(tag).toString(), name)
}

// Returns the type of a tagged union without a name, which each scope declares once.
func resolveTagged(body: *Body, node: NodeId)->TypeId
{
    let program = body.program
    let key     = cast(u64, body.parent) << 32 | node
    let known   = program.unions.tryFind(key)
    if known != null and program.symbols[known.value].unit == body.unit
    {
        return program.symbols[known.value].type
    }

    // Nothing finds it by its name.
    let id   = cast(u32, program.symbols.count)
    let name = program.names.intern(Format.toString("anonymous_union_%", node))
    program.symbols.add(Symbol{
        kind: .Struct,
        parent: body.parent,
        name: name,
        unit: body.unit,
        node: node,
        token: body.tree().node(node).token,
        attributes: {checks: body.checks, warnings: body.warnings}})
    let type = addStructType(program, name, id)
    program.symbols[id].type = type
    if known != null
    {
        known.value = id
    }
    else
    {
        program.unions.add(key, id)
    }

    collectBody(program, id, {isLazy: true})
    return type
}

// Returns the enum that tags a union, or `Invalid` after an error.
func resolveTag(body: *Body, node: NodeId)->TypeId
{
    let program = body.program
    let type    = resolveType(body, node)
    if type == Native.Invalid
    {
        return type
    }

    let name = program.typeName(type)
    if program.types.kindOf(type) != .Enum
    {
        discard body.reject(.SemaErrTaggedUnionTagNotEnum, node, {"type", name})
        return Native.Invalid
    }

    completeType(program, type)
    let layout = deref program.types.enumOf(type)
    if layout.isFlags
    {
        discard body.reject(.SemaErrTaggedUnionTagFlags, node, {"type", name})
        return Native.Invalid
    }

    if not TypeTable.isInteger(program.types.storageKind(type))
    {
        discard body.reject(.SemaErrTaggedUnionTagNotInteger, node, {"type", name})
        return Native.Invalid
    }

    return layout.state == .Done ? type : Native.Invalid
}

// Finds the field that each value of the tag selects.
func resolveCases(body: *Body, fields: *const Array!{Field}, tag: TypeId, cases: *Array!{u32})
{
    let program = body.program
    let tree    = body.tree()
    if tag != Native.Invalid
    {
        cases.resize(program.types.enumOf(tag).memberCount)
    }

    for ref field, i in deref fields
    {
        if tag == Native.Invalid
        {
            if field.labels != 0
            {
                body.report(.SemaErrTaggedCaseOutsideTaggedUnion, field.labels)
            }

            continue
        }

        if field.labels == 0
        {
            program.reportToken(body.unit, .SemaErrTaggedMemberWithoutCase, field.token, {"sym", program.names.get(field.name)})
            continue
        }

        for label in tree.childList(field.labels, Slot.TaggedUnionCase.Values)
        {
            let given = evaluateValue(body, label, tag)
            if given.isError()
            {
                continue
            }

            if not given.isKnown()
            {
                discard body.reject(.SemaErrTaggedCaseNotConst, label, {"type", program.typeName(tag)})
                continue
            }

            let value = convert(body, given, tag, label)
            let place = value.isError() ? NoValue : caseOf(program, tag, value.bits)
            if value.isError()
            {
                continue
            }

            if place == NoValue
            {
                discard body.reject(.SemaErrTaggedCaseNotConst, label, {"type", program.typeName(tag)})
                continue
            }

            if cases[place] != 0
            {
                discard body.reject(.SemaErrTaggedCaseDuplicate, label, {"value", caseName(program, tag, place)})
                continue
            }

            cases[place] = cast(u32, i + 1)
        }
    }
}

// Writes the value that each field of a tagged union takes when its case is named without braces.
func buildCaseDefaults(body: *Body, index: u32)
{
    let program = body.program
    let layout  = deref ref program.types.structs[index]
    for i in layout.firstField until layout.firstField + layout.fieldCount
    {
        let field  = deref ref program.types.fields[i]
        let isOpen = program.types.kindOf(field.type) == .Array or holdsDefaults(body, field.type)
        if field.type == Native.Invalid or field.init == 0 and not isOpen
        {
            continue
        }

        let record = deref program.types.get(field.type)
        let offset = program.addData(record.size, record.align)
        program.types.fields[i].start = cast(u32, offset)
        if field.init == 0
        {
            writeDefault(body, field.type, offset, NoToken)
            continue
        }

        let value = requireKnown(body, evaluateInitial(body, field.init, field.type, field.name), field.init)
        if not value.isError()
        {
            body.storeData(offset, value)
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Values

// Returns whether a node is a case followed by its payload, as in `.Number{1}`.
func isCase(tree: *const SyntaxTree, node: NodeId)->bool
{
    return tree.kindOf(node) == .StructInitializerList and
           tree.kindOf(tree.child(node, Slot.StructInitializerList.What)) == .AutoMemberAccessExpr
}

// Returns whether a literal without a type can be a value of a tagged union.
func fitsCase(body: *Body, node: NodeId, type: TypeId)->bool
{
    let tree = body.tree()
    let what = isCase(tree, node) ? tree.child(node, Slot.StructInitializerList.What) : node
    return tree.kindOf(what) == .AutoMemberAccessExpr and
           namesCase(body.program, type, body.nameOf(tree.child(what, Slot.AutoMemberAccessExpr.Name)))
}

// Returns the tag of a tagged union.
func tagOf(body: *Body, value: Operand)->Operand
{
    let tag = body.program.types.structOf(value.type).tag
    if value.kind == .Data
    {
        return body.loadData(tag, value.bits)
    }

    let place = body.placeOf(value)
    return Operand.place(tag, place.first, place.bits)
}

// Returns a register that tells whether a tag selects a field.
func holdsField(body: *Body, layout: *const StructLayout, tag: IrValue, index: u32)->IrValue
{
    let builder = ref body.builder
    let program = body.program
    let type    = body.irType(layout.tag)
    let labels  = deref program.types.enumOf(layout.tag)
    var result  = NoValue
    for i in labels.memberCount
    {
        if program.types.cases[layout.firstCase + i] != index + 1
        {
            continue
        }

        let bits = body.scalar(Operand.constant(layout.tag, program.types.members[labels.firstMember + i].bits))
        let test = builder.compare(.Eq, type, tag, bits)
        result = result == NoValue ? test : builder.compute(.Or, .I8, result, test)
    }

    return result == NoValue ? builder.constant(.I8, 0) : result
}

// Returns whether two tagged unions hold the same case and equal payloads.
func equalCases(body: *Body, left, right: Operand)->IrValue
{
    let builder = ref body.builder
    let program = body.program
    let layout  = deref program.types.structOf(left.type)
    let tag     = body.scalar(tagOf(body, left))
    let same    = builder.addBlock()
    let after   = builder.addBlock()
    let result  = builder.newValue(.I8)
    builder.copyTo(result, builder.compare(.Eq, body.irType(layout.tag), tag, body.scalar(tagOf(body, right))))
    builder.branch(result, same, after)
    builder.begin(same)
    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        let held  = builder.addBlock()
        let next  = builder.addBlock()
        builder.branch(holdsField(body, ref layout, tag, i), held, next)
        builder.begin(held)
        builder.copyTo(result, equalValues(body, placeOfField(body, left, ref field), placeOfField(body, right, ref field)))
        builder.jump(after)
        builder.begin(next)
    }

    builder.begin(after)
    return result
}

// Compares two known tagged unions.
func compareCases(body: *Body, left, right: Operand)->Operand
{
    let program = body.program
    let layout  = deref program.types.structOf(left.type)
    let tag     = tagOf(body, left)
    if tag.bits != tagOf(body, right).bits
    {
        return Operand.boolean(false)
    }

    let place = caseOf(program, layout.tag, tag.bits)
    let index = place == NoValue ? 0_u32 : program.types.cases[layout.firstCase + place]
    if index == 0
    {
        return Operand.boolean(true)
    }

    let field = deref ref program.types.fields[layout.firstField + index - 1]
    return compareKnown(body, placeOfField(body, left, ref field), placeOfField(body, right, ref field))
}

// Evaluates `value is .Case`.
func testCase(body: *Body, node: NodeId, value: Operand)->Operand
{
    let program = body.program
    let tree    = body.tree()
    let left    = tree.child(node, Slot.IsTypeExpr.Value)
    let right   = tree.child(node, Slot.IsTypeExpr.Type)
    if value.isError()
    {
        return value
    }

    if not value.isValue()
    {
        return rejectNonValue(body, value, left)
    }

    if not isTaggedSubject(program, value.type)
    {
        return body.reject(.SemaErrTaggedIsSubject, left, {"type", program.typeName(value.type)})
    }

    let subject = followPointer(body, value, left)
    if subject.isError()
    {
        return subject
    }

    let tag   = tagOf(body, subject)
    let label = evaluateValue(body, right, tag.type)
    if label.isError()
    {
        return label
    }

    if label.kind != .Constant
    {
        return body.reject(.SemaErrExprNotConst, right)
    }

    noteCase(body, node, pathOf(body, left), subject.type, caseOf(program, tag.type, label.bits))
    body.locate(node)
    if tag.kind == .Constant
    {
        return Operand.boolean(tag.bits == label.bits)
    }

    let test = body.builder.compare(.Eq, body.irType(tag.type), body.scalar(tag), body.scalar(label))
    return Operand.value(Native.Bool, test)
}

// ------------------------------------------------------------------------------------------------
// What is known of the case of a union
//
// A path under that of the union stands for each case that it certainly does not hold, so what two
// paths of execution agree on is what they both exclude.

// Marks the name of a path that stands for an excluded case.
const CaseMark = 0x8000_0000_u32

// Remembers what an expression tells about a tagged union.
func noteCase(body: *Body, node: NodeId, path: u32, type: TypeId, member: u32)
    where ends body.caseTests
{
    body.caseTests.add({body.unit, node, path, type, member})
}

// Returns the place of the last thing an expression told plus one, or zero.
func findCaseTest(body: *const Body, node: NodeId)->u32
{
    for i in reversed(body.caseTests.count)
    {
        let test = ref body.caseTests[i]
        if test.node == node and test.unit == body.unit
        {
            return cast(u32, i + 1)
        }
    }

    return 0
}

// Remembers that a union holds one of several cases, given by their places in the tag.
func proveCases(body: *Body, path: u32, type: TypeId, members: [..] const u32)
    where ends body.checked
    where ends body.paths
    where ends body.variablePaths
{
    if path == 0
    {
        return
    }

    let program = body.program
    let tag     = program.types.structOf(type).tag
    let labels  = deref program.types.enumOf(tag)
    for i in labels.memberCount
    {
        var isIn = false
        for member in members
        {
            isIn = isIn or member == i
        }

        // Two names of one value are one case.
        if not isIn and caseOf(program, tag, program.types.members[labels.firstMember + i].bits) == i
        {
            excludeCase(body, path, i)
        }
    }
}

private func excludeCase(body: *Body, path, member: u32)
{
    let mark = addPath(body, path, CaseMark | member)
    prove(body, mark)
}

// Adds what the outcome of `value is .Case` proves.
func proveTested(body: *Body, node: NodeId, isTrue: bool)
    where ends body.checked
    where ends body.paths
    where ends body.variablePaths
    where ends any PartFacts.proven
{
    let index = findCaseTest(body, node)
    if index != 0
    {
        let test = body.caseTests[index - 1]
        proveOutcome(body, test, test.member, isTrue)
    }
}

// Adds what the comparison of `Swag.kindOf(value)` with a constant proves.
func proveCompared(body: *Body, left, right: NodeId, isTrue: bool)
{
    let tree   = body.tree()
    let first  = findCaseTest(body, insideParens(tree, left))
    let second = first != 0 ? 0 : findCaseTest(body, insideParens(tree, right))
    let index  = first != 0 ? first : second
    if index == 0 or body.caseTests[index - 1].member != NoValue
    {
        return
    }

    let program = body.program
    let test    = body.caseTests[index - 1]
    let tag     = program.types.structOf(test.type).tag
    let mark    = body.builder.mark()
    let tried   = beginAttempt(program)
    let facts   = saveFacts(body)
    let noted   = body.noted
    body.noted = null
    let value = evaluateValue(body, first != 0 ? right : left, tag)
    body.noted = noted
    restoreFacts(body, ref facts)
    endAttempt(program, tried)
    body.builder.rewind(mark)
    if value.kind == .Constant
    {
        proveOutcome(body, test, caseOf(program, tag, value.bits), isTrue)
    }
}

private func proveOutcome(body: *Body, test: CaseTest, member: u32, isTrue: bool)
{
    if test.path == 0 or member == NoValue
    {
        return
    }

    if isTrue
    {
        proveCases(body, test.path, test.type, [member])
    }
    else
    {
        excludeCase(body, test.path, member)
    }
}

// Remembers the case that an assignment gives to a tagged union.
func proveWritten(body: *Body, node: NodeId, target, value: Operand, valueNode: NodeId)
{
    let program = body.program
    let path    = body.checked.isEmpty() and not isTagged(program, target.type) ? 0_u32 : pathOf(body, node)
    if path == 0
    {
        return
    }

    // What the struct around lends is reached by other paths.
    if target.flags & .Lending and body.paths[path - 1].parent != 0
    {
        forgetPath(body, body.paths[path - 1].parent)
    }

    if value.isError() or value.type != target.type or not isTagged(program, target.type)
    {
        return
    }

    var member = NoValue
    if value.kind == .Data
    {
        let tag = tagOf(body, value)
        member = caseOf(program, tag.type, tag.bits)
    }
    else
    {
        let index = findCaseTest(body, insideParens(body.tree(), valueNode))
        member = index != 0 ? body.caseTests[index - 1].member : NoValue
    }

    if member != NoValue
    {
        proveCases(body, path, target.type, [member])
    }
}

// Returns the node that names the member an expression reads, or zero.
func memberName(tree: *const SyntaxTree, node: NodeId)->NodeId
{
    let inner = insideParens(tree, node)
    switch tree.kindOf(inner)
    {
    case .Identifier:           return inner
    case .MemberAccessExpr:     return tree.child(inner, Slot.MemberAccessExpr.Name)
    case .AutoMemberAccessExpr: return tree.child(inner, Slot.AutoMemberAccessExpr.Name)
    default: return 0
    }
}

// Checks that a tagged union holds a field that is read or written, and returns false after an error.
//
// `!` and `unwrap` leave this to the program.
func requireCase(body: *Body, subject: Operand, layout: *const StructLayout, index: u32, node: NodeId)->bool
{
    let program    = body.program
    let labels     = deref program.types.enumOf(layout.tag)
    let name       = program.names.get(program.types.fields[layout.firstField + index].name)
    let isAsserted = body.asserted.node == node and node != 0
    var isProven   = true
    var isBare     = true
    if body.isLooking
    {
        return true
    }

    if subject.kind == .Data
    {
        let member = caseOf(program, layout.tag, tagOf(body, subject).bits)
        isProven = member != NoValue and program.types.cases[layout.firstCase + member] == index + 1
        if not isProven
        {
            discard body.reject(.SemaErrTaggedConstantCase, node, {"value", caseName(program, layout.tag, member)}, {"sym", name})
            return false
        }
    }
    else
    {
        var i = 0_u32
        while isProven and i < labels.memberCount
        {
            let isOther = program.types.cases[layout.firstCase + i] != index + 1
            if isOther and caseOf(program, layout.tag, program.types.members[labels.firstMember + i].bits) == i
            {
                let mark = subject.path == 0 ? 0 : findPath(body, subject.path, CaseMark | i)
                isBare   = false
                isProven = mark != 0 and body.checked.contains(mark)
            }

            i += 1
        }
    }

    if isProven
    {
        // A tag with this case only leaves nothing to prove, and `!` is accepted.
        let state = isBare and subject.kind != .Data ? AssertedState.Tested : .Proven
        body.asserted.state = isAsserted ? state : body.asserted.state
        return true
    }

    if not isAsserted
    {
        discard body.reject(.SemaErrTaggedPayloadUnproven, node, {"sym", name})
        return false
    }

    body.asserted.state = .Tested
    if body.has(.Switch)
    {
        body.locate(node)
        let holds = holdsField(body, layout, body.scalar(tagOf(body, subject)), index)
        body.builder.trapWhen(body.builder.compare(.Eq, .I8, holds, body.builder.constant(.I8, 0)), .WrongCase)
    }

    return true
}
