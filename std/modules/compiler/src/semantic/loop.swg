#global internal
#global namespace Semantic

using Core

// Holds the blocks of a loop being lowered.
private struct Loop
{
    test:    u32             // Decides whether to go on
    step:    u32             // Prepares the next iteration
    after:   u32             // Follows the loop
    facts:   FactSet         // What is known before every iteration
    doubted: Array!{u32}     // Facts that could be asserted again around the loop
}

private func openLoop(body: *Body, node: NodeId, nodes: NodeId...)->Loop
{
    let before = saveFacts(body)
    forgetChanged(body, nodes)
    let doubted = body.doubted
    doubtFacts(body, nodes)
    let builder = ref body.builder
    var loop    = Loop{test: builder.addBlock(), step: builder.addBlock(), after: builder.addBlock()}
    loop.facts   = saveFacts(body)
    loop.doubted = doubted
    var jump = JumpScope{kind: .Loop, onBreak: loop.after, onContinue: loop.step, defers: body.defers.count, node: node}
    for path in before where (body.isFunction or body.isInferring) and not body.checked.contains(path)
    {
        // Each turn can prove it again. The function is written once more without it when one does not.
        let name    = body.paths[path - 1].name
        let isPlain = not isValueMark(name) and (body.paths[path - 1].parent == 0 or name & CaseMark == 0)
        if isPlain and not body.failed.contains(keyOfProof(body, node, path))
        {
            jump.assumed.add(path)
            body.checked.add(path)
            body.doubted.add(path)
        }
    }

    body.jumps.add(#move jump)
    return loop
}

// Identifies a proof about a place that holds when a loop begins.
private func keyOfProof(body: *const Body, node: NodeId, path: u32)->u64
{
    var result = cast(u64, node) << 32 | body.unit
    var item   = path
    while item != 0
    {
        let record = ref body.paths[item - 1]
        let name   = record.parent != 0 ? record.name : body.locals[record.name - 1].name
        result = (result ^ name) * #wrap 0x0000_0100_0000_01B3
        item   = record.parent
    }

    return result
}

// Looks for the proofs a loop started with that do not hold where its next turn begins.
func confirmProofs(body: *Body, jump: u64)
    where ends body.failed
{
    if body.builder.isDead
    {
        return
    }

    for path in body.jumps[jump].assumed where not body.checked.contains(path)
    {
        let key = keyOfProof(body, body.jumps[jump].node, path)
        if not body.failed.contains(key)
        {
            body.failed.add(key)
        }
    }
}

private func closeLoop(body: *Body, loop: *const Loop)
{
    body.jumps.removeBack()
    beginAfter(ref body.builder, loop.after)
    restoreFacts(body, ref loop.facts)
    body.doubted = loop.doubted
}

func lowerWhile(body: *Body, node: NodeId)
{
    let tree      = body.tree()
    let builder   = ref body.builder
    let condition = tree.child(node, Slot.WhileStmt.Condition)
    let inner     = tree.child(node, Slot.WhileStmt.Body)
    var loop      = openLoop(body, node, condition, inner)
    let enter     = builder.addBlock()
    builder.begin(loop.test)
    discard lowerCondition(body, condition, enter, loop.after)

    // The condition was evaluated whatever ends the loop: what it asserts still holds, unless the body changes it.
    loop.facts = saveFacts(body)
    builder.begin(enter)
    applyFacts(body, condition, true)
    lowerStatement(body, inner)
    confirmProofs(body, body.jumps.count - 1)
    builder.jump(loop.step)
    beginStep(builder, loop.step)
    builder.jump(loop.test)
    closeLoop(body, ref loop)
    forgetChanged(body, inner)
}

// Begins the block that ends an iteration, without a trap when no iteration ends.
private func beginStep(builder: *FunctionBuilder, step: u32)
{
    beginAfter(builder, step)
}

func lowerForever(body: *Body, node: NodeId)
{
    let builder = ref body.builder
    let inner   = body.tree().child(node, Slot.InfiniteLoopStmt.Body)
    var loop    = openLoop(body, node, inner)
    builder.begin(loop.test)
    lowerStatement(body, inner)
    confirmProofs(body, body.jumps.count - 1)
    beginStep(builder, loop.step)
    builder.jump(loop.test)
    closeLoop(body, ref loop)
}

// Lowers a loop that declares a name before each turn, and ends once the name matches nothing.
func lowerWhileVariable(body: *Body, node: NodeId)
{
    let tree       = body.tree()
    let builder    = ref body.builder
    let decl       = tree.child(node, Slot.WhileVarDecl.Var)
    let constraint = tree.child(node, Slot.WhileVarDecl.Where)
    let inner      = tree.child(node, Slot.WhileVarDecl.Body)
    var loop       = openLoop(body, node, decl, constraint, inner)
    builder.begin(loop.test)
    lowerBinding(body, decl, constraint, inner, 0, isLoop: true)
    confirmProofs(body, body.jumps.count - 1)
    beginStep(builder, loop.step)
    builder.jump(loop.test)
    closeLoop(body, ref loop)
}

func lowerForStyle(body: *Body, node: NodeId)
{
    let tree      = body.tree()
    let builder   = ref body.builder
    let mark      = openScope(body)
    let condition = tree.child(node, Slot.ForCStyleStmt.Condition)
    let step      = tree.child(node, Slot.ForCStyleStmt.Step)
    let inner     = tree.child(node, Slot.ForCStyleStmt.Body)
    lowerVariables(body, tree.child(node, Slot.ForCStyleStmt.Var))
    var loop  = openLoop(body, node, condition, step, inner)
    let enter = builder.addBlock()
    builder.begin(loop.test)
    discard lowerCondition(body, condition, enter, loop.after)
    builder.begin(enter)
    applyFacts(body, condition, true)
    lowerStatement(body, inner)
    confirmProofs(body, body.jumps.count - 1)
    restoreFacts(body, ref loop.facts)
    for path in body.jumps.back().assumed
    {
        body.checked.add(path)
    }

    beginStep(builder, loop.step)
    lowerStatement(body, step)
    confirmProofs(body, body.jumps.count - 1)
    builder.jump(loop.test)
    closeLoop(body, ref loop)
    closeScope(body, mark)
}

// Reports a loop that names more than an element and its position.
private func rejectNames(body: *Body, names: [..] const u32, node: NodeId)
{
    body.program.reportName(body.unit, .SemaErrForeachTooManyNames, names[2], node, {"value", Format.toString("%", names.count)})
}

func lowerFor(body: *Body, node: NodeId)
{
    let tree  = body.tree()
    let what  = tree.slot(node, 1)
    let names = tree.listOf(node, 0)
    if tree.node(node).modifiers != 0
    {
        discard body.unsupported(node, "a visit chosen by '#'")
        return
    }

    // Only a struct that defines the loop can give more.
    let isMany = names.count > 2
    if isMany and tree.kindOf(what) == .RangeExpr
    {
        rejectNames(body, names, node)
        return
    }

    if tree.kindOf(what) == .RangeExpr
    {
        if names.count == 2
        {
            body.report(.SemaErrTypeNotIndexable, what, {"type", "integer"})
            return
        }

        lowerRange(body, node, names, what)
        return
    }

    let value = evaluate(body, what)
    if value.isError()
    {
        return
    }

    if value.kind == .Type and body.kindOf(value.type) == .Enum
    {
        if isMany
        {
            rejectNames(body, names, node)
            return
        }

        // The values have the type of the enum, whatever the alias that names it.
        lowerElements(body, node, names, enumValues(body, body.program.types.plainOf(value.type)))
        return
    }

    if not value.isValue()
    {
        discard rejectNonValue(body, value, what)
        return
    }

    if visitSpecial(body, node, value)
    {
        return
    }

    if isMany
    {
        rejectNames(body, names, node)
        return
    }

    let kind = body.kindOf(value.type)
    if kind == .CString
    {
        lowerElements(body, node, names, viewCString(body, value, what))
        return
    }

    if kind == .Array or kind == .Slice or kind == .String or kind == .Variadic
    {
        // A value that is null has no element.
        lowerElements(body, node, names, value)
        return
    }

    let told = names.count == 0 ? tellSpecial(body, value, "opCount", what) : Operand.nothing()
    if told.isError()
    {
        return
    }

    if told.isValue()
    {
        lowerCounter(body, node, names, Operand.constant(Native.U64, 0), told, false)
        return
    }

    if kind == .Struct or kind == .Record
    {
        let isTuple = body.typeOf(value.type).flags & .Tuple
        body.report(isTuple ? .SemaErrTypeNotIndexable : .SemaErrTypeNotVisitable, what, {"type", body.program.typeName(value.type)})
        return
    }

    if not TypeTable.isInteger(kind) and kind != .IntegerLiteral
    {
        body.report(.SemaErrInvalidCountofType, what, {"type", body.program.typeName(value.type)})
        return
    }

    if names.count == 2
    {
        body.report(.SemaErrTypeNotIndexable, what, {"type", body.program.typeName(value.type)})
        return
    }

    if value.kind == .Constant and body.program.isNegative(value)
    {
        body.report(.SemaErrCountNegative, what, {"value", body.program.constantText(value)})
        return
    }

    // A literal counts without sign, but a constant with a name has the type that a variable would have.
    let count = body.detach(settle(body, value, what, not hasName(body, what)))
    checkCount(body, count, what)
    lowerCounter(body, node, names, Operand.constant(count.type, 0), count, false)
}

// Tells whether an expression uses the name of something else than a number of elements.
private func hasName(body: *Body, node: NodeId)->bool
{
    let tree = body.tree()
    let kind = tree.kindOf(node)
    if kind == .Identifier
    {
        return true
    }

    if kind == .MemberAccessExpr
    {
        return body.program.names.get(body.nameOf(tree.slot(node, 1))) != "count"
    }

    var children: Array!{NodeId}
    tree.children(node, ref children)
    for child in children where child != 0 and hasName(body, child)
    {
        return true
    }

    return false
}

private func lowerRange(body: *Body, node: NodeId, names: [..] const u32, range: NodeId)
{
    let program     = body.program
    let tree        = body.tree()
    let lowNode     = tree.child(range, Slot.RangeExpr.Low)
    let highNode    = tree.child(range, Slot.RangeExpr.High)
    let isInclusive = tree.node(range).flags & NodeFlag.RangeInclusive != 0
    var left        = body.detach(evaluateValue(body, lowNode))
    var right       = body.detach(evaluateValue(body, highNode))
    if left.isError() or right.isError()
    {
        return
    }

    for side, i in [left, right]
    {
        let kind = body.kindOf(side.type)
        if not TypeTable.isInteger(kind) and not TypeTable.isLiteral(kind) and kind != .Rune
        {
            body.report(.SemaErrInvalidRangeType, i == 0 ? lowNode : highNode, {"type", program.typeName(side.type)})
            return
        }
    }

    if left.type == Native.FloatLiteral or right.type == Native.FloatLiteral
    {
        body.report(.SemaErrInvalidCountofType, range, {"type", "float"})
        return
    }

    let first  = adaptBound(body, left, right, lowNode)
    let second = adaptBound(body, right, first, highNode)
    if first.isError() or second.isError()
    {
        return
    }

    var low  = settle(body, settleBeside(body, first, second, lowNode), lowNode)
    var high = settle(body, settleBeside(body, second, low.isError() ? first : low, highNode), highNode)
    if low.isError() or high.isError()
    {
        return
    }

    let type = promote(program, low.type, high.type)
    if type == Native.Invalid
    {
        discard rejectOperands(body, left, right, range, lowNode, highNode)
        return
    }

    low  = convert(body, low, type, lowNode, {role: .Explicit})
    high = convert(body, high, type, highNode, {role: .Explicit})
    if low.kind == .Constant and high.kind == .Constant
    {
        let order = compareValues(body, .SymGreater, low, high, range, lowNode, highNode)
        if order.isKnown() and order.bits != 0
        {
            body.report(.SemaErrRangeInvalidBounds, range, {"left", program.constantText(low)}, {"right", program.constantText(high)})
            return
        }
    }

    lowerCounter(body, node, names, low, high, isInclusive)
}

// Gives a constant bound without a suffix, the first one before the other, the type of its peer when that holds it.
private func adaptBound(body: *Body, value, peer: Operand, node: NodeId)->Operand
{
    let isBare  = value.kind == .Constant and not (value.flags & .Suffixed) and body.kindOf(value.type) != .Rune
    let isTyped = TypeTable.isInteger(body.kindOf(peer.type)) and body.kindOf(peer.type) != .IntegerLiteral
    if not isBare or not isTyped
    {
        return value
    }

    // A number without a type has no other one to take, so one that does not fit is an error.
    if body.kindOf(value.type) == .IntegerLiteral
    {
        return convert(body, value, peer.type, node)
    }

    // Between types of the same sign, the widest one holds both.
    let isOther = TypeTable.isSigned(body.kindOf(value.type)) != TypeTable.isSigned(body.kindOf(peer.type))
    return isOther and accepts(body.program, value, peer.type, {}) ? convert(body, value, peer.type, node) : value
}

// Lowers a loop over the numbers from `low` to `high`, which have the same type.
private func lowerCounter(body: *Body, node: NodeId, names: [..] const u32, low, high: Operand, includesHigh: bool)
{
    let builder  = ref body.builder
    let kind     = body.kindOf(low.type)
    let type     = body.irType(low.type)
    let isSigned = TypeTable.isSigned(kind)
    let mark     = openScope(body)
    let inner    = body.tree().slot(node, 3)
    let isNamed  = names.count != 0 and names[0] != NoToken
    let name     = isNamed ? body.program.nameOf(body.unit, names[0]) : 0_u32

    // Stopping before the next number is simpler, when there is one and the counter cannot jump over it.
    let highest = maskOf(type) >> (isSigned ? 1 : 0)
    let hasNext = includesHigh and
                  high.kind == .Constant and
                  (high.bits & maskOf(type)) != highest and
                  not (isNamed and changesCounter(body, inner, name))
    let isInclusive = includesHigh and not hasNext
    let last        = hasNext
                      ? builder.constant(type, (high.bits + #wrap 1) & maskOf(type))
                      : body.scalar(body.detach(high))

    // The body can change the counter itself, which then decides the next iteration.
    var held = variableStorage(body, name, low.type)
    held.flags = held.kind == .Value ? OperandFlags.Mutable | .Variable : .Mutable
    body.store(held, low)

    var loop  = openLoop(body, node, body.tree().slot(node, 2), inner)
    let enter = builder.addBlock()
    let below = isSigned ? IrOp.LtS : IrOp.LtU
    let upTo  = isSigned ? IrOp.LeS : IrOp.LeU
    if isInclusive
    {
        // The test after the first one happens before the step, which could pass the last number.
        builder.branch(builder.compare(upTo, type, body.scalar(held), last), loop.test, loop.after)
        builder.begin(loop.test)
    }
    else
    {
        // The body of a loop over no number never runs, and leaves nothing.
        let isEmpty = not hasNext and low.kind == .Constant and high.kind == .Constant and low.bits == high.bits
        builder.begin(loop.test)
        builder.branch(builder.compare(below, type, body.scalar(held), last), isEmpty ? loop.after : enter, loop.after)
        builder.begin(enter)
    }

    if isNamed
    {
        let isGrid = body.gridWidth != NoValue and body.tree().node(node).flags & NodeFlag.LoopPartition != 0
        discard body.declareLocal(name, names[0], isGrid ? gridPoint(body, held) : held)
    }

    lowerInside(body, node, ref loop, false)
    beginStep(builder, loop.step)
    if isInclusive
    {
        let next = builder.addBlock()
        builder.branch(builder.compare(upTo, type, last, body.scalar(held)), loop.after, next)
        beginAfter(builder, next)
    }

    let next = builder.compute(.Add, type, body.scalar(held), builder.constant(type, 1))
    body.store(held, Operand.value(low.type, next))

    builder.jump(loop.test)
    if isInclusive
    {
        beginAfter(builder, enter)
    }

    closeLoop(body, ref loop)
    closeScope(body, mark)
}

private func advance(body: *Body, counter: IrValue, type: IrType)
{
    let builder = ref body.builder
    builder.copyTo(counter, builder.compute(.Add, type, counter, builder.constant(type, 1)))
}

// Returns whether the body of a loop can change the counter called `name`.
private func changesCounter(body: *Body, inner: NodeId, name: NameId)->bool
{
    var written = WrittenPlace{isLoose: true}
    written.names.add(name)
    return changesPlace(body, inner, ref written)
}

// Declares a name of a loop. The body gets its own copy of the counter only when it changes it.
private func declareCounter(body: *Body, names: [..] const u32, place: u64, counter: Operand, inner: NodeId)
{
    if names.count <= place or names[place] == NoToken
    {
        return
    }

    let name = body.program.nameOf(body.unit, names[place])
    var held = counter
    if changesCounter(body, inner, name)
    {
        held = variableStorage(body, name, counter.type)
        body.store(held, counter)
    }

    held.flags = held.kind == .Value ? OperandFlags.Mutable | .Variable : .Mutable
    discard body.declareLocal(name, names[place], held)
}

// Lowers the body of a `for`, and the condition that chooses its iterations.
//
// The condition of a loop over numbers proves nothing to its body.
private func lowerInside(body: *Body, node: NodeId, loop: *const Loop, provesBody: bool)
{
    let tree       = body.tree()
    let constraint = tree.slot(node, 2)
    if constraint != 0
    {
        let chosen = body.builder.addBlock()
        discard lowerCondition(body, constraint, chosen, loop.step)
        body.builder.begin(chosen)
        confirmProofs(body, body.jumps.count - 1)
        if provesBody
        {
            applyFacts(body, constraint, true)
        }
    }

    lowerStatement(body, tree.slot(node, 3))
    confirmProofs(body, body.jumps.count - 1)
}

// Remembers what the `where` of a loop proves. It stays unknown to the facts, so the code can assert it again.
func applyWhere(body: *Body, constraint: NodeId)
{
    let known = saveFacts(body)
    applyFacts(body, constraint, true)
    for path in body.checked where not known.contains(path) and not body.doubted.contains(path)
    {
        body.doubted.add(path)
    }
}

// Returns an array with every value of an enum.
private func enumValues(body: *Body, type: TypeId)->Operand
{
    let program = body.program
    completeType(program, type)
    let layout = deref program.types.enumOf(type)
    let size   = program.types.sizeOf(type)
    let offset = program.addData(size * layout.memberCount, Math.max(size, 1))
    for i in layout.memberCount
    {
        body.storeData(offset + i * size, memberValue(type, ref program.types.members[layout.firstMember + i]))
    }

    return Operand.data(program.types.arrayOf(type, layout.memberCount), offset)
}

// Lowers a loop over the elements of an array, of a slice or of a string.
private func lowerElements(body: *Body, node: NodeId, names: [..] const u32, value: Operand)
{
    let builder   = ref body.builder
    let types     = ref body.program.types
    let isJoined  = types.get(value.type).flags & .Joined
    let record    = deref types.get(isJoined ? types.flatten(value.type) : value.type)
    let inner     = body.tree().slot(node, 3)
    let flags     = body.tree().kindOf(node) == .ForeachStmt ? body.tree().node(node).flags : 0_u8
    let element   = sequenceElement(body, record)
    let size      = body.sizeOf(element)
    let mark      = openScope(body)
    let isArray   = record.kind == .Array
    let isMutable = isArray
                    ? cast(bool, value.flags & .Mutable) and not (record.flags & .Const)
                    : record.kind == .Slice and not (record.flags & .Const)
    var first, count: IrValue
    if isArray
    {
        first = builder.compute(.Copy, .I64, body.addressOf(value))
        count = builder.constant(.I64, record.count)
    }
    else
    {
        let held = body.detach(value)
        first = body.pair(held).first
        count = body.pair(held).second
    }

    let index = builder.newValue(.I64)
    builder.copyTo(index, builder.constant(.I64, 0))
    var loop  = openLoop(body, node, body.tree().slot(node, 2), inner)
    let enter = builder.addBlock()
    builder.begin(loop.test)
    builder.branch(builder.compare(.LtU, .I64, index, count), enter, loop.after)
    builder.begin(enter)
    if names.count != 0 and names[0] != NoToken and flags & NodeFlag.LoopIndexOnly == 0
    {
        let distance = size == 1 ? index : builder.compute(.Mul, .I64, index, builder.constant(.I64, size))
        let address  = builder.markElement(builder.compute(.Add, .I64, first, distance), record.kind == .Array ? record.count : 0, size)
        let kind     = types.kindOf(element)
        let byRef    = flags & NodeFlag.LoopByAddress != 0
        let name     = body.program.nameOf(body.unit, names[0])

        // The elements that are structs are not copied: the name is their address.
        if byRef or kind == .Struct or kind == .Record
        {
            let type = types.pointerTo(element, byRef and isMutable ? .Zero : .Const)
            var held = variableStorage(body, name, type)
            body.store(held, Operand.value(type, address))
            held.flags = .Let
            discard body.declareLocal(name, names[0], held)
        }
        else
        {
            var held = variableStorage(body, name, element)
            body.store(held, Operand.place(element, address))
            held.flags = held.kind == .Value ? OperandFlags.Mutable | .Variable : .Mutable
            discard body.declareLocal(name, names[0], held)
        }

        if body.locals.back().value.kind == .Value
        {
            nameLocal(body)
        }
    }

    var place   = Operand.value(Native.U64, index)
    let indexer = isArray ? types.get(value.type).index : 0_u32
    if indexer != 0
    {
        // The values of an enum index this array.
        let stored = body.irType(indexer)
        place = Operand.value(indexer, stored == .I64 ? index : builder.compute(.Truncate, stored, index))
    }

    declareCounter(body, names, 1, place, inner)
    lowerInside(body, node, ref loop, true)
    beginStep(builder, loop.step)
    advance(body, index, .I64)
    builder.jump(loop.test)
    closeLoop(body, ref loop)
    closeScope(body, mark)
}
