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
//
// At most `workers` threads take part, or one per processor when it is zero. The result does not depend
// on their number.
//
// `isDone` tells the functions that were optimized before and stay as they are, or is empty. What they can
// call must be among them. When it is not empty, the module keeps its number of functions; without it, a part
// of a long function can become a new one, after all the others.
func optimizeModule(module: *IrModule, level: OptimizationLevel = .Full, workers = 0_u32, isDone: [..] const bool = [])
{
    // Threads take longer to start than a small module to optimize.
    const MinParallelSize = 4000_u64
    if level == .None
    {
        return
    }

    var size = 0_u64
    for ref function, i in module.functions where isDone.count == 0 or not isDone[i]
    {
        size += function.code.count
    }

    var plan: OptimizationPlan
    plan.isDone = isDone
    plan.start(module, level)
    let count = size < MinParallelSize ? 1_u32 : workers ? workers : Hardware.processorCount()
    Driver.forEachIndex(count, count, func|ref plan, module, level|(_: u64)
    {
        var optimizer: Optimizer
        optimizer.run(module, level, ref plan)
    })
    plan.finish(module)
}

// Holds what the threads that optimize a module share.
internal struct OptimizationPlan
{
    calls:      CallOrder     // Calls of the module before any is replaced
    links:      CallOrder     // The same, with the functions whose address is taken
    kept:       KeptFunctions
    signatures: Signatures
    queue:      FunctionQueue
    partOf:     Array!{u32}     // Place in the module of the part that each function can lose, or `NoValue`
    count:      u32             // Functions of the module before these places
    isDone:     [..] const bool = []     // Functions that stay as they are, or nothing
}

internal impl OptimizationPlan
{
    mtd start(module: *IrModule, level: OptimizationLevel)
    {
        .calls.build(module)
        if level == .Full
        {
            var parameters: ParameterPropagator
            parameters.run(module, ref .calls)
        }

        .links.build(module, hasAddresses: true)
        .queue.start(module, ref .calls, ref .links)
        .signatures.start(module)
        .reserveParts(module, level)
        .kept.start(module)
    }

    // Removes the places that were not used from the end of the module.
    mtd finish(module: *IrModule)
    {
        var newIndex: Array!{u32}
        var count = .count
        for i in .count until cast(u32, module.functions.count)
        {
            newIndex.add(count)
            if module.functions[i].code.isEmpty()
            {
                continue
            }

            if i != count
            {
                swap(ref module.functions[i], ref module.functions[count])
            }

            count += 1
        }

        module.functions.resize(count)
        if count == .count
        {
            return
        }

        for ref function in module.functions
        {
            for ref inst in function.code where inst.op == .Call and inst.a >= .count
            {
                inst.a = newIndex[inst.a - .count]
            }
        }
    }
}

private impl OptimizationPlan
{
    // Adds an empty function for each part that [[Compiler.FunctionSplitter]] can make, since the threads
    // read the list of the functions.
    mtd reserveParts(module: *IrModule, level: OptimizationLevel)
    {
        .count = cast(u32, module.functions.count)
        reset(ref .partOf, .count, NoValue)
        if level != .Full or .isDone.count != 0
        {
            return
        }

        var count = .count
        for ref function, i in module.functions
        {
            // The only caller of a function can hold all of it, and a cycle has no order.
            if .calls.isRecursive[i] or .calls.callersOf(cast(u32, i)) < 2 or not canSplit(function)
            {
                continue
            }

            .partOf[i] = count
            count      += 1
            .calls.addPart(cast(u32, i))
            .links.addPart(cast(u32, i))
        }

        module.functions.resize(count)
    }
}

// Runs the passes on one function after the other, and keeps their memory in between.
internal struct Optimizer
{
    plan:       maybe *OptimizationPlan
    alone:      OptimizationPlan     // Used when no other thread takes part
    lifter:     VectorLifter
    evaluator:  CallEvaluator
    inliner:    Inliner
    splitter:   FunctionSplitter
    indirects:  IndirectResolver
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
    closer:     LoopCloser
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
        .alone.start(module, level)
        .run(module, level, ref .alone)
        .alone.finish(module)
    }

    // Improves the functions that `plan` gives to this thread.
    mtd run(module: *IrModule, level: OptimizationLevel, plan: *OptimizationPlan)
    {
        .plan = plan
        .evaluator.start(module, ref plan.kept, ref plan.links)
        var function = plan.queue.next(NoValue)
        while function != NoValue
        {
            if plan.isDone.count == 0 or not plan.isDone[function]
            {
                .optimizeFunction(module, function, level)
                .splitFunction(module, function)
            }

            function = plan.queue.next(function)
        }
    }

    // Improves a function. The code of those that reach it too must not be read, except by the inliner.
    mtd optimizeFunction(module: *IrModule, index: u32, level: OptimizationLevel)
    {
        let function = ref module.functions[index]
        .graph.forgetValues()
        .separateArguments(function)
        .evaluator.startFunction(index)
        if level == .Full
        {
            discard .evaluator.run(module, function)
            discard .inliner.run(module, index, ref .plan!.calls, ref .plan.links)
        }

        discard .lifter.run(module, function)

        discard .cfg.run(function)
        discard .slots.run(function)
        if level == .Full
        {
            discard .forwardSlots(module, function)
        }

        .numberValues(module, function)
        if level == .Full
        {
            .resolveIndirects(module, function, index)
        }

        if level == .Full and .evaluator.run(module, function)
        {
            discard .cfg.run(function)
            .numberValues(module, function)
        }

        if level == .Full and .plan!.calls.isRecursive[index]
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
                .graph.forgetValues()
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
            if .divisions.run(function)
            {
                .graph.forgetValues()
            }
        }

        .graph.build(function)
        if level == .Full and hasMemZero(function) and .zeros.run(function, ref .graph)
        {
            .graph.forgetValues()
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
        let place = .plan!.partOf[index]
        if place == NoValue or module.functions[index].code.count <= MaxCalleeSize
        {
            return
        }

        .graph.forgetValues()
        .graph.build(ref module.functions[index])
        if not .splitter.run(module, index, place, ref .graph)
        {
            return
        }

        for part in [index, place]
        {
            let function = ref module.functions[part]
            discard .cfg.run(function)
            .deadCode.run(function)
            .deadCode.compact(function)
        }
    }

    // Copies the functions that are called through a variable, once their address is known.
    mtd resolveIndirects(module: *IrModule, function: *IrFunction, index: u32)
    {
        // A copy can hold such a call too.
        const MaxRounds = 3
        for MaxRounds
        {
            if not .indirects.run(module, function, index, ref .plan!.links)
            {
                return
            }

            // The numbering before can have left blocks that nothing reaches.
            discard .cfg.run(function)
            .numberValues(module, function)
            if not .inliner.runAgain(module, index, ref .plan.calls, ref .plan.links)
            {
                return
            }

            discard .cfg.run(function)
            discard .slots.run(function)
            discard .forwardSlots(module, function)
            .numberValues(module, function)
        }
    }

    // Turns recursive calls into loops, then puts several levels of the other ones in one call.
    mtd unfoldRecursion(module: *IrModule, function: *IrFunction, index: u32)
    {
        if function.code.count <= MaxUnfoldedSize
        {
            .plan!.kept.keep(function, index)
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

            .graph.forgetValues()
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

            .graph.forgetValues()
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
        let isClosed = .closer.run(function, ref .graph)
        if isClosed
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .graph.build(function)
            .graph.findLoops()
        }

        if not .rotator.run(function, ref .graph)
        {
            return isClosed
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
        if isSplit
        {
            .graph.forgetValues()
        }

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
        .graph.forgetValues()
        .graph.build(function)
        .webs.run(function, ref .graph)
        .numbers.run(module, function, ref .graph, ref .webs.definitions, ref .plan!.signatures)
        .deadCode.run(function)
        .graph.forgetValues()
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
