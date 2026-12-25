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
        discard mover.run(function, [], ref graph)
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
