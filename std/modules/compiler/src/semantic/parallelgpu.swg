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
    if names.count != 1 or
       stores.count != 1 or
       not writesElement(body, stores[0], name, program.nameOf(body.unit, names[0]))
    {
        discard body.reject(.SemaErrParallelGpu, inner, {"what", "one assignment to the captured array at the loop index"})
        return
    }

    // The shared affine shader can check its result against the actual end at run time.
    var base, factor: Operand
    let iteration = program.nameOf(body.unit, names[0])
    let affine    = matchFill(body, stores[0], iteration, ref base, ref factor)
    let values    = convert(body, capture, program.types.sliceOf(Native.U32), target)
    if values.isError()
    {
        return
    }

    discard loadContext(program)
    let symbol = program.find(runtimeScope(program), program.names.intern(affine ? "__parallelFill" : "__parallelKernel"))
    if symbol == 0
    {
        discard body.rejectToken(.SemaErrParallelGpu, node, {"what", "a runtime with device range support"})
        return
    }

    let index = program.symbols[symbol].index
    resolveSignature(program, index)
    let inclusive = Operand.constant(Native.Bool, tree.node(node).flags & NodeFlag.ParallelInclusive != 0 ? 1 : 0)
    if affine
    {
        discard emitCall(body, .Call, targetOf(program, index), [values, low, high, base, factor, inclusive], Native.Void, {}, node, errorState(body))
        return
    }

    let expression = tree.child(stores[0], Slot.AssignStmt.Right)
    let shader     = rangeKernel(body, expression, iteration, body.typeOf(capture.type).count)
    if not shader.isError()
    {
        discard emitCall(body, .Call, targetOf(program, index), [shader, values, low, high, inclusive], Native.Void, {}, node, errorState(body))
    }
}

private func writesElement(body: *Body, store: NodeId, target, index: NameId)->bool
{
    let tree = body.tree()
    if tree.kindOf(store) != .AssignStmt or
       body.operatorOf(store) != .SymEqual or
       tree.node(store).modifiers != 0
    {
        return false
    }

    let left = tree.child(store, Slot.AssignStmt.Left)
    return tree.kindOf(left) == .IndexExpr and
           named(body, tree.child(left, Slot.IndexExpr.Value), target) and
           named(body, tree.child(left, Slot.IndexExpr.Index), index)
}

private func matchFill(body: *Body, store: NodeId, index: NameId, base, factor: *Operand)->bool
{
    let tree = body.tree()
    let sum  = tree.child(store, Slot.AssignStmt.Right)
    if tree.kindOf(sum) != .BinaryExpr or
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
    let tree    = body.tree()
    var literal = node
    if tree.kindOf(node) == .SuffixLiteral
    {
        let type = tree.child(node, Slot.SuffixLiteral.Suffix)
        if tree.kindOf(type) != .BuiltinType or body.operatorOf(type) != .TypeU32
        {
            return false
        }

        literal = tree.child(node, Slot.SuffixLiteral.Literal)
    }

    var number: WideInteger
    let kind = tree.kindOf(literal)
    if (kind != .IntegerLiteral and kind != .HexaLiteral and kind != .BinaryLiteral) or
       not parseInteger(body.program.tokenText(body.unit, tree.node(literal).token), ref number) or
       not number.fits(.U32)
    {
        return false
    }

    deref value = Operand.constant(Native.U32, number.magnitude)
    return true
}

// Generate a real shader entry point over the runtime's sliced output view. The extra lanes
// of the final workgroup never compute an address or run the user's arithmetic.
private func rangeKernel(body: *Body, node: NodeId, index: NameId, count: u64)->Operand
{
    var module = IrModule{arch: .SpirV}
    let device = ref module.device
    device.layouts.add(IrLayout{kind: .Scalar, type: .I32, size: 4})
    device.layouts.add(IrLayout{kind: .Structure, size: 12, count: 3, name: "ParallelKernelPush"})
    device.members.add(IrLayoutMember{"values", 0, 0})
    device.members.add(IrLayoutMember{"count", 4, 0})
    device.members.add(IrLayoutMember{"first", 8, 0})
    device.resources.add(IrResource{kind: .Buffer, set: 0, binding: 2, layout: 0})
    var shader = IrShader{stage: .Compute, workgroup: [64, 1, 1]}
    shader.parameters.add(IrShaderParameter{.Constants, 1, 0})
    device.shaders.add(#move shader)

    var builder: FunctionBuilder
    builder.start(Format.toString("__parallel_%_%_%", body.unit, node, body.program.shaderCode.count), .Void)
    let push = builder.newValue(.I64)
    builder.target.paramCount = 1
    let ids = builder.newValue(.I32x3)
    builder.emit({op: .Compute, type: .I32x3, dst: ids, a: NoValue, detail: cast(u8, IrDeviceCall.GlobalInvocationId)})
    let x = builder.newValue(.I32)
    builder.emit({op: .Extract, type: .I32, dst: x, a: ids, b: NoValue})
    let run  = builder.addBlock()
    let done = builder.addBlock()
    builder.branch(builder.compare(.LtU, .I32, x, builder.load(.I32, push, 4)), run, done)
    builder.begin(run)

    // The host checked that first + count - 1 fits in a u32.
    let id       = builder.compute(.Add, .I32, builder.load(.I32, push, 8), x)
    let last     = Math.min(count == 0 ? 0_u64 : count - 1, cast(u64, Swag.U32.Max))
    let computed = kernelValue(body, ref builder, node, index, id, last, 0)
    if computed.value == NoValue
    {
        return Operand.error()
    }

    let table   = builder.load(.I32, push)
    let address = builder.newValue(.I64)
    builder.emit({op: .ResourceAddress, type: .I64, dst: address, a: table, b: NoValue})
    let offset = builder.compute(.Mul, .I64, builder.compute(.ExtendU, .I64, x), builder.constant(.I64, 4))
    builder.store(.I32, builder.compute(.Add, .I64, address, offset), 0, computed.value)
    builder.begin(done)
    builder.leave()
    builder.finish()
    module.functions.add(#move builder.target)
    return kernelRecord(body, node, ref module)
}

// A typed u32 computation, with a conservative upper bound for every legal iteration.
// A literal can be combined with the index or a computation that depends on it.
private struct KernelValue
{
    value:   IrValue = NoValue
    limit:   u64
    literal: bool
}

private func kernelValue(body: *Body, builder: *FunctionBuilder, node: NodeId, index: NameId, id: IrValue, last: u64, depth: u32)->KernelValue
{
    let tree = body.tree()
    if depth >= 64
    {
        return refuseKernel(body, node, "an expression with at most 64 levels")
    }

    var literal: Operand
    if coefficient(body, node, ref literal)
    {
        return {builder.constant(.I32, literal.bits), literal.bits, true}
    }

    if tree.kindOf(node) == .ParenExpr
    {
        return kernelValue(body, builder, tree.child(node, Slot.ParenExpr.Value), index, id, last, depth + 1)
    }

    if tree.kindOf(node) == .CastExpr and tree.node(node).modifiers == 0
    {
        let type = tree.child(node, Slot.CastExpr.Type)
        if tree.kindOf(type) == .BuiltinType and
           body.operatorOf(type) == .TypeU32 and
           named(body, tree.child(node, Slot.CastExpr.Value), index)
        {
            return {id, last}
        }
    }

    let modifiers = tree.node(node).modifiers
    if tree.kindOf(node) != .BinaryExpr or (modifiers != 0 and modifiers != NodeModifier.Wrap)
    {
        return refuseKernel(body, node, "a u32 literal, the loop index cast to u32 or a supported arithmetic expression")
    }

    let a = kernelValue(body, builder, tree.child(node, Slot.BinaryExpr.Left), index, id, last, depth + 1)
    if a.value == NoValue
    {
        return {}
    }

    let b = kernelValue(body, builder, tree.child(node, Slot.BinaryExpr.Right), index, id, last, depth + 1)
    if b.value == NoValue
    {
        return {}
    }

    if a.literal and b.literal
    {
        return refuseKernel(body, node, "a single literal for a constant subexpression")
    }

    // The host checked the operations and the runtime checks that the absolute index
    // fits in the array. Only remove overflow checks proved redundant over that whole array.
    const Max = cast(u64, Swag.U32.Max)
    var limit = Max
    var op: IrOp
    switch body.operatorOf(node)
    {
    case .SymPlus:
        op    = .Add
        limit = a.limit + b.limit

    case .SymAsterisk:
        op    = .Mul
        limit = a.limit * b.limit

    case .SymMinus:
        op = .Sub
        if not (a.literal and a.limit >= b.limit) and not (b.literal and b.limit == 0)
        {
            limit = Max + 1
        }

    case .SymSlash, .SymPercent:
        if not b.literal or b.limit == 0
        {
            return refuseKernel(body, node, "a positive literal divisor")
        }

        op    = body.operatorOf(node) == .SymSlash ? .DivU : .RemU
        limit = op == .DivU ? a.limit / b.limit : b.limit - 1

    case .SymAmpersand:
        op    = .And
        limit = Math.min(a.limit, b.limit)

    case .SymPipe:
        op = .Or

    case .SymCircumflex:
        op = .Xor

    case .SymGreaterGreater:
        if not b.literal or b.limit >= 32
        {
            return refuseKernel(body, node, "a literal shift count below 32")
        }

        op    = .ShrU
        limit = a.limit >> b.limit

    default:
        return refuseKernel(body, node, "a supported u32 arithmetic or bitwise operator")
    }

    if limit > Max and modifiers != NodeModifier.Wrap
    {
        return refuseKernel(body, node, "arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator")
    }

    return {builder.compute(op, .I32, a.value, b.value), Math.min(limit, Max)}
}

private func refuseKernel(body: *Body, node: NodeId, what: string)->KernelValue
{
    discard body.reject(.SemaErrParallelGpu, node, {"what", what})
    return {}
}
