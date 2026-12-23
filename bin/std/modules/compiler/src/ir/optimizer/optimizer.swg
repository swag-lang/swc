#global public

using Core

// Selects how much work [[Compiler.optimizeModule]] does.
enum OptimizationLevel: u8
{
    None     // Leaves the module as it is
    Fast     // Runs each pass that removes instructions once
    Full     // Adds the passes that move or copy code: inlining and loop optimizations
}

// Improves every function of `module`, which must pass [[Compiler.verifyModule]].
//
// The program computes the same results, calls the same host functions in the same order with the
// same arguments, and traps where it did. The following is not kept, since no valid program can rely
// on it: the value of what was never written, and a load whose result is not used.
//
// Functions keep their index, their name and their signature. Values, stack variables and blocks are
// renumbered.
//
// A small function can be copied in its callers. What it does then belongs to the caller, at the
// position of the call, which is where a trap is reported.
//
// ```swag
// optimizeModule(ref module, .Full)
// ```
func optimizeModule(module: *IrModule, level: OptimizationLevel = .Full)
{
    if level == .None
    {
        return
    }

    var optimizer: Optimizer
    optimizer.calls.build(module)
    for function in optimizer.calls.order
    {
        optimizer.optimizeFunction(module, function, level)
    }
}

// Runs the passes on one function after the other, and keeps their memory in between.
internal struct Optimizer
{
    calls:     CallOrder
    inliner:   Inliner
    graph:     FlowGraph
    cfg:       CfgSimplifier
    slots:     SlotPromoter
    webs:      WebRenamer
    numbers:   ValueNumbering
    deadCode:  DeadCodeEliminator
    recursion: RecursionRemover
    tests:     ConditionMerger
    ifs:       IfConverter
    rotator:   LoopRotator
    indices:   IndexSimplifier
    mover:     LoopInvariantMover
    copies:    CopyCoalescer

    arguments: Array!{IrValue}
}

internal impl Optimizer
{
    mtd optimizeFunction(module: *IrModule, index: u32, level: OptimizationLevel)
    {
        let function = ref module.functions[index]
        .separateArguments(function)
        if level == .Full
        {
            discard .inliner.run(module, index, ref .calls)
        }

        discard .cfg.run(function)
        discard .slots.run(function)
        .numberValues(module, function)

        if level == .Full and .calls.isRecursive[index] and .recursion.run(function, index)
        {
            // The new loop can hold a call that is worth following too.
            discard .inliner.runOnItself(function, index)
            .separateArguments(function)
            discard .cfg.run(function)
            .numberValues(module, function)
        }

        var changed = .cfg.run(function)
        if level == .Full and .mergeConditions(module, function)
        {
            changed = true
        }

        if level == .Full and .convertBranches(function)
        {
            // The jumps between tests can be selections now.
            changed = true
            .graph.build(function)
            if .tests.run(function, ref .graph)
            {
                discard .cfg.run(function)
            }
        }

        if level == .Full and .rotateLoops(function)
        {
            changed = true
        }

        if changed
        {
            .numberValues(module, function)
            discard .cfg.run(function)
        }

        if level == .Full
        {
            .moveInvariants(module, function)
        }

        .graph.build(function)
        .copies.run(function, ref .graph)
        .deadCode.run(function)
        .deadCode.compact(function)
    }

    mtd mergeConditions(module: *IrModule, function: *IrFunction)->bool
    {
        .graph.build(function)
        if not .tests.run(function, ref .graph)
        {
            return false
        }

        // The comparisons left without a use would count as work for a branch to convert.
        discard .cfg.run(function)
        .numberValues(module, function)
        discard .cfg.run(function)
        return true
    }

    // Converting a branch can make a short side of the one around it.
    mtd convertBranches(function: *IrFunction)->bool
    {
        const MaxRounds = 3
        var changed = false
        for MaxRounds
        {
            .graph.build(function)
            if not .ifs.run(function, ref .graph)
            {
                break
            }

            discard .cfg.run(function)
            changed = true
        }

        return changed
    }

    mtd rotateLoops(function: *IrFunction)->bool
    {
        .graph.build(function)
        .graph.findLoops()
        if not .rotator.run(function, ref .graph)
        {
            return false
        }

        discard .cfg.run(function)
        return true
    }

    mtd moveInvariants(module: *IrModule, function: *IrFunction)
    {
        .graph.build(function)
        .graph.findLoops()
        let isSplit = .indices.run(function, ref .graph)
        if .mover.run(function, ref .graph) or isSplit
        {
            // Computations that met before the same loop can now be the same.
            .numberValues(module, function)
            discard .cfg.run(function)
        }
    }

    mtd numberValues(module: *IrModule, function: *IrFunction)
    {
        .graph.build(function)
        .webs.run(function, ref .graph)
        .numbers.run(module, function, ref .graph)
        .deadCode.run(function)
    }

    // Gives each call arguments of its own, that a pass can rewrite.
    mtd separateArguments(function: *IrFunction)
    {
        .arguments.clear()
        for ref inst in function.code where traitsOf(inst.op) & .ReadsList
        {
            let first = cast(u32, .arguments.count)
            .arguments.add(rangeOf(ref function.arguments, inst.b, inst.imm))
            inst.b = first
        }

        swap(ref function.arguments, ref .arguments)
    }
}
