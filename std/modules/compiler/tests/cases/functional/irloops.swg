#global internal

using Core

// What else the loop does with the operands of a test that never changes.
private enum Operand
{
    Constant     // The limit is a constant
    Used         // The loop reads both
    Alone        // Nothing else reads them
    Twice        // The loop also adds the truth value
}

// Writes `loop { if a < b { sum /= i | 1 }; ... }`, where `a` and `b` do not change.
private func buildTest(module: *IrModule, operand: Operand)
{
    var b     = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
    let sum   = b.value(.I64)
    let index = b.value(.I64)
    b.copy(sum, 2)
    b.copy(index, b.integer(.I64, 0))
    let left  = b.op(.Xor, .I64, 0, 3)
    let right = operand == .Constant ? b.integer(.I64, 7) : b.op(.Xor, .I64, 1, 3)
    let loop  = b.addBlock()
    let side  = b.addBlock()
    let join  = b.addBlock()
    let end   = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let test = b.op(.LtS, .I64, left, right)
    b.branch(test, side, join)
    b.begin(side)

    // A division keeps the branch from becoming a selection.
    b.copy(sum, b.op(.DivU, .I64, sum, b.op(.Or, .I64, index, b.integer(.I64, 1))))
    b.jump(join)
    b.begin(join)
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 7)), index))
    if operand == .Used
    {
        b.copy(sum, b.op(.Xor, .I64, b.op(.Add, .I64, sum, left), b.op(.Mul, .I64, right, index)))
    }
    else if operand == .Twice
    {
        b.copy(sum, b.op(.Add, .I64, sum, b.op(.ExtendU, .I64, test)))
    }

    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 50)), loop, end)
    b.begin(end)
    b.ret(sum)
}

// A test stays in the loop when its result would hold one more register before it.
#test
{
    for operand in Operand
    {
        var module: IrModule
        buildTest(ref module, operand)
        Swag.require(checkModule(ref module), Format.toString("%", operand).toString())
        let function = ref module.functions[0]
        var graph: FlowGraph
        graph.build(function)
        graph.findLoops()
        var mover: LoopInvariantMover
        discard mover.run(function, ref graph)
        graph.forgetValues()
        graph.build(function)
        graph.findLoops()
        var isInLoop: bool
        for ref block, i in function.blocks where graph.loopOf[i] != NoValue
        {
            for at in block.first until block.first + block.count where function.code[at].op == .LtS
            {
                isInLoop = true
            }
        }

        Swag.require(isInLoop == (operand == .Constant or operand == .Used), Format.toString("%", operand).toString())
    }
}

// Writes a loop whose turns stop early for the elements that are not `wanted`. `kind` is what makes the difference.
private func addFilter(module: *IrModule, kind: u32)
{
    var b       = IrWriter.start(module, "filter", .I64, [.I64, .I64, .I64, .I64])
    let sum     = b.value(.I64)
    let counter = b.value(.I64)
    let table   = b.op(.SlotAddress, .I64, b.slot(8 * 8))
    for i in 8_u32
    {
        b.store(.I64, table, b.op(.ShrU, .I64, i & 1 ? 0 : 1, b.integer(.I64, i * 7)), i * 8)
    }

    b.copy(sum, 0)
    b.copy(counter, b.integer(.I64, 0))
    let turn  = b.addBlock()
    let work  = b.addBlock()
    let latch = b.addBlock()
    let last  = b.addBlock()
    b.jump(turn)
    b.begin(turn)
    let value = b.op(.Load, .I64, b.op(.Add, .I64, table, b.op(.Shl, .I64, counter, b.integer(.I64, 3))))
    let test  = b.op(.Eq, .I64, b.op(.And, .I64, value, b.integer(.I64, 1)), b.integer(.I64, 0))
    b.branch(test, latch, work)
    b.begin(work)
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), value))
    b.jump(latch)
    b.begin(latch)
    if kind == 1
    {
        // The end of a turn does something.
        b.store(.I64, table, sum, 56)
    }

    let grown  = b.op(.Add, .I64, counter, b.integer(.I64, 1))
    let isMore = b.op(.LtS, .I64, grown, b.integer(.I64, 8))
    b.copy(counter, grown)
    b.branch(isMore, turn, last)
    b.begin(last)

    // What the end of a turn computes can be read after the loop.
    b.ret(kind == 2 ? b.op(.Add, .I64, sum, b.op(.Mul, .I64, grown, b.op(.ExtendU, .I64, isMore))) : sum)
}

// A turn that stops early finds the end of the turns just before their start.
#test
{
    for kind in 3_u32
    {
        var module: IrModule
        addFilter(ref module, kind)
        Swag.require(verifyModule(ref module).isValid())
        var source = module
        let values = module.functions[0].values.count
        copyLatches(ref module, 1)
        let function = ref module.functions[0]
        Swag.require(verifyModule(ref module).isValid() and function.blocks.count == source.functions[0].blocks.count + (kind == 1 ? 0_u64 : 1))
        Swag.require(kind == 1 or function.values.count == values + (kind == 0 ? 4_u64 : 2), Format.toString("% values, kind %", function.values.count - values, kind).toString())
        Swag.require(checkModule(ref module, ref source))
    }
}
