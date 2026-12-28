#global internal
#global namespace Semantic

using Core

// The parser wraps the actual iteration in a one-loop range closure. Check that the only
// write is to the element of this iteration. No expression is evaluated again here.
func lowerDeviceRange(body: *Body, node, lambda: NodeId, low, high, capture: Operand)
{
    let program  = body.program
    let tree     = body.tree()
    let captures = tree.childList(lambda, Slot.ClosureExpr.Captures)
    if captures.count != 1 or
       tree.node(captures[0]).flags != NodeFlag.CaptureAddress or
       tree.child(captures[0], Slot.ClosureArgument.Alias) != NoToken or
       tree.kindOf(tree.child(captures[0], Slot.ClosureArgument.Value)) != .Identifier or
       capture.kind != .Place or
       body.typeOf(capture.type).kind != .Array or
       body.typeOf(capture.type).element != Native.U32
    {
        discard body.rejectToken(.SemaErrParallelGpu, node, {"what", "one mutable u32 array captured by reference"})
        return
    }

    let block  = tree.child(lambda, Slot.ClosureExpr.Body)
    let loop   = tree.childList(block, Slot.EmbeddedBlock.Children)[0]
    let names  = tree.childList(loop, Slot.ForStmt.Names)
    let inner  = tree.child(loop, Slot.ForStmt.Body)
    let stores = tree.childList(inner, Slot.EmbeddedBlock.Children)
    let target = tree.child(captures[0], Slot.ClosureArgument.Value)
    let name   = program.nameOf(body.unit, tree.node(target).token)
    var base, factor: Operand
    if names.count != 1 or
       stores.count != 1 or
       not matchFill(body, stores[0], name, program.nameOf(body.unit, names[0]), ref base, ref factor)
    {
        discard body.reject(.SemaErrParallelGpu, inner, {"what", "one assignment 'a[i] = base + factor * cast(u32, i)' with u32 integer literals"})
        return
    }

    let values = convert(body, capture, program.types.sliceOf(Native.U32), target)
    if values.isError()
    {
        return
    }

    discard loadContext(program)
    let symbol = program.find(runtimeScope(program), program.names.intern("__parallelFill"))
    if symbol == 0
    {
        discard body.rejectToken(.SemaErrParallelGpu, node, {"what", "a runtime with device range support"})
        return
    }

    let index = program.symbols[symbol].index
    resolveSignature(program, index)
    let inclusive = Operand.constant(Native.Bool, tree.node(node).flags & NodeFlag.ParallelInclusive != 0 ? 1 : 0)
    discard emitCall(body, .Call, targetOf(program, index), [values, low, high, base, factor, inclusive], Native.Void, {}, node, errorState(body))
}

private func matchFill(body: *Body, store: NodeId, target, index: NameId, base, factor: *Operand)->bool
{
    let tree = body.tree()
    if tree.kindOf(store) != .AssignStmt or
       body.operatorOf(store) != .SymEqual or
       tree.node(store).modifiers != 0
    {
        return false
    }

    let left = tree.child(store, Slot.AssignStmt.Left)
    let sum  = tree.child(store, Slot.AssignStmt.Right)
    if tree.kindOf(left) != .IndexExpr or
       not named(body, tree.child(left, Slot.IndexExpr.Value), target) or
       not named(body, tree.child(left, Slot.IndexExpr.Index), index) or
       tree.kindOf(sum) != .BinaryExpr or
       body.operatorOf(sum) != .SymPlus or
       tree.node(sum).modifiers != 0
    {
        return false
    }

    let product = tree.child(sum, Slot.BinaryExpr.Right)
    if tree.kindOf(product) != .BinaryExpr or
       body.operatorOf(product) != .SymAsterisk or
       tree.node(product).modifiers != 0
    {
        return false
    }

    let converted = tree.child(product, Slot.BinaryExpr.Right)
    if tree.kindOf(converted) != .CastExpr or tree.node(converted).modifiers != 0
    {
        return false
    }

    let type = tree.child(converted, Slot.CastExpr.Type)
    return tree.kindOf(type) == .BuiltinType and
           body.operatorOf(type) == .TypeU32 and
           named(body, tree.child(converted, Slot.CastExpr.Value), index) and
           coefficient(body, tree.child(sum, Slot.BinaryExpr.Left), base) and
           coefficient(body, tree.child(product, Slot.BinaryExpr.Left), factor)
}

private func named(body: *Body, node: NodeId, name: NameId)->bool
{
    let tree = body.tree()
    return tree.kindOf(node) == .Identifier and body.program.nameOf(body.unit, tree.node(node).token) == name
}

private func coefficient(body: *Body, node: NodeId, value: *Operand)->bool
{
    let tree = body.tree()
    var number: WideInteger
    if tree.kindOf(node) != .IntegerLiteral or
       not parseInteger(body.program.tokenText(body.unit, tree.node(node).token), ref number) or
       not number.fits(.U32)
    {
        return false
    }

    deref value = Operand.constant(Native.U32, number.magnitude)
    return true
}
