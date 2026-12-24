#global internal
#global namespace Semantic

using Core

// Shares the range between threads, as the runtime does. What an interpreter runs has one thread.
private const RangeText = """
func __parallelRange(begin, end: u64, body: func||(u64, u64))
{
    if Swag.__isInterpreted == 0 { Swag.__parallelRange(begin, end, body) }
    else if begin < end { body(begin, end) }
}

func __parallelRangeFallible(begin, end: u64, body: func||(u64, u64) fail) fail
{
    if Swag.__isInterpreted == 0 { try Swag.__parallelRangeFallible(begin, end, body) }
    else if begin < end { try body(begin, end) }
}
"""

// Lowers a `parallel for`. The parser has made its body a closure that runs the iterations between two bounds.
func lowerParallelFor(body: *Body, node: NodeId)
{
    let tree       = body.tree()
    let program    = body.program
    let flags      = tree.node(node).flags
    let isFallible = flags & NodeFlag.ParallelFallible != 0
    let lowNode    = tree.child(node, Slot.ParallelForStmt.Low)
    let low        = lowNode == 0 ? Operand.constant(Native.U64, 0) : bound(body, lowNode)
    var high       = bound(body, tree.child(node, Slot.ParallelForStmt.High))
    let closure    = evaluateValue(body, tree.child(node, Slot.ParallelForStmt.Closure))
    if low.isError() or high.isError() or closure.isError()
    {
        return
    }

    if flags & NodeFlag.ParallelInclusive != 0
    {
        high = Operand.value(Native.U64, body.builder.compute(.Add, .I64, body.scalar(high), body.builder.constant(.I64, 1)))
    }

    let index = runtimeOr(program, ref program.library.rangeScope, "parallel", RangeText, isFallible ? "__parallelRangeFallible" : "__parallelRange")
    noteInterpreted(program)
    let state = isFallible ? errorState(body) : NoValue
    discard emitCall(body, .Call, targetOf(program, index), [low, high, closure], Native.Void, {}, node, state)
}

// Returns a bound of the range, kept from what the code after it changes.
private func bound(body: *Body, node: NodeId)->Operand
{
    return body.detach(convert(body, evaluateValue(body, node), Native.U64, node))
}

// Tells whether a function is the body of a `parallel for`.
func isPartition(body: *Body)->bool
{
    if body.function == NoValue
    {
        return false
    }

    let info = deref body.program.function(body.function)
    let tree = body.program.treeOf(info.unit)
    return tree.kindOf(info.node) == .ClosureExpr and tree.node(info.node).flags & NodeFlag.FuncParallelBody != 0
}
