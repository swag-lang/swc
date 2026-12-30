#global internal
#global namespace Semantic

// The storage of a `late` field or variable starts with a null address, which its type does not accept.
//
// Its place has the type `maybe T` and the flag [[Compiler.Semantic.OperandFlags.Late]] while an
// assignment, a `ref` or a comparison with null uses it. Any other use reads it, and checks it first.

// Returns a value that what follows reads, after a test when it can be null.
func requireValue(body: *Body, value: Operand, node: NodeId)->Operand
    where ends body.builder.guards
    where ends body.builder.marks.counts
    where ends body.builder.marks.ranges
    where ends body.builder.target.code
    where ends body.builder.target.values
{
    let isKnown = value.flags & .Checked != .Zero or not body.program.types.allowsNull(value.type)
    if isKnown or body.isLooking or not body.has(.Null)
    {
        return value
    }

    let held = body.detach(value)
    body.locate(node)
    body.builder.trapWhen(body.scalar(invert(body, testNonZero(body, held))), .NullAddress)
    return held
}

// Returns the value a `late` place holds, which the code checks. Any other operand is returned as it is.
func readLate(body: *Body, value: Operand, node: NodeId)->Operand
{
    if not (value.flags & .Late) or node != 0 and body.slotNode == node
    {
        return value
    }

    let isKnown = value.kind == .Data or value.flags & .Checked != .Zero
    var result  = value
    result.type  = body.program.types.withoutFlags(value.type, .Maybe)
    result.flags &= ~OperandFlags.Late
    if isKnown or body.isLooking or not body.has(.Null)
    {
        return result
    }

    if node != 0
    {
        body.locate(node)
    }

    body.builder.trapWhen(body.scalar(invert(body, testNonZero(body, value))), .NullAddress)
    if node != 0
    {
        // What follows is only reached when the value was there.
        addFact(body, node)
    }

    return result
}

// Evaluates an expression for its place, without reading what a `late` one holds.
//
// `isWritten` asks an element for its place, instead of its value.
func evaluateSlot(body: *Body, node: NodeId, isWritten = true)->Operand
{
    let outer = body.slotNode
    body.slotNode = insideParens(body.tree(), node)
    let value = isWritten ? evaluatePlace(body, node) : evaluate(body, node)
    body.slotNode = outer
    return value
}

// Returns the variable that an expression names, itself or one of its fields, or zero.
func localWithFields(body: *Body, node: NodeId)->u32
{
    let tree = body.tree()
    var root = node
    while tree.kindOf(root) == .MemberAccessExpr or tree.kindOf(root) == .ParenExpr
    {
        root = tree.slot(root, 0)
    }

    return tree.kindOf(root) == .Identifier ? body.findLocal(body.nameOf(root)) : 0
}

// Gives a `late` place the type of what can be written there, which is null only when `isReleased`.
func openSlot(body: *Body, value: Operand, node: NodeId, isReleased = false)->Operand
    where ends any Program.types
{
    if not (value.flags & .Late)
    {
        return value
    }

    let local = localWithFields(body, node)
    if local != 0
    {
        body.locals[local - 1].isFresh = false
    }

    var result = value
    result.type = isReleased ? value.type : body.program.types.withoutFlags(value.type, .Maybe)
    return result
}

// Returns whether an expression names a `late` place.
func isLateSlot(body: *Body, node: NodeId)->bool
{
    switch body.tree().kindOf(node)
    {
    case .Identifier, .MemberAccessExpr, .AutoMemberAccessExpr, .ParenExpr:
        let mark  = body.builder.mark()
        let ends  = body.defers.count
        let facts = saveFacts(body)
        let value = evaluateSlot(body, node, false)
        body.builder.rewind(mark)
        body.defers.resize(ends)
        restoreFacts(body, ref facts)
        return value.flags & .Late != .Zero

    default:
        return false
    }
}
