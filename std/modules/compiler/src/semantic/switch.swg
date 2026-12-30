#global internal
#global namespace Semantic

using Core

// Holds the constant bounds of the values that a section takes. One that is missing is `Nothing`.
private struct CaseRange
{
    low:         Operand
    high:        Operand
    isInclusive: bool
}

// Holds what a `switch` needs while its sections are lowered.
private struct SwitchState
{
    node:     NodeId                // The statement
    value:    Operand               // What is compared, or `Nothing` for conditions
    after:    u32                   // Block that follows the statement
    entries:  Array!{u32}           // Block of the statements of each section
    tests:    Array!{u32}           // Block of the tests of each section, when the type of the value is compared
    known:    Array!{Operand}       // Constants already met, without condition
    places:   Array!{NodeId}        // Where each of them is written
    ranges:   Array!{CaseRange}     // Ranges already met, without condition
    facts:    FactSet               // What is known before the statement
    isStatic: bool                  // The choice is made at compile time
    tagged:   TypeId                // Tagged union whose case is compared, or `Invalid`
    path:     u32                   // Its path, or zero
    labels:   Array!{u32}           // Cases that lead to the current section, by place in the tag
    isLoose:  bool                  // Something else leads there too
    isBroken: bool                  // One of the values was refused
}

func lowerSwitch(body: *Body, node: NodeId)
{
    let tree      = body.tree()
    let program   = body.program
    let builder   = ref body.builder
    let valueNode = tree.child(node, Slot.SwitchStmt.Value)
    let cases     = tree.childList(node, Slot.SwitchStmt.Cases)
    let isGuarded = body.has(.Switch) or not body.isFollowed
    var state     = SwitchState{node: node}
    state.value = Operand.nothing()
    let known = saveFacts(body)
    if valueNode != 0
    {
        state.value = body.detach(settle(body, valueOfType(body, evaluate(body, valueNode)), valueNode))
        if isInfoPointer(program, state.value.type) and not program.types.allowsNull(state.value.type)
        {
            // The sections can be for types of any kind.
            state.value = convert(body, state.value, infoPointer(program), valueNode)
        }

        followCase(body, ref state, valueNode)
        if state.value.isValue() and not isSwitchable(body, state.value.type)
        {
            body.report(.SemaErrSwitchInvalidType, valueNode, {"type", program.typeName(state.value.type)})
            state.value = Operand.error()
        }

        if state.value.isError()
        {
            body.isRefused = true
            return
        }

        if body.kindOf(state.value.type) == .Interface
        {
            state.value = boxObject(body, state.value)
        }
    }

    // Its sections name the members of an enum without a dot.
    let opened = body.openEnums.count
    defer body.openEnums.resize(opened)
    if body.kindOf(state.value.type) == .Enum
    {
        completeType(program, state.value.type)
        body.openEnums.add(state.value.type)
    }

    state.after = builder.addBlock()
    state.facts = saveFacts(body)
    for i in cases.count
    {
        state.entries.add(builder.addBlock())
        discard i
    }

    let isTyped = state.value.isValue() and (body.kindOf(state.value.type) == .Any or isDynamicPointer(program, state.value.type) and not isInfoPointer(program, state.value.type))
    for child in cases
    {
        state.tests.add(isTyped and body.operatorOf(child) != .KwdDefault or declaresName(body, child) ? builder.addBlock() : NoValue)
    }

    var other = NoValue
    body.jumps.add(JumpScope{kind: .Switch, onBreak: state.after, defers: body.defers.count})
    for child, i in cases
    {
        let isDefault = body.operatorOf(child) == .KwdDefault
        if isDefault
        {
            if other != NoValue
            {
                body.report(.SemaErrSwitchMultipleDefault, child)
                body.report(.SemaNotePreviousDefaultCase, cases[other])
            }

            // It takes what reaches it: the sections written after it are never tested.
            other = cast(u32, i)
            builder.jump(state.entries[i])
            lowerSection(body, ref state, cases, i)
            beginAfter(builder, builder.addBlock())
            restoreFacts(body, ref state.facts)
            continue
        }

        // The tests of the sections follow each other, and jump over the statements.
        let next      = builder.addBlock()
        let mark      = openScope(body)
        let isEntered = i != 0 and fallsThrough(body, cases[i - 1])
        let isTested  = state.tests[i] != NoValue
        if isTested
        {
            // `fallthrough` goes on with the tests of the next section: its name needs a value.
            builder.jump(state.tests[i])
            beginAfter(builder, state.tests[i])
            if isEntered
            {
                forgetChanged(body, tree.child(cases[i - 1], Slot.SwitchCaseStmt.Body))
            }
        }

        lowerLabels(body, ref state, child, state.entries[i], next, isEntered and not isTested)
        lowerSection(body, ref state, cases, i)
        closeScope(body, mark)
        beginAfter(builder, next)
        restoreFacts(body, ref state.facts)

        // The next sections run after the tests of this one.
        forgetChanged(body, tree.child(child, Slot.SwitchCaseStmt.Where))
        for label in tree.childList(child, Slot.SwitchCaseStmt.Values)
        {
            forgetChanged(body, label)
        }

        state.facts = saveFacts(body)
    }

    if other != NoValue
    {
        if tree.node(node).modifiers & NodeModifier.Complete != 0
        {
            body.report(.SemaErrSwitchCompleteHasDefault, cases[other])
        }
    }
    else if checkComplete(body, ref state)
    {
        body.wholeSwitches.add(node)

        // Without its guard, a value that matches nothing goes on after the statement.
        body.locate(node)
        if not builder.isDead and isGuarded
        {
            builder.trap(.Unreachable)
        }
        else if not builder.isDead
        {
            body.isPast = not builder.isReached(state.after)
            builder.jump(state.after)
        }
    }
    else
    {
        mergeSection(body, body.jumps.count - 1)
        builder.jump(state.after)
    }

    let ends = body.jumps.back()
    body.jumps.removeBack()
    beginAfter(builder, state.after)

    // What the value proves is only known in the sections.
    restoreFacts(body, ends.isMerged ? ref ends.merged : ref state.facts)
    forgetProofs(body, ref known)
}

// Compares the tag of a tagged union, which tells what each section can read.
private func followCase(body: *Body, state: *SwitchState, node: NodeId)
{
    let value = state.value
    if value.isValue() and isTagged(body.program, value.type)
    {
        state.tagged = value.type
        state.path   = pathOf(body, node)
        state.value  = body.detach(tagOf(body, value))
        return
    }

    let index = findCaseTest(body, insideParens(body.tree(), node))
    if index != 0
    {
        state.tagged = body.caseTests[index - 1].type
        state.path   = body.caseTests[index - 1].path
    }
}

private func isSwitchable(body: *Body, type: TypeId)->bool
{
    let kind = body.kindOf(type)
    return TypeTable.isNumeric(kind) or
           kind == .Enum and
           not body.isAggregate(type) and
           body.program.types.storageKind(type) != .Slice or
           kind == .String or
           TypeTable.isDynamic(kind) or
           kind == .Bool or
           TypeTable.isAddress(kind)
}

// Keeps what is known where a `switch` ends, when the code after the statement is reached from there.
func mergeSection(body: *Body, index: u64)
{
    if body.builder.isDead
    {
        return
    }

    let ends = ref body.jumps[index]
    if ends.isMerged
    {
        mergeFacts(body, ref ends.merged)
    }

    ends.merged   = saveFacts(body)
    ends.isMerged = true
}

// Returns whether a section ends with `fallthrough`.
private func fallsThrough(body: *Body, node: NodeId)->bool
{
    let tree     = body.tree()
    let children = tree.listOf(tree.child(node, Slot.SwitchCaseStmt.Body), 0)
    return children.count != 0 and tree.kindOf(children[children.count - 1]) == .FallThroughStmt
}

private func lowerSection(body: *Body, state: *SwitchState, cases: [..] const u32, index: u64)
{
    let tree     = body.tree()
    let builder  = ref body.builder
    let children = tree.listOf(tree.child(cases[index], Slot.SwitchCaseStmt.Body), 0)
    let isLast   = index + 1 == cases.count
    let falls    = fallsThrough(body, cases[index])
    if isLast and falls
    {
        body.report(.SemaErrFallthroughInLastCase, children[children.count - 1])
    }

    // The sections before this one can go on in it.
    var before = index
    while before != 0 and fallsThrough(body, cases[before - 1])
    {
        before -= 1
        forgetChanged(body, tree.child(cases[before], Slot.SwitchCaseStmt.Body))
    }

    beginAfter(builder, state.entries[index])
    let isTested = not isLast and state.tests[index + 1] != NoValue
    body.jumps.backPtr().onNext = isLast ? NoValue : isTested ? state.tests[index + 1] : state.entries[index + 1]
    let isEarly = body.isBeforeMore
    body.isBeforeMore = false
    lowerBlock(body, isLast and falls ? children[0 until children.count - 1] : children)
    body.isBeforeMore = isEarly
    mergeSection(body, body.jumps.count - 1)
    if not builder.isDead
    {
        // The variable of the case ends here.
        runDefers(body, body.jumps.back().defers, false)
    }

    builder.jump(state.after)
}

// Returns whether a section of a `switch` without a value declares a variable.
private func declaresName(body: *Body, node: NodeId)->bool
{
    let tree   = body.tree()
    let values = tree.childList(node, Slot.SwitchCaseStmt.Values)
    return values.count == 1 and
           tree.kindOf(values[0]) == .SingleVarDecl and
           tree.child(values[0], Slot.SingleVarDecl.Init) != 0
}

// Goes to `entry` when a section matches, or to `next`.
//
// `isEntered` tells that the section before this one can go on in it.
private func lowerLabels(body: *Body, state: *SwitchState, node: NodeId, entry, next: u32, isEntered: bool)
{
    let tree       = body.tree()
    let builder    = ref body.builder
    let values     = tree.childList(node, Slot.SwitchCaseStmt.Values)
    let constraint = tree.child(node, Slot.SwitchCaseStmt.Where)
    if not isEntered
    {
        state.labels.clear()
        state.isLoose = false
    }

    state.isLoose = state.isLoose or values.count == 0
    if state.value.kind == .Nothing and declaresName(body, node)
    {
        // The variable also ends when the section does not match.
        let missed = builder.addBlock()
        discard declareBinding(body, values[0], constraint != 0, missed)
        let facts = saveFacts(body)
        if constraint != 0
        {
            discard lowerCondition(body, constraint, entry, missed)
        }
        else
        {
            builder.jump(entry)
        }

        beginAfter(builder, missed)
        if not builder.isDead
        {
            runDefers(body, body.jumps.back().defers, false)
        }

        builder.jump(next)
        restoreFacts(body, ref facts)
        forgetChanged(body, constraint)
        return
    }

    // A condition that is always true is none.
    let isGuarded = constraint != 0 and not isAlwaysTrue(body, constraint)
    let matched   = constraint != 0 ? builder.addBlock() : entry
    for label in values
    {
        let other  = builder.addBlock()
        let isLink = state.value.isValue() and
                     isDynamicPointer(body.program, state.value.type) and
                     namesType(body, state, label)
        if state.value.isValue() and (isLink or body.kindOf(state.value.type) == .Any)
        {
            matchType(body, state, label, matched, other, isGuarded, values.count == 1 and not isEntered)
            beginAfter(builder, other)
            continue
        }

        switch tree.kindOf(label)
        {
        case .SingleVarDecl:
            body.report(.SemaErrSwitchBindingHasExpr, label)
            state.value = Operand.error()
            builder.jump(other)

        case .AsCastExpr:
            discard body.unsupported(label, "this case")
            builder.jump(other)

        default:
            if state.value.kind == .Nothing
            {
                discard lowerCondition(body, label, matched, other)
            }
            else
            {
                let mark = body.defers.count
                let test = matchLabel(body, state, label, isGuarded)
                let held = test.isKnown() ? NoValue : body.scalar(test)
                finishTemporaries(body, mark)
                if test.isKnown()
                {
                    builder.jump(test.bits != 0 ? matched : other)
                }
                else
                {
                    builder.branch(held, matched, other)
                }
            }
        }

        beginAfter(builder, other)
    }

    if constraint == 0
    {
        // What a section holds is proven again by the code in it.
        builder.jump(next)
        proveLabels(body, state)
        return
    }

    builder.jump(values.count == 0 ? matched : next)
    beginAfter(builder, matched)
    proveLabels(body, state)
    discard lowerCondition(body, constraint, entry, next)
}

// Remembers the cases that the value of a section can hold.
private func proveLabels(body: *Body, state: *const SwitchState)
{
    if state.tagged != Native.Invalid and not state.isLoose
    {
        proveCases(body, state.path, state.tagged, state.labels.toSlice())
    }
}

// Returns whether a label is a type that the target of the pointer is compared with. A description is
// compared as a value, unless its label gives a name.
private func namesType(body: *Body, state: *const SwitchState, label: NodeId)->bool
{
    let kind = body.tree().kindOf(label)
    if kind == .AsCastExpr or isInfoPointer(body.program, state.value.type)
    {
        return kind == .AsCastExpr
    }

    return kind != .RangeExpr and kind != .SingleVarDecl and lookAt(body, label).kind == .Type
}

// Returns whether a condition is written as a constant that holds.
private func isAlwaysTrue(body: *Body, node: NodeId)->bool
{
    let tree  = body.tree()
    let inner = insideParens(tree, node)
    return tree.kindOf(inner) == .BoolLiteral and lookAt(body, inner).bits != 0
}

// Returns whether a constant is between the bounds of one of the ranges.
private func isInRange(body: *Body, state: *const SwitchState, value: Operand)->bool
{
    for ref range in state.ranges
    {
        let isAbove = not range.low.isValue() or holdsOrder(body, .SymGreaterEqual, value, range.low, state.node)
        if isAbove and (not range.high.isValue() or holdsOrder(body, range.isInclusive ? .SymLessEqual : .SymLess, value, range.high, state.node))
        {
            return true
        }
    }

    return false
}

private func holdsOrder(body: *Body, operator: TokenKind, value, bound: Operand, node: NodeId)->bool
{
    let test = compareValues(body, operator, value, bound, node, node, node)
    return test.isKnown() and test.bits != 0
}

// Goes to `matched` when a dynamic value holds the type of a label, or to `other`, and declares the name
// given to the address of this value.
private func matchType(body: *Body, state: *SwitchState, label: NodeId, matched, other: u32, isGuarded, canBind: bool)
{
    let tree     = body.tree()
    let builder  = ref body.builder
    let isBound  = tree.kindOf(label) == .AsCastExpr
    let typeNode = isBound ? tree.child(label, Slot.AsCastExpr.Value) : label
    let found    = evaluate(body, typeNode)
    if found.kind != .Type
    {
        if not found.isError()
        {
            body.report(.SemaErrSwitchDynamicCase, label)
        }

        builder.jump(other)
        return
    }

    completeType(body.program, found.type)
    if not isGuarded
    {
        checkDuplicate(body, state, found, label)
    }

    body.locate(label)
    let isLink = isDynamicPointer(body.program, state.value.type)
    let isInfo = isLink and isDynamicPointer(body.program, found.type)
    var place  = isLink ? nearPart(body, state.value, found.type, label) : Operand.nothing()
    if place.kind == .Nothing
    {
        let held = isLink ? boxWhole(body, state.value, label) : state.value
        place = testDynamic(body, held, isInfo ? body.typeOf(found.type).element : found.type, isBound, label)
    }

    let present = testNonZero(body, place)
    builder.branch(body.scalar(present), matched, other)
    if isBound
    {
        if not canBind
        {
            discard body.unsupported(label, "a name for one of several cases")
        }

        let name = tree.node(tree.child(label, Slot.AsCastExpr.Type)).token
        var held = place
        held.type  = body.program.types.withoutFlags(place.type, .Maybe)
        held.flags = .Let
        discard body.declareLocal(body.program.nameOf(body.unit, name), name, held)
    }
}

private func matchLabel(body: *Body, state: *SwitchState, label: NodeId, isGuarded: bool)->Operand
{
    let tree  = body.tree()
    let value = state.value
    if tree.kindOf(label) == .NullLiteral and
       isDynamicPointer(body.program, value.type) and
       not body.program.types.allowsNull(value.type)
    {
        // This pointer is never null.
        return Operand.boolean(false)
    }

    if tree.kindOf(label) == .Identifier and
       body.kindOf(value.type) == .Enum and
       enumValue(body.program, value.type, body.nameOf(label)).kind != .Nothing
    {
        state.isLoose  = true
        state.isBroken = true
        return body.reject(.SemaErrSwitchCaseEnumValueRequiresDot, label, {"sym", body.program.names.get(body.nameOf(label))})
    }

    if tree.kindOf(label) != .RangeExpr
    {
        let constant = labelValue(body, value, label)
        if constant.isError()
        {
            state.isBroken = true
            return constant
        }

        if not isGuarded
        {
            checkDuplicate(body, state, constant, label)
        }

        if state.tagged != Native.Invalid
        {
            state.labels.add(caseOf(body.program, constant.type, constant.bits))
        }

        return compareValues(body, .SymEqualEqual, value, constant, label, state.node, label)
    }

    state.isLoose = true
    let range = caseRange(body, value, label)
    if range.low.isError() or range.high.isError()
    {
        return Operand.error()
    }

    if not isGuarded
    {
        state.ranges.add(range)
    }

    return matchRange(body, value, state.node, label, range)
}

private func caseRange(body: *Body, value: Operand, node: NodeId, notConstant = DiagnosticId.SemaErrSwitchCaseNotConst)->CaseRange
{
    let tree = body.tree()
    let low  = tree.child(node, Slot.RangeExpr.Low)
    let high = tree.child(node, Slot.RangeExpr.High)
    return {low != 0 ? labelValue(body, value, low, notConstant) : Operand.nothing(),
            high != 0 ? labelValue(body, value, high, notConstant) : Operand.nothing(),
            tree.node(node).flags & NodeFlag.RangeInclusive != 0}
}

private func matchRange(body: *Body, value: Operand, subject, label: NodeId, range: CaseRange)->Operand
{
    let tree     = body.tree()
    let builder  = ref body.builder
    let lowNode  = tree.child(label, Slot.RangeExpr.Low)
    let highNode = tree.child(label, Slot.RangeExpr.High)
    let low      = range.low
    let high     = range.high
    let isInclusive = range.isInclusive

    // A range can be open on one side.
    if lowNode == 0 or highNode == 0
    {
        let operator: TokenKind = highNode == 0 ? .SymGreaterEqual : isInclusive ? .SymLessEqual : .SymLess
        let bound = highNode == 0 ? low : high
        return bound.isValue()
               ? compareValues(body, operator, value, bound, label, subject, label)
               : body.unsupported(label, "this range")
    }

    let order = compareValues(body, .SymGreater, low, high, label, lowNode, highNode)
    if order.isKnown() and order.bits != 0
    {
        let left = body.program.constantText(low)
        return body.reject(.SemaErrRangeInvalidBounds, label, {"left", left}, {"right", body.program.constantText(high)})
    }

    let above = compareValues(body, .SymGreaterEqual, value, low, label, subject, lowNode)
    let below = compareValues(body, isInclusive ? .SymLessEqual : .SymLess, value, high, label, subject, highNode)
    if above.isError() or below.isError()
    {
        return Operand.error()
    }

    if above.isKnown() and below.isKnown()
    {
        return Operand.boolean(above.bits != 0 and below.bits != 0)
    }

    return Operand.value(Native.Bool, builder.compute(.And, .I8, body.scalar(above), body.scalar(below)))
}

// Evaluates the constant of a label in the type of the compared value.
private func labelValue(body: *Body, value: Operand, node: NodeId, notConstant = DiagnosticId.SemaErrSwitchCaseNotConst)->Operand
{
    let isCall = body.tree().kindOf(node) == .CallExpr
    let result = isCall ? evaluateConstant(body, node, Native.Invalid, 0) : evaluateValue(body, node, value.type)
    if result.isError()
    {
        return result
    }

    if not result.isKnown()
    {
        return body.reject(notConstant, node)
    }

    return convert(body, result, value.type, node)
}

// A membership test uses the same constant values and bounds as the value labels of a switch.
func evaluateMembership(body: *Body, node: NodeId)->Operand
{
    let tree    = body.tree()
    let subject = tree.child(node, Slot.MembershipExpr.Value)
    var value   = body.detach(settle(body, evaluateValue(body, subject), subject))
    if value.isError()
    {
        return value
    }

    if isTagged(body.program, value.type)
    {
        value = body.detach(tagOf(body, value))
    }

    if not isSwitchable(body, value.type) or TypeTable.isDynamic(body.kindOf(value.type))
    {
        return body.reject(.SemaErrMembershipSubject, subject, {"type", body.program.typeName(value.type)})
    }

    var result = Operand.boolean(false)
    for item in tree.childList(node, Slot.MembershipExpr.Items)
    {
        var test: Operand
        if tree.kindOf(item) == .RangeExpr
        {
            let range = caseRange(body, value, item, .SemaErrMembershipItemNotConst)
            if range.low.isError() or range.high.isError()
            {
                return Operand.error()
            }

            test = matchRange(body, value, subject, item, range)
        }
        else
        {
            let constant = labelValue(body, value, item, .SemaErrMembershipItemNotConst)
            test = compareValues(body, .SymEqualEqual, value, constant, item, subject, item)
        }

        if test.isError()
        {
            return test
        }

        if test.isKnown()
        {
            if test.bits != 0
            {
                result = test
            }
        }
        else if result.isKnown()
        {
            if result.bits == 0
            {
                result = test
            }
        }
        else
        {
            result = Operand.value(Native.Bool, body.builder.compute(.Or, .I8, body.scalar(result), body.scalar(test)))
        }
    }

    return body.operatorOf(node) == .KwdNot ? invert(body, result) : result
}

private func checkDuplicate(body: *Body, state: *SwitchState, value: Operand, node: NodeId)
{
    for ref known, i in state.known
    {
        if known.kind == value.kind and
           known.type == value.type and
           known.bits == value.bits and
           known.count == value.count and
           known.first == value.first
        {
            let type = value.kind == .Type ? value.type : typeOfInfo(body.program, value)
            let text = type != Native.Invalid ? body.program.typeName(type) : body.program.constantText(value)
            body.report(state.isStatic ? .SemaErrStaticSwitchCaseDuplicate : .SemaErrSwitchCaseDuplicate, node, {"value", text})
            body.report(.SemaNotePreviousCaseValue, state.places[i])
            return
        }
    }

    state.known.add(value)
    state.places.add(node)
}

// Returns whether a constant is different from itself.
private func isNaN(body: *Body, value: Operand)->bool
{
    let number = TypeTable.isFloat(body.program.types.storageKind(value.type)) ? value.toFloat() : 0.0_f64
    return number != number
}

// Returns whether the sections handle every value, and reports an enum whose values are not. An enum that
// is not marked complete can also hold zero, which its default value gives even when no name has it.
private func checkComplete(body: *Body, state: *const SwitchState)->bool
{
    let program = body.program
    let isAsked = body.tree().node(state.node).modifiers & NodeModifier.Complete != 0
    if not state.value.isValue() or body.kindOf(state.value.type) != .Enum
    {
        return isAsked and state.value.isValue()
    }

    if state.isBroken
    {
        // Nothing tells which values the refused ones stand for.
        return true
    }

    let layout = deref program.types.enumOf(state.value.type)
    if reportExtensibleFallback(body, state)
    {
        return true
    }

    if (layout.isFlags or layout.isOpen) and not isAsked
    {
        return false
    }

    // A variable without an initial value holds zero, or null, even when no name stands for it.
    let stored  = program.types.enumOf(state.value.type).underlying
    var hasZero = isAsked or
                  state.tagged != Native.Invalid or
                  not TypeTable.isNumeric(program.types.storageKind(state.value.type)) and
                  not program.types.allowsNull(stored)
    var isWhole = true
    for i in layout.memberCount
    {
        let member  = deref ref program.types.members[layout.firstMember + i]
        var isFound = false
        hasZero = hasZero or member.bits == 0
        for ref known in state.known
        {
            // Two zeros of different signs are the same number.
            let isNumber = TypeTable.isFloat(program.types.storageKind(known.type))
            let isSame   = isNumber ? known.toFloat() == cast #bit (f64, member.bits) : known.bits == member.bits
            isFound = isFound or isSame
        }

        if isFound or isInRange(body, state, memberValue(state.value.type, ref member))
        {
            continue
        }

        if isWhole
        {
            discard body.rejectToken(.SemaErrSwitchCompleteEnumNotExhaustive, state.node, {"type", program.typeName(state.value.type)})
        }

        isWhole = false
        let name = Format.toString("%.%", program.typeName(state.value.type).toString(), program.names.get(member.name))
        program.explain(.SemaNoteSwitchMissingEnumValue, {"value", name})
        if layout.symbol != 0 and member.token != NoToken
        {
            program.reportToken(program.symbols[layout.symbol].unit, .SemaNoteSwitchMissingEnumValueHere, member.token)
        }
    }

    // A cast can name zero when the enum does not.
    for ref known in state.known where known.bits == 0
    {
        return true
    }

    if TypeTable.isInteger(program.types.storageKind(state.value.type)) and
       isInRange(body, state, Operand.constant(state.value.type, 0))
    {
        return true
    }

    // The error that was reported is enough.
    return hasZero or not isWhole
}

// Reports a missing fallback when a switch can be compiled apart from its enum's module.
private func reportExtensibleFallback(body: *Body, state: *const SwitchState)->bool
{
    let program = body.program
    let type    = state.value.type
    if not state.value.isValue() or body.kindOf(type) != .Enum
    {
        return false
    }

    let symbol = ref program.symbols[program.types.enumOf(type).symbol]
    if not hasAttribute(program, ref symbol.attributes, "Extensible") or
       program.units[symbol.unit].module == program.units[body.unit].module
    {
        return false
    }

    discard body.rejectToken(.SemaErrSwitchExtensibleNeedsDefault, state.node, {"type", program.typeName(type)})
    return true
}

// ------------------------------------------------------------------------------------------------
// Compile-time switch

// Returns the statements or the declarations a `#static switch` selects, or zero.
//
// Every label is checked, whichever one matches.
func chooseSection(outer: *Body, node: NodeId)->NodeId
{
    let tree      = outer.tree()
    let program   = outer.program
    let valueNode = tree.child(node, Slot.CompilerSwitch.Value)
    let isWhole   = tree.node(node).modifiers & NodeModifier.Complete != 0
    var state     = SwitchState{node: node, isStatic: true}
    state.value = evaluateConstant(outer, valueNode, Native.Invalid, 0)
    if state.value.isValue() and TypeTable.isLiteral(outer.kindOf(state.value.type))
    {
        state.value = settle(outer, state.value, valueNode)
    }

    if state.value.isValue() and
       not isSwitchable(outer, state.value.type) and
       not isInfoPointer(program, state.value.type)
    {
        outer.report(.SemaErrSwitchInvalidType, valueNode, {"type", program.typeName(state.value.type)})
        state.value = Operand.error()
    }

    if state.value.isError()
    {
        outer.isRefused = true
        return 0
    }

    // A type is compared with any other one, whatever kind of description each has.
    let isType          = state.value.kind == .Type or isInfoPointer(program, state.value.type)
    let expected        = isType ? Native.Invalid : state.value.type
    var selected, other = 0_u32
    var firstDefault    = 0_u32
    for child in tree.childList(node, Slot.CompilerSwitch.Cases)
    {
        let content = tree.child(child, Slot.CompilerSwitchCase.Body)
        if outer.operatorOf(child) == .KwdDefault
        {
            if other != 0
            {
                outer.report(.SemaErrStaticSwitchMultipleDefault, child)
                outer.report(.SemaNotePreviousDefaultCase, firstDefault)
            }
            else if isWhole
            {
                outer.report(.SemaErrSwitchCompleteHasDefault, child)
            }

            other        = content
            firstDefault = child
            continue
        }

        for label in tree.childList(child, Slot.CompilerSwitchCase.Values)
        {
            let value = evaluateConstant(outer, label, expected, 0)
            if value.isError()
            {
                // Which section was meant is not known.
                outer.isRefused = true
                return 0
            }

            checkDuplicate(outer, ref state, value, label)

            // Here, unlike with `==`, a type that allows null is another one.
            let goal = isType ? typeOfInfo(program, state.value) : Native.Invalid
            let type = isType ? typeOfInfo(program, value) : Native.Invalid
            if goal != Native.Invalid and
               type != Native.Invalid and
               program.types.allowsNull(goal) != program.types.allowsNull(type)
            {
                continue
            }

            var body   = openConstant(outer)
            let test   = compareValues(ref body, .SymEqualEqual, state.value, value, label, valueNode, label)
            let result = requireKnown(ref body, test, label)
            if result.isError()
            {
                return 0
            }

            if selected == 0 and result.bits != 0
            {
                selected = content
            }
        }
    }

    if other == 0
    {
        if isWhole
        {
            discard checkComplete(outer, ref state)
        }
        else
        {
            discard reportExtensibleFallback(outer, ref state)
        }
    }

    return selected != 0 ? selected : other
}
