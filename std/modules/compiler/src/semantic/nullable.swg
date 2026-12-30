#global internal
#global namespace Semantic

using Core

// Reads values that can be null: `?.`, `orelse` and `unwrap`.

// Returns whether a value of a type can be null, and nothing proved that it is not.
func mayBeNull(record: *const TypeRecord, value: Operand)->bool => record.flags & .Maybe and not (value.flags & .Checked) and value.kind != .Data

// Returns the place where the sides of an expression leave their value.
func newResult(body: *Body, type: TypeId)->Operand => body.isAggregate(type) ? body.addStorage(type) : newRegister(body, type)

// Evaluates the value before `?.`: the code that follows only runs when it is not null.
func requirePresent(body: *Body, node: NodeId)->Operand
{
    let subject = body.tree().child(node, Slot.MemberAccessExpr.Left)
    let left    = body.detach(evaluateValue(body, subject))
    if left.isError()
    {
        return left
    }

    if left.kind == .Constant
    {
        return body.unsupported(node, "'?.' on this value")
    }

    if not body.program.types.allowsNull(left.type)
    {
        return body.reject(.SemaErrOptionalAccessNotNullable, subject, {"type", body.program.typeName(left.type)})
    }

    let present = body.builder.addBlock()
    var held    = left
    held.flags |= .Checked
    body.builder.branch(body.scalar(testNonZero(body, left)), present, addAbsence(body))
    body.builder.begin(present)
    return held
}

// Returns the block where a chain goes when one of its values is null.
private func addAbsence(body: *Body)->u32
{
    let block = body.builder.addBlock()
    body.absences.add({block, body.defers.count})
    return block
}

// Leaves a chain for `after`, and writes the ways that its tests since the first `count` ones take to
// `absent`. A value without name ends with the statement on the paths that built it only.
private func joinAbsences(body: *Body, count: u64, absent, after: u32)
{
    let builder  = ref body.builder
    let absences = ref body.absences
    let first    = absences.count > count ? absences[count].defers : body.defers.count
    var guards: Array!{Operand}
    for i in first until body.defers.count
    {
        let item = ref body.defers[i]
        if item.kind != .Temporary or item.isCancelled
        {
            guards.add(Operand.nothing())
            continue
        }

        let guard = Operand.value(Native.Bool, builder.newValue(.I8))
        body.store(guard, item.guard == NoValue ? Operand.boolean(true) : Operand.value(Native.Bool, item.guard))
        guards.add(guard)
    }

    builder.jump(after)
    for a in count until absences.count
    {
        let absence = absences[a]
        builder.begin(absence.block)
        for guard, i in guards where guard.kind != .Nothing
        {
            let item    = ref body.defers[first + i]
            let isBuilt = first + i < absence.defers
            body.store(guard, isBuilt and item.guard != NoValue ? Operand.value(Native.Bool, item.guard) : Operand.boolean(isBuilt))
        }

        builder.jump(absent)
    }

    for guard, i in guards where guard.kind != .Nothing
    {
        body.defers[first + i].guard = guard.first
    }

    absences.resize(count)
}

// Evaluates a chain that holds `?.`, which is null as soon as one of the values before them is.
//
// With `other`, the chain gives this value instead.
func evaluateChain(body: *Body, chain, other: NodeId, expected: TypeId)->Operand
{
    let types   = ref body.program.types
    let builder = ref body.builder
    let absent  = builder.addBlock()
    let after   = builder.addBlock()
    let facts   = saveFacts(body)
    let inner   = body.tree().slot(chain, 0)
    let tests   = body.absences.count
    body.destination = {}
    var value   = body.detach(settle(body, evaluate(body, inner, expected), inner))
    var isWrong = value.isError()
    if not isWrong and value.kind != .Nothing and not value.isValue()
    {
        value   = rejectNonValue(body, value, inner)
        isWrong = true
    }

    let type       = value.isValue() ? types.withoutFlags(value.type, .Maybe) : value.type
    let isNullable = not isWrong and TypeTable.acceptsMaybe(types.kindOf(type))
    if not isWrong and other == 0 and value.kind != .Nothing and not isNullable
    {
        value   = body.reject(.SemaErrOptionalAccessResultType, chain, {"type", body.program.typeName(value.type)})
        isWrong = true
    }

    if isWrong or value.kind == .Nothing
    {
        if other != 0 and not isWrong
        {
            value = rejectNonValue(body, value, chain)
        }

        joinAbsences(body, tests, absent, after)
        builder.begin(absent)
        builder.begin(after)
        restoreFacts(body, ref facts)
        forgetChanged(body, inner, other)
        return value
    }

    // The fallback decides whether the result can still be null.
    if other != 0 and types.allowsNull(value.type) and not (value.flags & .Checked)
    {
        let present = builder.addBlock()
        builder.branch(body.scalar(testNonZero(body, value)), present, addAbsence(body))
        builder.begin(present)
    }

    if isFallbackExit(body.tree().kindOf(other))
    {
        joinAbsences(body, tests, absent, after)
        restoreFacts(body, ref facts)
        forgetChanged(body, inner)
        lowerAbsentExit(body, other, absent, after)
        value.type = type
        return value
    }

    var result: Operand = newResult(body, type)
    let slot = cast(u32, builder.target.slots.count)
    var kept = value
    kept.type = type
    body.store(result, kept)
    let isKept = builder.addBlock()
    joinAbsences(body, tests, absent, isKept)
    restoreFacts(body, ref facts)
    forgetChanged(body, inner)
    builder.begin(absent)
    if result.kind == .Place
    {
        // This path does not run the instruction that computed the address in the other one.
        builder.repeatSlot(slot - 1, result.first)
    }

    var built: Array!{Deferred}
    if other == 0
    {
        result.type = types.withFlags(type, .Maybe)
        body.store(result, Operand.constant(result.type, 0))
    }
    else
    {
        let mark   = body.defers.count
        let second = evaluateValue(body, other, type)
        let isOpen = not second.isError() and types.allowsNull(second.type) and not (second.flags & .Checked)
        result.type = isOpen and isNullable ? types.withFlags(type, .Maybe) : type
        let last = convert(body, second, result.type, other)
        body.store(result, last)
        isWrong = last.isError()
        built   = takeTemporaries(body, mark)
    }

    var none: Array!{Deferred}
    joinTemporaries(body, ref none, ref built, isKept, after)
    restoreFacts(body, ref facts)
    forgetChanged(body, inner, other)
    return isWrong ? Operand.error() : result
}

func evaluateUnwrap(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let tree     = body.tree()
    let operator = body.operatorOf(node)
    if operator != .SymBang and operator != .KwdUnwrap
    {
        // What the operand proves is not known after it when nothing uses its value.
        let facts       = saveFacts(body)
        let isDiscarded = body.isDiscarding
        let result      = evaluateGuarded(body, node, expected)
        if isDiscarded
        {
            forgetProofs(body, ref facts)
        }

        return result
    }

    let operand = tree.child(node, Slot.ErrorManagementExpr.Value)
    let outer   = body.asserted
    body.asserted = {node: memberName(tree, operand)}
    var value = evaluate(body, operand, expected)
    let given = body.asserted
    body.asserted = outer
    if value.kind == .Functions
    {
        let word = body.program.tokenText(body.unit, tree.node(node).token)
        return body.reject(.SemaErrNotnullOperandFunction, operand, {"tok", word}, {"value", body.program.names.get(body.nameOf(operand))})
    }

    value = value.isValue() or value.isError() ? value : rejectNonValue(body, value, operand)
    if value.isError() or given.state == .Tested
    {
        return value
    }

    if given.state == .Proven
    {
        let word = body.program.tokenText(body.unit, tree.node(node).token)
        return body.reject(.SemaErrTaggedCaseAlreadyProven, node, {"tok", word}, {"sym", body.program.names.get(body.nameOf(given.node))})
    }

    let record = body.typeOf(value.type)
    if not (record.flags & .Maybe) or value.flags & .Checked and record.kind != .Any
    {
        // The same code can need the word for other types, or at another call.
        if body.expansion != 0 or
           body.program.instance != 0 or
           body.reproven.contains(value.path) or
           body.doubted.contains(value.path)
        {
            var result = value
            result.type = provenType(body, value)
            return result
        }

        let word  = body.program.tokenText(body.unit, tree.node(node).token)
        let inner = tree.child(node, Slot.ErrorManagementExpr.Value)
        return body.reject(.SemaErrNotnullAlreadyProven, inner, {"tok", word}, {"type", body.program.typeName(provenType(body, value))})
    }

    let result = body.program.types.withoutFlags(value.type, .Maybe)
    body.locate(node)
    if value.kind == .Constant and (body.isConstant or value.type != Native.Null and value.bits != 0)
    {
        var present = value
        present.type = result
        return present
    }

    var held = body.detach(value)
    if body.has(.Expect)
    {
        let test = testNonZero(body, held)
        body.builder.trapWhen(body.scalar(invert(body, test)), .NullAddress)
    }

    held.type = result

    // What follows is only reached when the value was there.
    addFact(body, tree.child(node, Slot.ErrorManagementExpr.Value))
    return held
}

func evaluateFallback(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let tree  = body.tree()
    let left  = tree.child(node, Slot.NullCoalescingExpr.Left)
    let right = tree.child(node, Slot.NullCoalescingExpr.Right)
    let exits = isFallbackExit(tree.kindOf(right))
    if exits and body.function == NoValue
    {
        return body.reject(.SemaErrOrelseExitOutsideBody, right)
    }

    if tree.kindOf(left) == .OptionalChainExpr
    {
        return evaluateChain(body, left, right, expected)
    }

    let value = evaluateValue(body, left, expected)
    if value.isError()
    {
        return value
    }

    let types = ref body.program.types
    if value.type == Native.Null or not TypeTable.acceptsMaybe(types.kindOf(value.type))
    {
        return body.reject(.SemaErrOrelseNotNullableType, tree.child(node, Slot.NullCoalescingExpr.Left), {"type", body.program.typeName(value.type)})
    }

    if exits
    {
        return evaluateFallbackExit(body, left, right, value)
    }

    if not types.allowsNull(value.type) and
       value.kind != .Constant and
       value.kind != .Data and
       value.kind != .Function
    {
        // Nothing reaches the other side, which only has to be of this type.
        let held  = body.detach(value)
        let mark  = body.builder.mark()
        let ends  = body.defers.count
        let other = evaluateValue(body, right, value.type)
        let last  = convert(body, other, types.withFlags(value.type, .Maybe), right)
        body.builder.rewind(mark)
        body.defers.resize(ends)
        return last.isError() ? last : held
    }

    let isPresent = value.kind == .Constant and value.type != Native.Null and value.bits != 0
    if value.kind == .Data or value.kind == .Function or isPresent
    {
        // The other side is only checked.
        let mark  = body.builder.mark()
        let ends  = body.defers.count
        let other = evaluateValue(body, right, value.type)
        body.builder.rewind(mark)
        body.defers.resize(ends)
        let isWrong = convert(body, other, types.withFlags(value.type, .Maybe), right).isError()
        var result  = value
        result.type = namedByFallback(types, types.withoutFlags(value.type, .Maybe), other.type)
        return isWrong ? Operand.error() : result
    }

    if value.kind == .Constant
    {
        let type      = types.withoutFlags(value.type, .Maybe)
        let other     = evaluateValue(body, right, type)
        let isMissing = other.type == Native.Null or
                        types.allowsNull(other.type) and
                        not (other.flags & .Checked)
        if not isMissing and namedByFallback(types, type, other.type) == other.type
        {
            return other
        }

        return convert(body, other, isMissing ? value.type : type, right)
    }

    // The fallback decides whether the result can still be null.
    let builder = ref body.builder
    let strict  = types.get(value.type).strict
    let isOpen  = strict != 0 and types.allowsNull(body.program.symbols[strict].type)
    let plain   = types.withoutFlags(isOpen ? types.plainOf(value.type) : value.type, .Maybe)
    let present = builder.addBlock()
    let absent  = builder.addBlock()
    let isKept  = builder.addBlock()
    let after   = builder.addBlock()
    let held    = body.detach(value)
    let result  = newRegister(body, plain)
    builder.branch(body.scalar(testNonZero(body, held)), present, absent)
    builder.begin(present)
    var kept = held
    kept.type = plain
    body.store(result, kept)
    builder.jump(isKept)
    builder.begin(absent)
    let facts = saveFacts(body)
    let mark  = body.defers.count
    let other = evaluateValue(body, right, plain)
    mergeFacts(body, ref facts)
    let isNullable = types.allowsNull(value.type) and
                     not other.isError() and
                     types.allowsNull(other.type) and
                     not (other.flags & .Checked)
    var type = isNullable ? value.type : plain
    if types.get(other.type).flags & .Const and types.withoutFlags(other.type, .Const | .Maybe) == types.withoutFlags(type, .Const | .Maybe)
    {
        // What one side forbids to write, the result does too.
        type = types.withFlags(type, .Const)
    }

    let named = namedByFallback(types, type, other.type)
    var given = other
    given.type = named == other.type ? type : other.type
    body.store(result, convert(body, given, type, right))
    var none: Array!{Deferred}
    var built = takeTemporaries(body, mark)
    joinTemporaries(body, ref none, ref built, isKept, after)
    var output = result
    output.type = named
    return output
}

// The right side leaves the current flow instead of supplying a replacement value.
func isFallbackExit(kind: AstKind)->bool
{
    switch kind
    {
    case .ReturnStmt, .BreakStmt, .ScopedBreakStmt, .ContinueStmt, .FailExpr: return true
    default: return false
    }
}

// Leaves through the ordinary statement path, which runs the defers for that exit.
private func lowerAbsentExit(body: *Body, node: NodeId, absent, present: u32)
{
    let facts   = saveFacts(body)
    let builder = ref body.builder
    builder.begin(absent)
    lowerStatement(body, node)
    if not builder.isDead
    {
        // An ill-typed exit may fail to issue its jump.
        builder.trap(.Unreachable)
    }

    restoreFacts(body, ref facts)
    builder.begin(present)
}

private func evaluateFallbackExit(body: *Body, left, right: NodeId, value: Operand)->Operand
{
    let types   = ref body.program.types
    let builder = ref body.builder
    let absent  = builder.addBlock()
    let present = builder.addBlock()
    var held    = body.detach(value)
    if value.kind == .Constant
    {
        builder.jump(value.bits == 0 ? absent : present)
    }
    else if value.kind == .Data or value.kind == .Function or not types.allowsNull(value.type) or value.flags & .Checked
    {
        builder.jump(present)
    }
    else
    {
        builder.branch(body.scalar(testNonZero(body, held)), present, absent)
    }

    lowerAbsentExit(body, right, absent, present)
    addFact(body, left)
    let strict = types.get(value.type).strict
    let isOpen = strict != 0 and types.allowsNull(body.program.symbols[strict].type)
    held.type = types.withoutFlags(isOpen ? types.plainOf(value.type) : value.type, .Maybe)
    return held
}

// Returns the type of `value orelse other`, where `type` is the one of the value that is there.
//
// `maybe P` no longer names the strict alias `P`, which the other side still gives to the result.
private func namedByFallback(types: *const TypeTable, type, other: TypeId)->TypeId
{
    let isNamed = types.get(other).strict != 0 and
                  types.get(type).strict == 0 and
                  not types.allowsNull(other) and
                  types.plainOf(other) == type
    return isNamed ? other : type
}

// Returns a value that was proven not to be null with the type that says so.
func proven(body: *Body, value: Operand)->Operand
    where ends any Program.types
{
    var result = value
    if value.flags & .Checked
    {
        result.type  = body.program.types.withoutFlags(value.type, .Maybe)
        result.flags &= ~OperandFlags.Checked
    }

    return result
}
