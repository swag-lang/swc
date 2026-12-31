#global #[Swag.StrictSafety]
#global private

using Core

// Tells whether `block` is on every path from the entry to `target`, by searching for one without it.
private func mustCross(function: *IrFunction, block, target: u32)->bool
{
    if block == target or block == 0
    {
        return true
    }

    var seen: Array!{bool}
    var work: Array!{u32}
    seen.resize(function.blocks.count)
    work.add(0)
    seen[0] = true
    while work.count != 0
    {
        let at = work.popBack()
        if at == target
        {
            return false
        }

        let next = successorsOf(function.terminatorOf(at))
        for successor in [next.first, next.second] where successor != NoValue and successor != block
        {
            if not seen[successor]
            {
                seen[successor] = true
                work.add(successor)
            }
        }
    }

    return true
}

// Adds a function of random jumps, in any shape.
private func addRandomGraph(module: *IrModule, dice: *IrDice)
{
    var b     = IrWriter.start(module, "graph", .Void, [.I8])
    let count = 2 + dice.below(14)
    for _ in count - 1
    {
        discard b.addBlock()
    }

    for i in count
    {
        b.begin(i)
        switch dice.below(8)
        {
        case 0:    b.retVoid()
        case 1, 2: b.jump(dice.below(count))
        default:   b.branch(0, dice.below(count), dice.below(count))
        }
    }
}

#test
{
    // Dominators and predecessors of random graphs, checked by exploring the paths.
    var dice = IrDice{42}
    var graph:      FlowGraph
    var simplifier: CfgSimplifier
    for _ in 300
    {
        var module: IrModule
        addRandomGraph(ref module, ref dice)
        let function = ref module.functions[0]
        discard simplifier.run(function)
        Swag.require(verifyModule(ref module).isValid())
        graph.build(function)
        graph.findLoops()
        Swag.require(graph.order.count == function.blocks.count)
        Swag.require(graph.predecessorsOf(0).count == 0)
        for i in cast(u32, function.blocks.count)
        {
            for j in cast(u32, function.blocks.count)
            {
                Swag.require(graph.dominates(i, j) == mustCross(function, i, j))
            }

            for predecessor in graph.predecessorsOf(i)
            {
                let next = successorsOf(function.terminatorOf(predecessor))
                Swag.require(next.first == i or next.second == i)
            }
        }

        // A loop is dominated by its header, and comes after the ones it contains.
        for ref loop, i in graph.loops
        {
            Swag.require(loop.parent == NoValue or loop.parent > i)
            for block in cast(u32, function.blocks.count) where graph.isInLoop(block, cast(u32, i))
            {
                Swag.require(graph.dominates(loop.header, block))
            }
        }
    }
}
