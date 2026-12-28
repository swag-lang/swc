#global internal
#global namespace Semantic

using Core

// Shares the range between threads, as the runtime does. What an interpreter runs has one thread, and the same allocator as
// a turn has there.
private const RangeText = """

    func __parallelRange(begin, end: u64, body: func||(u64, u64))
    {
    if Swag.__isInterpreted == 0 { Swag.__parallelRange(begin, end, body) }
    else if begin < end { let last = __rangeAllocator(null); body(begin, end); discard __rangeAllocator(last) }
    }

    func __parallelRangeFallible(begin, end: u64, body: func||(u64, u64) fail) fail
    {
    if Swag.__isInterpreted == 0 { try Swag.__parallelRangeFallible(begin, end, body) }
    else if begin < end { let last = __rangeAllocator(null); defer discard __rangeAllocator(last); try body(begin, end) }
    }

    func __rangeAllocator(wanted: maybe Swag.IAllocator)->maybe Swag.IAllocator
    {
    let context  = Swag.getContext()
    let previous = context.allocator
    context.allocator = wanted orelse context.defaultAllocator
    return previous
    }

    """

// Lowers a `parallel for`. The parser has made its body a closure that runs the iterations between two bounds.
func lowerParallelFor(body: *Body, node: NodeId)
{
    let tree          = body.tree()
    let program       = body.program
    let flags         = tree.node(node).flags
    let isFallible    = flags & NodeFlag.ParallelFallible != 0
    let lowNode       = tree.child(node, Slot.ParallelForStmt.Low)
    let low           = lowNode == 0 ? Operand.constant(Native.U64, 0) : bound(body, lowNode)
    let upper         = tree.child(node, Slot.ParallelForStmt.High)
    let domain        = evaluateValue(body, upper)
    let lambda        = tree.child(node, Slot.ParallelForStmt.Closure)
    var width, height = NoValue
    var high: Operand
    if lowNode == 0 and not domain.isError() and isGrid2(program, domain.type)
    {
        // Snapshot both extents before evaluating captures. The product of two u32 fits in u64.
        let address = body.addressOf(domain)
        width  = body.builder.load(.I32, address)
        height = body.builder.load(.I32, address, 4)
        let columns = body.builder.compute(.ExtendU, .I64, width)
        let rows    = body.builder.compute(.ExtendU, .I64, height)
        high = Operand.value(Native.U64, body.builder.compute(.Mul, .I64, columns, rows))
    }
    else
    {
        high = body.detach(convert(body, domain, Native.U64, upper))
    }

    if flags & NodeFlag.ParallelGpu != 0
    {
        if not isFallible
        {
            discard body.rejectToken(.SemaErrFallibleCallRequiresHandler, node, {"sym", "parallel for #gpu"})
            return
        }

        // Check the ordinary body even though the device runs a specialized kernel.
        var captures: Array!{Operand}
        let closure = evaluateLambda(body, lambda, Native.Invalid, ref captures, width)
        if not low.isError() and not high.isError() and not closure.isError()
        {
            // The final anonymous field carries the width for the CPU partition only.
            if width != NoValue
            {
                discard captures.popBack()
            }

            lowerDeviceRange(body, node, lambda, low, high, captures.toSlice(), width, height)
        }

        return
    }

    let closure = width == NoValue ? evaluateValue(body, lambda) : evaluateLambda(body, lambda, Native.Invalid, gridWidth: width)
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

// Only the runtime domain carries this contract, including through a type alias.
private func isGrid2(program: *Program, type: TypeId)->bool
{
    if program.types.kindOf(type) != .Struct
    {
        return false
    }

    let symbol = program.types.structOf(type).symbol
    return symbol != 0 and
           moduleOf(program, program.symbols[symbol].unit) == RuntimeModule and
           program.symbols[symbol].parent == runtimeScope(program) and
           program.names.get(program.symbols[symbol].name) == "Grid2"
}

// Every non-empty partition has a positive width. Its counter is already the absolute
// row-major index, independent of how the scheduler splits the range.
func gridPoint(body: *Body, counter: Operand)->Operand
{
    let builder = ref body.builder
    let type    = runtimeType(body.program, "GridIndex2")
    var point   = body.addStorage(type)
    let index   = body.scalar(counter)
    let x       = builder.compute(.RemU, .I64, index, body.gridWidth)
    let y       = builder.compute(.DivU, .I64, index, body.gridWidth)
    builder.store(.I32, point.first, point.bits, builder.compute(.Truncate, .I32, x))
    builder.store(.I32, point.first, point.bits + 4, builder.compute(.Truncate, .I32, y))
    builder.store(.I64, point.first, point.bits + 8, index)
    body.gridPoint   = point.first
    body.gridCounter = index
    point.flags      = .Let
    return point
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

// Checks that the executor that a strict source gives to `submit` runs: the task would run here, beside what is bound to it.
func requireStarted(body: *Body, value: Operand, param: *const Parameter, index: u32, node: NodeId)
{
    let program = body.program
    let symbol  = program.function(index).symbol
    if symbol == 0 or
       body.builder.isDead or
       body.kindOf(param.type) != .Pointer or
       not isExecutor(program, program.types.get(program.types.plainOf(param.type)).element) or
       program.names.get(program.symbols[symbol].name) != "submit" or
       moduleOf(program, program.function(index).unit) != RuntimeModule
    {
        return
    }

    var name = textOnLine(program, body.unit, node)
    name = Utf8.startsWith(name, "ref ") ? name[4 until name.count] : name
    let message = program.stringOperand(Format.toString("executor '%' is not started", name).toString())
    let place   = tokenLocation(program, body.unit, body.tree().node(node).token, "")
    discard callLibrary(body, "__requireStarted", [value, message, place], node)
}
