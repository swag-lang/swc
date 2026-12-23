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
// position of the call, which is where a trap is reported. The part of a function that is rarely run can
// become one more function, after the others, with the same name.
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
    optimizer.optimize(module, level)
}

// Runs the passes on one function after the other, and keeps their memory in between.
internal struct Optimizer
{
    calls:      CallOrder
    lifter:     VectorLifter
    parameters: ParameterPropagator
    evaluator:  CallEvaluator
    inliner:    Inliner
    splitter:   FunctionSplitter
    graph:      FlowGraph
    cfg:        CfgSimplifier
    slots:      SlotPromoter
    forwarder:  SlotForwarder
    zeros:      ZeroTrimmer
    webs:       WebRenamer
    numbers:    ValueNumbering
    deadCode:   DeadCodeEliminator
    recursion:  RecursionRemover
    tests:      ConditionMerger
    ifs:        IfConverter
    rotator:    LoopRotator
    unroller:   LoopUnroller
    indices:    IndexSimplifier
    mover:      LoopInvariantMover
    carrier:    LoadForwarder
    copies:     CopyCoalescer
    storer:     StoreCarrier
    sinker:     AddressSinker
    ranges:     RangeSplitter
    threader:   JumpThreader
    divisions:  DivisionMerger
    reducer:    StrengthReducer

    arguments: Array!{IrValue}
}

internal impl Optimizer
{
    // Improves every function of `module`, whatever was optimized before.
    mtd optimize(module: *IrModule, level: OptimizationLevel)
    {
        .calls.build(module)
        .evaluator.start(module)
        if level == .Full
        {
            .parameters.run(module, ref .calls)
        }

        for function in .calls.order
        {
            .optimizeFunction(module, function, level)
            if level == .Full
            {
                .splitFunction(module, function)
            }
        }
    }

    mtd optimizeFunction(module: *IrModule, index: u32, level: OptimizationLevel)
    {
        let function = ref module.functions[index]
        .separateArguments(function)
        if level == .Full
        {
            discard .evaluator.run(module, function)
            discard .inliner.run(module, index, ref .calls)
        }

        discard .lifter.run(module, function)

        discard .cfg.run(function)
        discard .slots.run(function)
        if level == .Full
        {
            discard .forwardSlots(module, function)
        }

        .numberValues(module, function)

        if level == .Full and .evaluator.run(module, function)
        {
            discard .cfg.run(function)
            .numberValues(module, function)
        }

        if level == .Full and .calls.isRecursive[index]
        {
            .unfoldRecursion(module, function, index)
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

        if level == .Full and .threadJumps(module, function)
        {
            changed = true
        }

        // The paths that write to the source of a copy can be apart from the ones that read the copy now.
        if level == .Full and changed and .forwardSlots(module, function)
        {
            changed = true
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
            .unrollLoops(module, function)
            .moveInvariants(module, function)
            discard .divisions.run(function)
        }

        .graph.build(function)
        if level == .Full and hasMemZero(function) and .zeros.run(function, ref .graph)
        {
            .graph.build(function)
        }

        .copies.run(function, ref .graph)
        if level == .Full
        {
            discard .sinker.run(function, ref .graph)
        }

        if level == .Full and hasFloatAcrossCall(function)
        {
            .graph.findLoops()
            discard .ranges.run(function, ref .graph)
        }

        .deadCode.run(function)
        .deadCode.compact(function)
    }

    // Leaves in function `index` what its callers can hold.
    mtd splitFunction(module: *IrModule, index: u32)
    {
        // The only caller of a function can hold all of it, and a cycle has no order.
        if .calls.isRecursive[index] or .calls.callersOf(index) < 2 or module.functions[index].code.count <= MaxCalleeSize
        {
            return
        }

        .graph.build(ref module.functions[index])
        if not .splitter.run(module, index, ref .graph)
        {
            return
        }

        .calls.addPart(module)
        .evaluator.addFunction()
        for function in [ref module.functions[index], module.functions.backPtr()]
        {
            discard .cfg.run(function)
            .deadCode.run(function)
            .deadCode.compact(function)
        }
    }

    // Turns recursive calls into loops, then puts several levels of the other ones in one call.
    mtd unfoldRecursion(module: *IrModule, function: *IrFunction, index: u32)
    {
        if function.code.count <= MaxUnfoldedSize
        {
            .evaluator.keep(function, index)
        }

        if .recursion.run(function, index)
        {
            .separateArguments(function)
            discard .cfg.run(function)
            .numberValues(module, function)
        }

        // The numbering can leave blocks that nothing reaches.
        discard .cfg.run(function)
        .graph.build(function)
        if .inliner.unfold(function, index, ref .graph)
        {
            .separateArguments(function)
            discard .cfg.run(function)
            .numberValues(module, function)
        }
    }

    // A copy can be read by another one.
    mtd forwardSlots(module: *const IrModule, function: *IrFunction)->bool
    {
        const MaxRounds = 3
        var changed = false
        for MaxRounds
        {
            if not hasSlotCopy(function)
            {
                break
            }

            .graph.build(function)
            if not .forwarder.run(module, function, ref .graph)
            {
                break
            }

            changed = true
        }

        return changed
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

    // A path that skips a test leaves the others with what the test tells.
    mtd threadJumps(module: *IrModule, function: *IrFunction)->bool
    {
        const MaxRounds = 3
        var changed = false
        for MaxRounds
        {
            .graph.build(function)
            if not .threader.run(function, ref .graph)
            {
                break
            }

            changed = true
            discard .cfg.run(function)
            .numberValues(module, function)
            discard .cfg.run(function)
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

    // Copying the turns of a loop tells how many the loops inside make.
    mtd unrollLoops(module: *IrModule, function: *IrFunction)
    {
        const MaxRounds = 3
        for MaxRounds
        {
            .graph.build(function)
            .graph.findLoops()
            if not .unroller.run(function, ref .graph)
            {
                return
            }

            discard .cfg.run(function)
            .numberValues(module, function)
            discard .cfg.run(function)

            // The elements of a small array can be values now.
            if .slots.run(function)
            {
                .numberValues(module, function)
                discard .cfg.run(function)
            }
        }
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

        .graph.build(function)
        .graph.findLoops()
        if .carrier.run(function, ref .graph, ref .indices)
        {
            .numberValues(module, function)
            discard .cfg.run(function)
            .graph.build(function)
            .graph.findLoops()
        }

        if .storer.run(function, ref .graph, ref .indices)
        {
            discard .cfg.run(function)
            .numberValues(module, function)
            discard .cfg.run(function)
            .graph.build(function)
            .graph.findLoops()
        }

        if .reducer.run(function, ref .graph)
        {
            .numberValues(module, function)
            discard .cfg.run(function)
        }
    }

    mtd numberValues(module: *IrModule, function: *IrFunction)
    {
        .graph.build(function)
        .webs.run(function, ref .graph)
        .numbers.run(module, function, ref .graph, ref .webs.definitions)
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
