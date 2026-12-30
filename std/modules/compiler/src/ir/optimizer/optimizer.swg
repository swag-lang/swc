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
//
// At most `workers` threads take part, or one per processor when it is zero. The result does not depend
// on their number.
//
// `isDone` tells the functions that stay as they are, or is empty.
func optimizeModule(module: *IrModule, level: OptimizationLevel = .Full, workers = 0_u32, isDone: [..] const bool = [])
{
    if level != .None
    {
        var names: ModuleNames
        names.read(module, workers)
        optimizeModule(module, ref names, level, workers, isDone)
    }
}

// Does it for a module whose names are known, which are not up to date afterwards.
//
// `places` tells where the values of the data are once [[Compiler.placeData]] has emptied [[Compiler.IrModule.variables]].
internal func optimizeModule(module: *IrModule, names: *const ModuleNames, level: OptimizationLevel, workers: u32, isDone: [..] const bool = [], code: maybe *KeptCode = null, places: [..] const KeptPlace = [])
    where ends code
{
    // Threads take longer to start than a small module to optimize.
    const MinParallelSize = 4000_u64
    if level == .None
    {
        return
    }

    var size = 0_u64
    var plan: OptimizationPlan
    if isDone.count
    {
        plan.isDone.add(isDone)
    }

    plan.places.add(places)
    plan.start(module, names, level, code)
    for ref function, i in module.functions where plan.isDone.count == 0 or not plan.isDone[i]
    {
        size += function.code.count
    }

    let count = size < MinParallelSize ? 1_u32 : workers ? workers : Hardware.processorCount()
    forEachIndex(count, count, func|ref plan, module, level|(_: u64)
    {
        var optimizer: Optimizer
        optimizer.run(module, level, ref plan)
    })

    if code
    {
        code.save()
    }
}

// Holds what the threads that optimize a module share.
internal struct OptimizationPlan
{
    calls:      CallOrder       // Calls of the module before any is replaced
    links:      CallOrder       // The same, with the functions whose address is taken
    copies:     CycleCopies     // First code of functions that call each other
    kept:       KeptFunctions
    signatures: Signatures
    parameters: ParameterUses
    queue:      FunctionQueue
    isDone:     Array!{bool}          // Functions that stay as they are, or nothing
    code:       maybe *KeptCode       // Code that some of them had the last time
    places:     Array!{KeptPlace}     // Where the values of the data are, by offset
    addresses:  ConstantAddresses     // Those that the constants hold
}

internal impl OptimizationPlan
{
    mtd start(module: *IrModule, names: *const ModuleNames, level: OptimizationLevel, code: maybe *KeptCode = null)
    {
        for ref it in module.variables
        {
            .places.add(KeptPlace{it.offset, it.size})
        }

        forEachIndex(2, names.workers, func|me, module, names|(i: u64)
        {
            if i == 0
            {
                me.calls.build(module, names)
            }
            else
            {
                me.addresses.read(module)
            }
        })

        if level == .Full and not targetFor(module.arch).isDevice
        {
            var parameters: ParameterPropagator
            parameters.run(module, names, ref .calls, ref .addresses, .places.toSlice())
        }

        .links.build(module, names, hasAddresses: true, addresses: ref .addresses)
        .copies.start(module, ref .calls)
        .kept.start(module)
        .signatures.start(module)
        .parameters.start(module)
        .code = code

        if code
        {
            code.start(module, me, names.workers)
            code.reuseAll(ref module.functions, ref .isDone)
        }

        .queue.start(module, ref .calls, ref .links, ref .copies, .isDone.toSlice())
    }
}

// Runs the passes on one function after the other, and keeps their memory in between.
internal struct Optimizer
{
    plan:      maybe *OptimizationPlan
    alone:     OptimizationPlan     // Used when no other thread takes part
    lifter:    VectorLifter
    evaluator: CallEvaluator
    inliner:   Inliner
    indirects: IndirectResolver
    graph:     FlowGraph
    cfg:       CfgSimplifier
    slots:     SlotPromoter
    forwarder: SlotForwarder
    merger:    SlotMerger
    stores:    DeadStores
    zeros:     ZeroTrimmer
    webs:      WebRenamer
    numbers:   ValueNumbering
    starter:   VectorStarter
    textures:  TextureGrouper
    laneReads: ReadSplitter
    sums:      SumOrderer
    splitter:  SlotSplitter
    deadCode:  DeadCodeEliminator
    recursion: RecursionRemover
    tests:     ConditionMerger
    ties:      TieSplitter
    ifs:       IfConverter
    closer:    LoopCloser
    rotator:   LoopRotator
    unroller:  LoopUnroller
    jammer:    LoopJammer
    sweeps:    SweepMover
    batch:     OutputBatch
    dot:       RowDot
    readHint:  ReadHint
    heapRead:  HeapRead
    rowPrefix: RowPrefix
    search:    RowSearch
    scanFold:  ScanFold
    split:     PolynomialSplit
    rows:      RowPairs
    squares:   SquareTail
    tester:    DifferenceTester
    early:     EarlyLoader
    edges:     EdgeSplitter
    flattener: BranchFlattener
    lifted:    LoadLifter
    peeler:    BytePeeler
    sextets:   SextetPacker
    columns:   ColumnPacker
    totals:    TotalPacker
    table:     RowPacker
    signs:     SignFlipper
    lanes:     LanePacker
    ends:      LaneStorer
    twins:     TwinPacker
    work:      WorkSinker
    indices:   IndexSimplifier
    mover:     LoopInvariantMover
    carrier:   LoadForwarder
    places:    PlaceKeeper
    reuser:    PlaceReuser
    guards:    GuardProver
    bits:      BitCounter
    bases:     BaseMerger
    previous:  StepReader
    products:  ProductNarrower
    safeLoops: LoopGuardMover
    domains:   DomainGuard
    checked:   CheckedRows
    appends:   CheckedAppend
    copies:    CopyCoalescer
    chains:    ChainShortener
    bitRows:   BitRows
    searches:  SearchPairs
    hoister:   BranchHoister
    storer:    StoreCarrier
    delayer:   StoreSinker
    sinker:    AddressSinker
    ranges:    RangeSplitter
    threader:  JumpThreader
    divisions: DivisionMerger
    multiples: MultipleTester
    quotients: QuotientTester
    reducer:   StrengthReducer
    strides:   StrideReducer

    uses:      ParameterFinder
    arguments: Array!{IrValue}
    callees:   CalleeUses      // What is known of the functions that this one calls
    reads:     Array!{u32}     // Functions whose code was read for this one, with a [[KeptRead]] in the two low bits
}

internal impl Optimizer
{
    // Improves every function of `module`, whatever was optimized before.
    mtd optimize(module: *IrModule, level: OptimizationLevel)
    {
        var names: ModuleNames
        names.read(module, 1)
        .alone.start(module, ref names, level)
        .run(module, level, ref .alone)
    }

    // Improves the functions that `plan` gives to this thread.
    mtd run(module: *IrModule, level: OptimizationLevel, plan: *OptimizationPlan)
        where .evaluator keeps plan
        where .plan keeps plan
        where ends .evaluator
        where ends .uses
        where ends plan.queue
    {
        .plan = plan
        .evaluator.start(ref plan.kept, ref plan.links, ref .reads)
        var function = plan.queue.next(NoValue)
        while function != NoValue
        {
            if plan.code == null or not plan.code.reuseLate(ref module.functions[function], function)
            {
                .reads.clear()
                .optimizeFunction(module, function, level)
                plan.parameters.describe(ref module.functions[function], function, ref plan.links, ref .uses)
                if plan.code
                {
                    plan.code.finish(function, ref .reads)
                }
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
        let plan = unwrap .plan
        .callees = {ref plan.parameters, ref plan.links, plan.links.cycleOf[index]}
        if targetFor(module.arch).isDevice
        {
            .optimizeForDevice(module, function, index)
            return
        }

        if level == .Full
        {
            discard .evaluator.run(module, function)
            discard .inliner.run(module, index, ref plan.calls, ref plan.links, ref plan.copies, ref .reads)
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

        if level == .Full and plan.calls.isRecursive[index]
        {
            .unfoldRecursion(module, function, index)
        }

        var changed = .cfg.run(function)
        if level == .Full and .mergeConditions(module, function)
        {
            changed = true
        }

        // What the cases of a choice share goes in each of them before a branch becomes a selection: it would
        // otherwise always read what only one side needs, and the next turn would wait for it.
        if level == .Full
        {
            .graph.build(function)
            .graph.findLoops()
            if .work.run(function, ref .graph, minTargets: 2)
            {
                changed = true
                .graph.forgetValues()
                discard .cfg.run(function)
            }
        }

        // The order of two keys is a choice of its own once their equality is apart.
        if level == .Full
        {
            .graph.build(function)
            if .ties.run(function, ref .graph)
            {
                changed = true
                .graph.forgetValues()
            }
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
            // The paths that write to the source of a copy can be apart from the ones that read the copy now.
            changed = true
            discard .forwardSlots(module, function)
        }

        if level == .Full and .guards.foldByteShifts(function, ref .graph, module.data.toSlice(), .plan.places.toSlice())
        {
            changed = true
            .graph.forgetValues()
            discard .cfg.run(function)
        }

        if level == .Full and .rotateLoops(function)
        {
            changed = true
        }

        if changed
        {
            .renumber(module, function)

            // Several choices on one condition can be a single branch now.
            if level == .Full
            {
                discard .convertBranches(function, isLate: true)
            }
        }

        if level == .Full
        {
            .countBits(module, function)
            .removeGuards(module, function)
            .graph.build(function)
            var records: RecordDispatch
            if records.run(function, ref .graph, module, .plan.places.toSlice())
            {
                .renumber(module, function)
            }

            .unrollLoops(module, function)
            .splitEdges(module, function)
            .moveInvariants(module, function)
            .flattenLoops(module, function)
            .liftLoads(module, function)
            if .quotients.run(function)
            {
                .graph.forgetValues()
            }

            if .divisions.run(function)
            {
                .graph.forgetValues()
            }

            if .multiples.run(function)
            {
                .graph.forgetValues()
            }

            if .chains.run(function)
            {
                .graph.forgetValues()
            }

            if .domains.run(function, .plan.places.toSlice())
            {
                .renumber(module, function)
            }

            .graph.build(function)
            .graph.findLoops()
            if .appends.run(function, ref .graph, .plan.places.toSlice())
            {
                .graph.forgetValues()
                discard .cfg.run(function)
                .graph.build(function)
                .graph.findLoops()
            }

            if .peeler.run(function, ref .graph, .plan.places.toSlice())
            {
                .graph.forgetValues()
                discard .cfg.run(function)
                .renumber(module, function)
                .graph.build(function)
                .graph.findLoops()
            }

            if .sextets.run(function, ref .graph, .plan.places.toSlice())
            {
                .graph.forgetValues()
                discard .cfg.run(function)
                .renumber(module, function)
                .graph.build(function)
                .graph.findLoops()
            }

            let isPacked = .lanes.run(function, .plan.places.toSlice(), ref .graph)
            if .ends.run(function, .plan.places.toSlice()) or isPacked
            {
                .graph.forgetValues()
                .renumber(module, function)
            }

            if .twins.run(function)
            {
                .graph.forgetValues()
                .renumber(module, function)
            }

            .graph.build(function)
            .graph.findLoops()
            if .tester.run(function, ref .graph)
            {
                .graph.forgetValues()
            }

            if .work.run(function, ref .graph)
            {
                .graph.forgetValues()
            }

            if .hoister.run(function)
            {
                .graph.forgetValues()
                .renumber(module, function)

                // Two tests can be on the same load now, and the first one tells what the second one gives.
                if .threadJumps(module, function)
                {
                    .renumber(module, function)
                }

                // What is left of two sides can be short enough for a selection.
                discard .convertBranches(function, isLate: true)
            }
        }

        .graph.build(function)
        if level == .Full and .previous.run(function, ref .graph)
        {
            .graph.forgetValues()
            .graph.build(function)
        }

        if level == .Full and .early.run(function, ref .graph)
        {
            .graph.forgetValues()
        }

        if level == .Full and hasZeroToTrim(function) and .zeros.run(function, ref .graph)
        {
            .graph.forgetValues()
            .graph.build(function)
        }

        if level == .Full
        {
            if .stores.run(function, ref .graph, ref .callees)
            {
                .graph.forgetValues()
                .graph.build(function)
            }

            .mergeSlots(module, function)
        }

        if level == .Full
        {
            .graph.findLoops()
            if .bases.run(function, ref .graph)
            {
                .graph.forgetValues()
                .graph.build(function)
            }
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

        .deadCode.run(module, function)
        if level == .Full and .bitRows.run(function)
        {
            .deadCode.run(module, function)
        }

        if level == .Full and .searches.run(function, ref .graph, .plan.places.toSlice())
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .deadCode.run(module, function)
        }

        .deadCode.compact(function)
        function.fit()
    }

    // Improves a function for a device, whose own compiler does what depends on its registers.
    //
    // Every call is replaced, and the loops and the choices keep the shape that the source gives them: a device wants to
    // know where each one ends. No pass here puts a computation under a condition that was not there, which would spoil
    // those of [[Compiler.isShared]].
    mtd optimizeForDevice(module: *IrModule, function: *IrFunction, index: u32)
    {
        let plan = unwrap .plan
        .cfg.isForDevice     = true
        .numbers.isForDevice = true
        discard .inliner.runAll(module, index, ref plan.links, ref .reads)
        placePrivate(module, function, index)
        discard .cfg.run(function)
        .slots.isForDevice = true
        discard .splitter.run(function, ref module.device)
        discard .slots.run(function)
        discard .forwardSlots(module, function)
        .numberVectors(module, function)
        .resolveIndirects(module, function, index)
        discard .cfg.run(function)

        // What the numbers show can leave variables that only hold values.
        const MaxRounds = 3
        for _ in MaxRounds
        {
            if not .slots.run(function)
            {
                break
            }

            .numberVectors(module, function)
            discard .cfg.run(function)
        }

        .ifs.isForDevice = true
        if .convertBranches(function)
        {
            .numberVectors(module, function)
            discard .cfg.run(function)
        }

        .rotator.isForDevice  = true
        .unroller.isForDevice = true
        .mover.isForDevice    = true
        if .rotateLoops(function)
        {
            .numberVectors(module, function)
            discard .cfg.run(function)
        }

        .unrollLoops(module, function)
        .graph.build(function)
        .graph.findLoops()
        if .mover.run(function, plan.places.toSlice(), ref .graph)
        {
            .numberVectors(module, function)
            discard .cfg.run(function)
        }

        .graph.build(function)
        if .stores.run(function, ref .graph, ref .callees)
        {
            .graph.forgetValues()
        }

        .deadCode.run(module, function)
        .deadCode.compact(function)
        .graph.build(function)
        .graph.findLoops()
        discard .laneReads.run(function, ref .graph, module.device.resources.toSlice())
        discard .sums.run(function)
        discard .textures.run(function)
        function.fit()
    }

    // Copies the functions that are called through a variable, once their address is known.
    mtd resolveIndirects(module: *IrModule, function: *IrFunction, index: u32)
    {
        // A copy can hold such a call too.
        const MaxRounds = 3
        for _ in MaxRounds
        {
            if not .indirects.run(module, function, index, ref .plan!.links, ref .reads, .plan.addresses.targetsOf(index))
            {
                return
            }

            // The numbering before can have left blocks that nothing reaches.
            discard .cfg.run(function)
            .numberValues(module, function)
            if not .inliner.runAgain(module, index, ref .plan.calls, ref .plan.links, ref .plan.copies, ref .reads)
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

            // Do not charge each level for checks already proved by the entry condition.
            if GuardProver.hasStop(function)
            {
                // Numbering can leave unreachable blocks. The recursion pass can change them again.
                discard .cfg.run(function)
                .removeGuards(module, function)
                .graph.forgetValues()
            }

            if .evaluator.shortenRecursion(module, function, index)
            {
                .graph.forgetValues()
                discard .cfg.run(function)
            }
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
        for _ in MaxRounds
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

    // A variable that took the place of a copy can be copied too.
    mtd mergeSlots(module: *const IrModule, function: *IrFunction)
    {
        const MaxRounds = 3
        for _ in MaxRounds
        {
            if not hasSlotCopy(function) or not .merger.run(module, function, ref .graph)
            {
                return
            }

            .graph.forgetValues()
            .graph.build(function)
        }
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
        .renumber(module, function)
        return true
    }

    // Converting a branch can make a short side of the one around it.
    mtd convertBranches(function: *IrFunction, isLate = false)->bool
        where ends .cfg
    {
        const MaxRounds = 3
        var changed = false
        for _ in MaxRounds
        {
            .graph.build(function)
            if not .ifs.isForDevice and .signs.run(function, ref .graph)
            {
                .graph.forgetValues()
                discard .cfg.run(function)
                .graph.build(function)
                changed = true
            }

            if not .ifs.run(function, ref .graph, isLate)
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
        .threader.start()
        for _ in MaxRounds
        {
            .graph.build(function)
            if not .threader.run(function, ref .graph)
            {
                break
            }

            changed = true
            discard .cfg.run(function)
            .renumber(module, function)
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

        if not .rotator.run(function, .plan!.places.toSlice(), ref .graph)
        {
            return isClosed
        }

        discard .cfg.run(function)
        return true
    }

    // Without the loop, what comes after it can be known.
    mtd countBits(module: *IrModule, function: *IrFunction)
    {
        .graph.build(function)
        if .bits.run(function, ref .graph)
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }
    }

    // Removes the tests that always pass, with what only they need.
    mtd removeGuards(module: *IrModule, function: *IrFunction)
        where ends .cfg
        where ends .products
        where ends function.code
        where ends function.values
    {
        .graph.build(function)
        if .guards.run(function, ref .graph, module.data.toSlice(), .plan!.places.toSlice())
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .deadCode.run(module, function)
            discard .cfg.run(function)
            if .guards.hasDivided
            {
                .renumber(module, function)
            }

            .graph.build(function)
            if .products.run(function, ref .graph)
            {
                .graph.forgetValues()

                // The unroller must not count extensions that only the wide products needed.
                .deadCode.run(module, function)
            }

            // The overflow path could have kept a shared subtraction inside the loop.
            if .guards.removedPrefixGuard
            {
                .moveInvariants(module, function)
            }
        }
    }

    // Copying the turns of a loop tells how many the loops inside make.
    mtd unrollLoops(module: *IrModule, function: *IrFunction)
    {
        const MaxRounds = 3
        for _ in MaxRounds
        {
            .graph.build(function)
            .graph.findLoops()
            if not .unroller.run(function, ref .graph)
            {
                return
            }

            discard .cfg.run(function)
            .renumber(module, function)

            // The elements of a small array can be values now.
            if .slots.run(function)
            {
                .renumber(module, function)
            }

            // With a constant index in each copy, table entries can bound the final sum.
            .removeGuards(module, function)
        }
    }

    // The loops at the ends make few turns, and copies of them know what the counter is.
    mtd splitEdges(module: *IrModule, function: *IrFunction)
    {
        .graph.build(function)
        .graph.findLoops()
        if .edges.run(function, ref .graph)
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
            .unrollLoops(module, function)
        }
    }

    // A short loop without branches inside can work on vectors.
    mtd flattenLoops(module: *IrModule, function: *IrFunction)
    {
        .graph.build(function)
        .graph.findLoops()
        if .ifs.liftBitGuard(function, ref .graph)
        {
            .graph.forgetValues()
            discard .convertBranches(function, isLate: true)
            .graph.build(function)

            // The copy of the bit test on the failure edge must not keep the selection
            // from using the flags of its own test.
            .webs.run(function, ref .graph)
            .graph.forgetValues()
            .graph.findLoops()
        }

        if .flattener.run(function, ref .graph)
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }
    }

    // Two loads can take the place of a branch that goes either way.
    mtd liftLoads(module: *IrModule, function: *IrFunction)
    {
        .graph.build(function)
        .graph.findLoops()
        if .lifted.run(function, .plan!.places.toSlice(), ref .graph)
        {
            .graph.forgetValues()
            discard .convertBranches(function, isLate: true)
            .renumber(module, function)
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

        if .mover.run(function, .plan!.places.toSlice(), ref .graph) or isSplit
        {
            // Computations that met before the same loop can now be the same.
            .renumber(module, function)
        }

        .moveGuards(module, function)
        var minimum: BackwardMinimum
        if not .mover.isForDevice and minimum.run(function, ref .graph, .plan.places.toSlice())
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }

        var suffix: ReductionSuffix
        if not .mover.isForDevice and suffix.run(function, ref .graph, .plan.places.toSlice())
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }

        if .rows.run(function, ref .graph, .plan.places.toSlice())
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }

        if .squares.run(function, ref .graph)
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }

        if not .mover.isForDevice and .sweeps.run(function, ref .graph, .plan.places.toSlice())
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }

        if not .mover.isForDevice and .split.run(function, ref .graph)
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }

        if not .mover.isForDevice and .search.run(function, ref .graph, .plan.places.toSlice())
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }

        if not .mover.isForDevice
        {
            var folded = false
            while .scanFold.run(function, ref .graph)
            {
                folded = true
                .graph.forgetValues()
                discard .cfg.run(function)
            }

            if folded
            {
                .renumber(module, function)
            }
        }

        if not .mover.isForDevice and .dot.run(function, ref .graph, .plan.places.toSlice())
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }

        if not .mover.isForDevice and .readHint.run(function, ref .graph, .plan.places.toSlice())
        {
            .graph.forgetValues()
            .renumber(module, function)
        }

        if not .mover.isForDevice and .heapRead.run(function, ref .graph, .plan.places.toSlice())
        {
            .graph.forgetValues()
            .renumber(module, function)
        }

        if not .mover.isForDevice and .rowPrefix.run(function, ref .graph)
        {
            .graph.forgetValues()
            .renumber(module, function)
        }

        .jamLoops(module, function)
        var bisect: Bisection
        if not .mover.isForDevice and bisect.run(function, ref .graph)
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }
        if not .mover.isForDevice and .batch.run(function, ref .graph, .plan.places.toSlice())
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }

        var prefix: MinPrefix
        if not .mover.isForDevice and prefix.run(function, ref .graph, .plan.places.toSlice())
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }

        if not .mover.isForDevice and .forwarder.packMaskSlot(module, function, ref .graph)
        {
            .graph.forgetValues()
            .renumber(module, function)
        }

        var partition: PartitionScan
        if not .mover.isForDevice and partition.run(function, ref .graph, .plan.places.toSlice())
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }

        var product: WordProduct
        if not .mover.isForDevice and product.run(function, ref .graph, .plan.places.toSlice())
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }

        var adjacent: AdjacentLookup
        if not .mover.isForDevice and adjacent.run(function, ref .graph, .plan.places.toSlice())
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }

        .reusePlaces(module, function)
        .graph.build(function)
        .graph.findLoops()
        if .table.run(function, ref .graph)
        {
            .graph.forgetValues()
            .renumberLoops(module, function)
        }

        let kept = .places.run(function, .plan.places.toSlice(), ref .graph)
        if kept
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumberLoops(module, function)
        }

        let sunk = .delayer.run(function, .plan.places.toSlice(), ref .graph)
        if sunk
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }

        // A kept value can expose a checked position inside the loop.
        // A final store or a split index can also expose bounds that were hidden before.
        let checked = (kept or sunk or isSplit) and GuardProver.hasStop(function)
        if checked
        {
            .removeGuards(module, function)
        }

        if sunk or checked
        {
            .graph.build(function)
            .graph.findLoops()
        }

        if .carrier.run(function, ref .graph, ref .indices)
        {
            .renumberLoops(module, function)
        }

        if .storer.run(function, ref .graph, ref .indices)
        {
            discard .cfg.run(function)
            .renumberLoops(module, function)
        }

        if .columns.run(function, ref .graph, ref .indices)
        {
            .renumberLoops(module, function)
        }

        if .totals.run(function, ref .graph)
        {
            .renumberLoops(module, function)
        }

        if .reducer.run(function, ref .graph)
        {
            .renumberLoops(module, function)
        }

        if .strides.run(function, ref .graph, ref .indices)
        {
            .renumber(module, function)
        }
    }

    // Reads in values what the memory is known to have. An address can come from such a value: the places that it gives
    // are only seen the next time.
    mtd reusePlaces(module: *IrModule, function: *IrFunction)
    {
        const MaxRounds = 3
        for _ in MaxRounds
        {
            .graph.build(function)
            .graph.findLoops()
            if not .reuser.run(function, .plan!.places.toSlice(), ref .graph)
            {
                return
            }

            .graph.forgetValues()
            .renumber(module, function)
        }
    }

    // Tests before the loops what they tested at each turn. Their copies are loops as the ones of a program without tests.
    mtd moveGuards(module: *IrModule, function: *IrFunction)
    {
        .graph.build(function)
        .graph.findLoops()
        if not .mover.isForDevice and .sweeps.repeatPrefix(function, ref .graph, .plan!.places.toSlice())
        {
            .graph.forgetValues()
            discard .cfg.run(function)
            .renumberLoops(module, function)
        }

        if .checked.run(function, ref .graph, .plan!.places.toSlice())
        {
            .renumberLoops(module, function)
        }

        if not .safeLoops.run(function, ref .graph, .plan.places.toSlice())
        {
            return
        }

        .graph.forgetValues()
        discard .cfg.run(function)
        .renumber(module, function, learnsGuardedMasks: true)
        .graph.build(function)
        if .products.run(function, ref .graph)
        {
            .graph.forgetValues()
        }

        .graph.findLoops()
        if .indices.run(function, ref .graph)
        {
            .graph.forgetValues()
        }

        discard .mover.run(function, .plan.places.toSlice(), ref .graph)
        .renumber(module, function)
    }

    // Runs at once several turns of the loops around others.
    mtd jamLoops(module: *IrModule, function: *IrFunction)
    {
        const MaxRounds = 8
        for _ in MaxRounds
        {
            .graph.build(function)
            .graph.findLoops()
            if not .jammer.run(function, ref .graph, ref .indices)
            {
                return
            }

            .graph.forgetValues()
            discard .cfg.run(function)
            .renumber(module, function)
        }
    }

    // Numbers the values again after a change, then removes the blocks that nothing reaches any more.
    mtd renumber(module: *IrModule, function: *IrFunction, learnsGuardedMasks = false)
        where ends .cfg
        where ends .webs
        where ends function.code
        where ends function.values
    {
        .numberValues(module, function, learnsGuardedMasks)
        discard .cfg.run(function)
    }

    // Does the same between two passes on loops.
    mtd renumberLoops(module: *IrModule, function: *IrFunction)
        where ends .cfg
        where ends .webs
        where ends function.code
        where ends function.values
    {
        .renumber(module, function)
        .graph.build(function)
        .graph.findLoops()
    }

    mtd numberValues(module: *IrModule, function: *IrFunction, learnsGuardedMasks = false)
        where ends .webs
        where ends function.code
        where ends function.values
    {
        .graph.forgetValues()
        .graph.build(function)
        .webs.run(function, ref .graph)
        .numbers.run(module, function, ref .graph, ref .webs.definitions, ref .plan!.signatures, .callees, ref .plan.addresses, .plan.places.toSlice(), learnsGuardedMasks)
        .deadCode.run(module, function)
        .graph.forgetValues()
    }

    // Does it for a device, once each vector that is written lane by lane starts from its first lane.
    mtd numberVectors(module: *IrModule, function: *IrFunction)
    {
        .graph.forgetValues()
        .graph.build(function)
        .webs.run(function, ref .graph)
        .starter.run(function, ref .webs.definitions)
        .numberValues(module, function)
    }

    // Gives each call arguments of its own, that a pass can rewrite.
    mtd separateArguments(function: *IrFunction)
        where .arguments keeps function
        where function.arguments keeps me
        where ends .arguments
    {
        .arguments.clear()
        for ref inst in function.code where traitsOf(inst.op) & .ReadsList
        {
            let first = cast(u32, .arguments.count)
            .arguments.add(function.argumentsOf(inst))
            inst.b = first
        }

        swap(ref function.arguments, ref .arguments)
    }
}
