#global #[Swag.StrictSafety]
#global internal

using Core

// Orders functions so that each one comes after the ones it calls, and tells which are recursive.
struct CallOrder
{
    order:       Array!{u32}
    cycles:      Array!{u32}     // Where the functions that reach each other start in `order`, then its end
    cycleOf:     Array!{u32}     // Index in `cycles` for each function
    isRecursive: Array!{bool}
    isLate:      Array!{bool}     // The functions that come after one of their callers without being recursive
    callsItself: Array!{bool}

    private
    {
        isKept:    Array!{bool}     // As in [[Compiler.IrFunction.isKept]]
        callers:   Array!{u32}      // Number of calls to each function, before any is replaced
        firstCall: Array!{u32}      // Where the calls of each function start in `calls`
        calls:     Array!{u32}
        walk:      GroupWalk!{u32}     // Its step is the next link to follow
    }
}

impl CallOrder
{
    // Reads the direct calls of `module`, and orders its functions.
    //
    // No caller holds the code of a function with [[Compiler.IrFunction.isKept]], so a call to it makes no
    // cycle. These functions come first, but one can follow another one that calls it.
    //
    // With `hasAddresses`, every call counts, and taking the address of a function too, since the optimizer can
    // find that it is a call: the cycles hold all the functions that reach each other.
    mtd build(module: *const IrModule, names: *const ModuleNames, hasAddresses = false, addresses: maybe *const ConstantAddresses = null)
        where ends .cycles
        where ends .walk
        where ends .callsItself
        where ends .isLate
        where ends .isRecursive
        where ends .cycleOf
        where ends .order
        where ends .calls
        where ends .isKept
        where ends .callers
    {
        let count = module.functions.count
        reset(ref .callers, count, 0)
        reset(ref .isKept, count, false)
        for ref function, i in module.functions
        {
            .isKept[i] = function.isKept
        }

        .calls.clear()
        .firstCall.clear()
        for list, index in names.lists
        {
            .firstCall.add(cast(u32, .calls.count))
            for ref it in list.names where it.op == .Call or hasAddresses and it.op == .FuncAddress
            {
                .calls.add(it.index)
                .callers[it.index] += 1
            }

            if addresses
            {
                for target in addresses.targetsOf(index)
                {
                    .calls.add(target.index)
                    .callers[target.index] += 1
                }
            }
        }

        .firstCall.add(cast(u32, .calls.count))
        .order.clear()
        .cycles.clear()
        .cycles.add(0)
        reset(ref .cycleOf, count, 0)
        reset(ref .isRecursive, count, false)
        reset(ref .isLate, count, false)
        reset(ref .callsItself, count, false)
        .walk.start(count)
        for isKept in [true, false]
        {
            for i in cast(u32, count) where not .walk.isMet(i) and (.isKept[i] or not isKept)
            {
                .walk.enter(i, .firstCall[i])
                while not .walk.isOver()
                {
                    .advance(hasAddresses)
                }
            }
        }
    }

    // Returns how many calls to `function` the program holds, before any is replaced.
    mtd const callersOf(function: u32)->u32 => .callers[function]

    // Tells whether the program calls `function` in one place.
    mtd const hasOneCall(function: u32)->bool => .callers[function] == 1

    // Returns the functions that `function` calls.
    mtd const callsOf(function: u32)->[..] const u32 => .calls.toSlice()[.firstCall[function] until .firstCall[function + 1]]
}

private impl CallOrder
{
    // Follows one link of the function being visited, or ends its visit.
    mtd advance(hasAddresses: bool)
    {
        let visit    = .walk.current()
        let function = visit.item
        if visit.step != .firstCall[function + 1]
        {
            let callee = .calls[visit.step]
            visit.step += 1
            if callee != function and .isKept[callee] and not hasAddresses
            {
                .isLate[callee] = .isLate[callee] or not .walk.isMet(callee) or .walk.isOpen(callee)
            }
            else if not .walk.isMet(callee)
            {
                .walk.enter(callee, .firstCall[callee])
            }
            else
            {
                .walk.meet(callee)
                if callee == function
                {
                    .isRecursive[function] = true
                    .callsItself[function] = true
                }
            }

            return
        }

        let count = .walk.leave()
        for _ in count
        {
            let member = .walk.takeMember()
            .order.add(member)
            .cycleOf[member]     = cast(u32, .cycles.count - 1)
            .isRecursive[member] = .isRecursive[member] or count > 1
        }

        if count != 0
        {
            .cycles.add(cast(u32, .order.count))
        }
    }
}

// Replaces the calls to small functions by their code.
//
// Callees must be optimized before their callers, which [[Compiler.FunctionQueue]] ensures. What comes
// from a callee takes the position of the call, the only one that belongs to the source of the
// caller. What can stop the program keeps its own, so that a stop is reported where it happens.
struct Inliner
{
    private
    {
        newIndex:  Array!{u32}
        code:      Array!{IrInst}
        blocks:    Array!{IrBlock}
        chosen:    Array!{maybe *IrFunction}     // Code that replaces each call, in order, or null
        loopEdges: Array!{s32}     // Loops that start less those that end before each block
        original:  IrFunction      // Copy of a function that is inserted in itself
        liveness:  CallLiveness
        total:     RecursionTotal
        quick:     QuickPart
        shared:    u32 = NoValue     // Value of the callee that is one of the caller too

        budget:      u64                    // Instructions that the caller can still gain
        shares:      [MaxDepth + 1] u64     // Part of them that the calls in this number of loops can use
        asked:       u64                    // The same, for the functions that ask to be copied
        folded:      u64                    // The same, for those that the constants of the call make shorter
        constants:   Array!{bool}           // Values of the caller that are constants
        variables:   Array!{bool}           // Values of the caller that are addresses of stack variables
        isKnown:     Array!{bool}           // Values of a callee that the constants of a call give
        isCopied:    bool                   // The calls to look at come from copies, for a part
        bringsCalls: bool                   // A function chosen in a loop makes calls
        isRounded:   bool                   // A device rounds each operation of the copies, as in the caller
    }
}

private const MaxCalleeSize   = 24       // Instructions
private const MaxCallerSize   = 7        // Instructions of a function that makes calls
private const MaxAskedCaller  = 40       // The same, for a function that asks to be copied
private const MaxLoopSize     = 48       // Instructions of a function called in a loop
private const MaxLoopCaller   = 12       // The same, for one that always makes a call and that more than [[FewCallers]] calls name
private const FewCallers      = 4        // Calls to a function whose copies take little place
private const MaxPairSize     = 64       // The same, for one called in two places, that calls nothing
const MaxOnlySize     = 400      // Instructions of a function called in one place
private const MaxCalleeSlots  = 128      // Bytes of stack variables
private const MaxOnlySlots    = 4096     // The same, for a function called in one place, by one that does not call itself back
private const MaxInlinedSize  = 400      // Instructions of a function that asks to be copied
const MaxUnfoldedSize         = 160      // Instructions of a function that holds copies of itself
private const MaxQuickCalls   = 4        // Calls of a function to itself that get a copy of its short way
private const MaxDepth        = 3        // Loops around a call that make it more important than another one
private const KeptRegisters   = 6        // Registers that keep their value during a call
private const AlwaysInlined   = 6        // Instructions that cost no more than the call
private const MinGrowthBudget = 200      // Instructions a caller can always gain
private const MinAskedBudget  = 8000     // The same, for the functions that ask to be copied
private const MinFoldedBudget = 400      // The same, for those that the constants of the call make shorter
private const MaxFoldedSize   = 120      // Instructions of a function called in a loop with constants or variables
private const MaxPairFolded   = 240      // The same, for one called in two places
private const MinFolded       = 4        // Instructions that they must remove

impl Inliner
{
    // Replaces calls of function `index`, and tells whether there was one.
    //
    // `calls` holds the direct calls of the module, and `links` the functions whose address is taken too.
    mtd run(module: *IrModule, index: u32, calls, links: *const CallOrder, copies: *CycleCopies, reads: *Array!{u32})->bool
        where ends .blocks
        where .chosen keeps copies.functions
        where ends .code
        where .chosen keeps module.functions
        where ends module.functions
        where ends .constants
        where ends .isKnown
        where ends .loopEdges
        where ends .variables
        where ends reads.buffer
    {
        let function = ref module.functions[index]
        if calls.firstCall[index] == calls.firstCall[index + 1]
        {
            return false
        }

        .startBudgets(function)
        .isCopied = false
        if not .chooseCalls(module, function, index, calls, links, copies, reads)
        {
            return false
        }

        .replaceCalls(function)

        // A copy can bring to a loop a call that its function made once.
        if .bringsCalls
        {
            .isCopied = true
            if .chooseCalls(module, function, index, calls, links, copies, reads)
            {
                .replaceCalls(function)
            }
        }

        return true
    }

    // Replaces every call of function `index` to one that does not reach it, for a device. Tells whether there was one.
    mtd runAll(module: *IrModule, index: u32, links: *const CallOrder, reads: *Array!{u32})->bool
        where ends .blocks
        where ends reads.buffer
        where .chosen keeps module.functions
        where ends .code
        where ends module.functions
    {
        let function = ref module.functions[index]
        .newIndex.clear()
        .chosen.clear()
        var count = 0_u32
        var found = false
        for ref block in function.blocks
        {
            .newIndex.add(count)
            count += 1
            for at in block.first until block.first + block.count where function.code[at].op == .Call
            {
                let target = function.code[at].a
                let callee = ref module.functions[target]
                let isKept = links.isRecursive[target] or
                             links.cycleOf[target] == links.cycleOf[index] or
                             callee.blocks.isEmpty()
                .chosen.add(isKept ? null : callee)
                if isKept
                {
                    continue
                }

                reads.add(target << 2 | cast(u32, KeptRead.Output))
                count += cast(u32, callee.blocks.count) + 1
                found = true
            }
        }

        if found
        {
            .isRounded = function.isStrictFloat
            .replaceCalls(function)
            .isRounded = false
        }

        return found
    }

    // Does the same for the calls of function `index` that were found since, and the other ones left.
    mtd runAgain(module: *IrModule, index: u32, calls, links: *const CallOrder, copies: *CycleCopies, reads: *Array!{u32})->bool
        where .blocks keeps module
        where .code keeps module
        where module.functions keeps me
        where ends .blocks
        where ends .code
        where ends module.functions
        where .chosen keeps copies.functions
        where .chosen keeps module.functions
        where ends .constants
        where ends .isKnown
        where ends .loopEdges
        where ends .variables
        where ends reads.buffer
    {
        let function = ref module.functions[index]
        .startBudgets(function)
        .isCopied = true
        if not .chooseCalls(module, function, index, calls, links, copies, reads)
        {
            return false
        }

        .replaceCalls(function)
        return true
    }
}

private impl Inliner
{
    // Sets how much a function can grow, from its size now.
    mtd startBudgets(function: *const IrFunction)
    {
        .budget = Swag.max(function.code.count, MinGrowthBudget)
        .asked  = Swag.max(function.code.count, MinAskedBudget)
        .folded = Swag.max(function.code.count, MinFoldedBudget)
    }

    // Puts the functions chosen in the place of the calls.
    mtd replaceCalls(function: *IrFunction)
    {
        .code.clear()
        .blocks.clear()
        var call = 0_u32
        for ref block in function.blocks
        {
            var first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                let inst = function.code[at]
                if inst.op == .Call
                {
                    call += 1
                    let callee = .chosen[call - 1]
                    if callee
                    {
                        .insertCallee(function, callee, inst, first)
                        first = cast(u32, .code.count)
                        continue
                    }
                }

                deref append(ref .code) = inst
            }

            .endBlock(first)
        }

        function.exchangeBlocks(ref .code, ref .blocks)
    }
}

impl Inliner
{
    // Puts several levels of the calls that function `index` makes to itself in one call, and tells
    // whether there was one. `graph` must be built. Without room for that, it only does the short way before the calls.
    //
    // Each level keeps its values during the calls of the next ones, so their number stops at what
    // the registers can hold: writing them to memory costs as much as the calls.
    mtd unfold(function: *IrFunction, index: u32, graph: *FlowGraph)->bool
        where ends .blocks
        where ends .original.arguments
        where ends graph.loopOf
        where ends .total
        where ends .original
        where ends .liveness
        where ends .code
        where ends .quick
        where ends graph.loops
        where ends function.arguments
        where ends graph.stack
        where ends function.slots
        where ends function.values
    {
        var calls = 0_u64
        for ref inst in function.code where isCallTo(inst, index)
        {
            calls += 1
        }

        if calls == 0
        {
            return false
        }

        let size      = function.code.count
        var total     = size
        var remaining = calls
        if size * (calls + 1) <= MaxUnfoldedSize and sizeOfSlots(function) <= MaxCalleeSlots
        {
            let kept = Swag.max(.liveness.countKept(function, index, graph), 1)
            var held = kept
            .original = deref function
            .total.find(function, index)
            .shared = .total.value
            let level = Swag.max(.shared == NoValue ? kept : kept - 1, 1)

            // When it is little, what the first level keeps can go in memory: few calls out of all of them read it.
            let most = level <= KeptRegisters / 2 ? KeptRegisters + level : KeptRegisters
            while total + size * remaining <= MaxUnfoldedSize and held + level <= most
            {
                total     += size * remaining
                remaining *= calls
                held      += level
                .insertLevel(function, index)
            }

            .shared = NoValue
        }

        if total == size and calls <= MaxQuickCalls
        {
            graph.findLoops()
            if .quick.run(function, index, graph, ref .original)
            {
                graph.forgetValues()
                .insertLevel(function, index)
                return true
            }
        }

        return total != size
    }
}

private impl Inliner
{
    // Replaces the calls that `function` makes to itself by the code it had at the start.
    mtd insertLevel(function: *IrFunction, index: u32)
    {
        if .shared != NoValue
        {
            .total.absorbCalls(function, index)
        }

        .newIndex.clear()
        var next = 0_u32
        for ref block in function.blocks
        {
            .newIndex.add(next)
            next += 1
            for at in block.first until block.first + block.count where isCallTo(ref function.code[at], index)
            {
                next += cast(u32, .original.blocks.count) + 1
            }
        }

        .code.clear()
        .blocks.clear()
        for ref block in function.blocks
        {
            var first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                let inst = function.code[at]
                if isCallTo(inst, index)
                {
                    .insertCallee(function, ref .original, inst, first)
                    first = cast(u32, .code.count)
                }
                else
                {
                    .code.add(inst)
                }
            }

            .endBlock(first)
        }

        function.exchangeBlocks(ref .code, ref .blocks)
    }
}

private impl Inliner
{
    // Ends a block of the caller, whose last instruction still names the old blocks.
    mtd endBlock(first: u32)
    {
        closeBlock(ref .code, ref .blocks, first)
        {
            deref target = .newIndex[deref target]
        }
    }

    // Returns the code that can replace a call of function `index` to function `target`, or null.
    mtd codeOf(module: *IrModule, index, target: u32, calls, links: *const CallOrder, copies: *CycleCopies, depth: s32)->maybe *IrFunction
    {
        // Another thread can be changing a function that calls this one back, one that is kept, which nothing waits
        // for, or one that the code of a copy calls. This must be known before anything reads their code.
        let isSameCycle = links.cycleOf[target] == links.cycleOf[index]
        if target == index or
           module.functions[target].isKept or
           .isCopied and
           isSameCycle
        {
            return null
        }

        // An outer call can share arguments with the surrounding loops. Copy only its first
        // level, once the callee's cycle has finished. Its own calls stay in place.
        if calls.callsItself[target]
        {
            if depth < 2 or .isCopied or isSameCycle or calls.isRecursive[index]
            {
                return null
            }

            let callee = ref module.functions[target]
            if callee.paramCount < 2 or
               callee.paramCount > KeptRegisters or
               callee.code.count > MinGrowthBudget
            {
                return null
            }
        }

        return calls.isRecursive[target] and isSameCycle ? copies.copyOf(target) : ref module.functions[target]
    }

    // Shares what `function` can gain between its calls: those in the most loops run the most, and come first.
    mtd shareBudget(module: *IrModule, function: *IrFunction, index: u32, calls, links: *const CallOrder, copies: *CycleCopies)
    {
        var wanted: [MaxDepth + 1] u64
        var depth = 0_s32
        for ref block, i in function.blocks
        {
            depth += .loopEdges[i]
            for at in block.first until block.first + block.count where function.code[at].op == .Call
            {
                let target  = function.code[at].a
                let callee  = .codeOf(module, index, target, calls, links, copies, depth)
                let callers = .isCopied ? NoValue : calls.callers[target]
                if not callee or callee.isInlined or callee.isLocal and callers == 1
                {
                    continue
                }

                let size = callee.code.count
                if not isShort(callee, depth > 0) and
                   (calls.callsItself[target] or size <= sizeLimitOf(callee, callers, depth, calls.isRecursive[index])) and
                   sizeOfSlots(callee) <= slotLimitOf(callee, callers, calls.isRecursive[index])
                {
                    wanted[shareOf(depth)] += size
                }
            }
        }

        var left = .budget
        for i in MaxDepth + 1
        {
            let share = MaxDepth - i
            .shares[share] = left
            left -= Math.min(left, wanted[share])
        }
    }

    // Selects the calls to replace, and numbers the blocks as they will be afterwards.
    mtd chooseCalls(module: *IrModule, function: *IrFunction, index: u32, calls, links: *const CallOrder, copies: *CycleCopies, reads: *Array!{u32})->bool
    {
        .newIndex.clear()
        .chosen.clear()
        .findLoops(function)
        .bringsCalls = false
        .constants.clear()
        .shareBudget(module, function, index, calls, links, copies)
        var count = 0_u32
        var found = false
        var depth = 0_s32
        for ref block, i in function.blocks
        {
            depth += .loopEdges[i]
            .newIndex.add(count)
            count += 1
            for at in block.first until block.first + block.count where function.code[at].op == .Call
            {
                // Keep the search for the first differing byte until an inline wrapper reaches
                // its caller. The caller may only test the result against zero.
                let isDeferred = function.isInlined and
                                 function.returnType == .I32 and
                                 function.code[at].detail == ByteOrderCall
                let target = function.code[at].a
                let code   = isDeferred ? null : .codeOf(module, index, target, calls, links, copies, depth)
                if not code
                {
                    .chosen.add(code)
                    continue
                }

                let callee = code
                let isCopy = callee != ref module.functions[target]
                let size   = callee.code.count

                // Nothing tells how many times a call that comes from a copy is in the program.
                let callers = .isCopied ? NoValue : calls.callers[target]
                let isPair  = callee.isLocal and callers == 2
                let isFit   = calls.callsItself[target] or size <= sizeLimitOf(callee, callers, depth, calls.isRecursive[index])
                var chosen  = sizeOfSlots(callee) <= slotLimitOf(callee, callers, calls.isRecursive[index]) and
                              (isFit or
                               (depth > 0 and size <= (isPair ? MaxPairFolded : MaxFoldedSize)) or
                               (calls.isRecursive[index] and size <= (isPair ? MaxPairSize : MaxLoopSize)))
                if chosen and not isFit
                {
                    reads.add(target << 2 | cast(u32, isCopy ? KeptRead.Input : .Output))
                    let rest = .sizeWithConstants(function, callee, ref function.code[at])

                    // Constants that remove a third of a function called in two places are worth two versions of it, and so
                    // are they for one that is better called.
                    // A checked scanner can run at every level of a recursive descent.
                    let fitsLoop = rest <= .folded and
                                   (not isBetterCalled(callee, callers, depth) or rest * 3 <= size * 2) and
                                   (depth > 0 or isPair or fitsGuardedLoop(callee, size)) and
                                   (rest <= MaxLoopSize or
                                    (depth > 1 and
                                     rest < size and
                                     fitsGuardedLoop(callee, rest)))
                    chosen = fitsLoop or
                             (isPair and
                              rest <= .asked and
                              (rest * 3 <= size * 2 or (depth > 0 and hasByteSum(callee))))
                    if chosen
                    {
                        let left = fitsLoop ? ref .folded : ref .asked
                        deref left -= rest
                    }
                }
                else if chosen and not isShort(callee, depth > 0)
                {
                    // The copy of the only call adds no code to the program.
                    let isMoved = callee.isLocal and callers == 1
                    let left    = callee.isInlined or isMoved ? ref .asked : ref .shares[shareOf(depth)]
                    chosen = size <= deref left
                    if chosen
                    {
                        deref left -= size
                        .budget    -= callee.isInlined or isMoved ? 0 : size
                    }
                }

                .chosen.add(chosen ? callee : null)
                if chosen
                {
                    reads.add(target << 2 | cast(u32, isCopy ? KeptRead.Input : .Output))
                    count += cast(u32, callee.blocks.count) + 1
                    found = true
                    if depth > 0 and calls.firstCall[target] != calls.firstCall[target + 1]
                    {
                        .bringsCalls = true
                    }
                }
            }
        }

        return found
    }

    // Estimates the instructions that remain of `callee` once the constants that `call` gives it are known,
    // and once the stack variables whose address it gets can live in registers.
    mtd sizeWithConstants(function: *IrFunction, callee: *IrFunction, call: *const IrInst)->u64
    {
        if not .constants.count
        {
            reset(ref .constants, function.values.count, false)
            reset(ref .variables, function.values.count, false)
            for ref inst in function.code
            {
                if inst.op == .Const
                {
                    .constants[inst.dst] = true
                }
                else if inst.op == .SlotAddress
                {
                    .variables[inst.dst] = true
                }
                else if inst.op == .Copy
                {
                    // What a copied function received.
                    .constants[inst.dst] = .constants[inst.a]
                    .variables[inst.dst] = .variables[inst.a]
                }
            }
        }

        reset(ref .isKnown, callee.values.count, false)
        for i in callee.paramCount
        {
            .isKnown[i] = .constants[function.arguments[call.b + i]]
        }

        var folded, count: u64
        for ref inst in callee.code
        {
            if inst.op == .Const
            {
                .isKnown[inst.dst] = true
                count += 1
                continue
            }

            if (inst.op == .Load or inst.op == .Store) and .isVariable(function, callee, call, inst.a)
            {
                folded += 1
                continue
            }

            // What else reads memory or changes something stays.
            let traits = traitsOf(inst.op)
            if not (traits & .Writes) or not (traits & .ReadsA) or traits & (.LoadsMemory | .Effect)
            {
                continue
            }

            var isKnown = true
            visitReads(callee, inst)
            {
                isKnown = isKnown and .isKnown[deref operand]
            }

            if isKnown
            {
                .isKnown[inst.dst] = true
                folded += 1
            }
        }

        return folded < MinFolded ? callee.code.count : callee.code.count - folded - count
    }

    // Tells whether `value` of `callee` is a parameter that `call` gives the address of a stack variable.
    mtd isVariable(function: *IrFunction, callee: *IrFunction, call: *const IrInst, value: u32)->bool
    {
        return value < callee.paramCount and .variables[function.arguments[call.b + value]]
    }

    // Finds the blocks between the start of a loop and its last jump back: a front end writes them in
    // the order of the source.
    mtd findLoops(function: *IrFunction)
    {
        reset(ref .loopEdges, function.blocks.count + 1, 0)
        for ref block, i in function.blocks
        {
            let last = ref function.code[block.first + block.count - 1]
            if (last.op == .Jump or last.op == .Branch) and last.a <= i
            {
                .loopEdges[last.a] += 1
                .loopEdges[i + 1]  -= 1
            }

            if last.op == .Branch and last.b <= i
            {
                .loopEdges[last.b] += 1
                .loopEdges[i + 1]  -= 1
            }
        }
    }

    // Tells whether a caller only tests the result against zero. All its tests must read
    // the same constant, even if a loop gives the result several definitions.
    mtd testsZero(function: *IrFunction, value: u32)->bool
    {
        var zero = NoValue
        for ref inst in function.code
        {
            visitReads(function, inst)
            {
                if deref operand == value
                {
                    if inst.op != .Eq and inst.op != .Ne
                    {
                        return false
                    }

                    let other = inst.a == value ? inst.b : inst.a
                    if other == value or (zero != NoValue and zero != other)
                    {
                        return false
                    }

                    zero = other
                }
            }
        }

        if zero == NoValue or zero < function.paramCount
        {
            return false
        }

        var found = false
        for ref inst in function.code where inst.dst == zero and writesValue(inst)
        {
            if inst.op != .Const or inst.imm
            {
                return false
            }

            found = true
        }

        return found
    }

    // Ends the block that starts at `first` where `call` is, then adds the blocks of `callee`. What
    // comes next belongs to the block after them.
    mtd insertCallee(function: *IrFunction, callee: *IrFunction, call: IrInst, first: u32)
    {
        let firstValue    = cast(u32, function.values.count)
        let shared        = .shared
        let firstSlot     = cast(u32, function.slots.count)
        let firstArgument = cast(u32, function.arguments.count)
        let firstBlock    = cast(u32, .blocks.count) + 1
        let after         = firstBlock + cast(u32, callee.blocks.count)
        function.values.add(callee.values.toSlice())
        for slot in callee.slots
        {
            // The debugger only knows the variables of the caller.
            function.slots.add(IrSlot{size: slot.size, align: slot.align, layout: slot.layout})
        }

        for argument in callee.arguments
        {
            function.arguments.add(argument == shared ? shared : argument + firstValue)
        }

        for i in callee.paramCount
        {
            .emit(call, {op: .Copy, type: callee.values[i], dst: firstValue + i, a: function.arguments[call.b + i]})
        }

        .emit(call, {op: .Jump, dst: NoValue, a: firstBlock})
        .blocks.add(IrBlock{first, cast(u32, .code.count) - first})

        for ref block in callee.blocks
        {
            let start = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                var inst   = callee.code[at]
                // The caller only tests zero, so the wrapper can return a mismatch bit.
                if inst.op == .Call and inst.detail == ByteOrderCall and inst.type == .I32 and inst.imm == 3 and
                   inst.dst != NoValue and call.dst != NoValue and at + 2 == block.first + block.count and
                   callee.code[at + 1].op == .Return and callee.code[at + 1].a == inst.dst and
                   .testsZero(function, call.dst)
                {
                    let args  = function.arguments.toSlice()[firstArgument + inst.b until firstArgument + inst.b + 3]
                    let same  = function.addValue(.I8)
                    let zero  = function.addValue(.I8)
                    let other = function.addValue(.I8)
                    .emit(call, {op: .MemEqual, type: .I8, dst: same, a: args[0], b: args[1], imm: args[2]})
                    .emit(call, {op: .Const, type: .I8, dst: zero})
                    .emit(call, {op: .Eq, type: .I8, dst: other, a: same, b: zero})
                    .emit(call, {op: .ExtendU, type: .I32, dst: firstValue + inst.dst, a: other})
                    continue
                }

                let traits = traitsOf(inst.op)
                if inst.op == .Const and inst.dst == shared
                {
                    continue
                }

                if inst.op == .Return
                {
                    if call.dst != NoValue and inst.type != .Void
                    {
                        .emit(call, {op: .Copy, type: inst.type, dst: call.dst, a: inst.a + firstValue})
                    }

                    .emit(call, {op: .Jump, dst: NoValue, a: after})
                    continue
                }

                // The arguments of a call are already renumbered, only their place changes.
                if traits & .ReadsList
                {
                    inst.b += firstArgument
                    if inst.op == .CallIndirect
                    {
                        inst.a += firstValue
                    }
                }
                else
                {
                    visitReads(function, ref inst)
                    {
                        deref operand = deref operand == shared ? shared : deref operand + firstValue
                    }
                }

                if writesValue(ref inst)
                {
                    inst.dst = inst.dst == shared ? shared : inst.dst + firstValue
                }

                switch inst.op
                {
                case .SlotAddress:
                    inst.a += firstSlot

                case .Jump:
                    inst.a += firstBlock

                case .Branch:
                    inst.a += firstBlock
                    inst.b += firstBlock

                default:
                    break
                }

                .emit(call, inst)
            }

            .blocks.add(IrBlock{start, cast(u32, .code.count) - start})
            if .isRounded
            {
                roundFloats(.code.toSlice()[start until .code.count])
            }
        }
    }

    mtd emit(call, inst: IrInst)
    {
        let added   = append(ref .code)
        let canStop = inst.op == .Trap or traitsOf(inst.op) & .Divides
        deref added = inst
        if not canStop or inst.position == 0 or inst.position == NoValue
        {
            added.position = call.position
        }
    }
}

// A leaf called in nested loops can expose several checks on the caller's
// local variables. Discount each cold stop and its branch for the size
// limit, but charge the full copy against the caller's growth budget.
private func fitsGuardedLoop(callee: *const IrFunction, size: u64)->bool
{
    if size > MaxPairSize or makesCalls(callee)
    {
        return false
    }

    var hasBounds = false
    var stops     = 0_u64
    for ref inst in callee.code where inst.op == .Trap
    {
        hasBounds = hasBounds or inst.imm == cast(u8, IrTrap.Bounds)
        stops     += 1
    }

    return hasBounds and size <= MaxLoopSize + 2 * stops
}

// Tells whether `callee` is always copied in place of a call, since the call costs as much.
//
// In a loop, only what the processor has to do counts: neither the constants, nor the addresses, nor the return.
private func isShort(callee: *const IrFunction, isInLoop: bool)->bool
{
    if callee.code.count <= AlwaysInlined
    {
        return true
    }

    if not isInLoop or callee.code.count > AlwaysInlined * 3 or callee.blocks.count > 1
    {
        return false
    }

    var count = 0_u32
    for ref inst in callee.code
    {
        let isFree = inst.op == .Nop or
                     inst.op == .Const or
                     inst.op == .GlobalAddress or
                     inst.op == .SlotAddress or
                     inst.op == .Return
        count += isFree ? 0 : 1
        if isCall(inst.op)
        {
            return false
        }
    }

    return count <= AlwaysInlined
}

private func shareOf(depth: s32)->u32
{
    return depth < 0 ? 0 : depth > MaxDepth ? MaxDepth : cast(u32, depth)
}

private func isCallTo(inst: *const IrInst, index: u32)->bool => inst.op == .Call and inst.a == index

// Returns how many bytes of stack variables a function can have to be copied in place of one of its calls.
private func slotLimitOf(callee: *IrFunction, callers: u32, isInCycle: bool)->u64
{
    if callee.isInlined
    {
        return Swag.U64.Max
    }

    return callee.isLocal and callers == 1 and not isInCycle ? MaxOnlySlots : MaxCalleeSlots
}

// Returns how many instructions a function can have to be copied in place of one of its calls.
private func sizeLimitOf(callee: *IrFunction, callers: u32, depth: s32, isInCycle: bool)->u64
{
    // The copy of the only call replaces the function.
    if callee.isLocal and callers == 1
    {
        return callee.isInlined ? MaxInlinedSize : MaxOnlySize
    }

    if callee.isInlined
    {
        return depth > 0 or not makesCalls(callee) ? MaxInlinedSize : MaxAskedCaller
    }

    // The caller then keeps in registers the variables of the module that the function writes, such as the position of a
    // parser. A function that calls itself back runs often too.
    if callee.isLocal and callers == 2 and (depth > 0 or isInCycle) and writesVariable(callee)
    {
        return MaxPairSize
    }

    if depth > 0
    {
        return isBetterCalled(callee, callers, depth) ? MaxLoopCaller : MaxLoopSize
    }

    // The calls that such a function makes cost more than the one to it.
    return makesCalls(callee) ? MaxCallerSize : MaxCalleeSize
}

// Returns a number that changes with what a call depends on when nothing reads the code of `callee` for it.
func outlineOfSize(callee: *const IrFunction, callers: u32)->u64
{
    if callee.isKept
    {
        return 0
    }

    let isCalledOnce  = callers == 1
    let isCalledTwice = callers == 2
    let isLarge       = callee.isInlined or callee.isLocal and isCalledOnce
    let limit         = Math.max(cast(u64, isCalledTwice ? MaxPairFolded : MaxFoldedSize), isLarge ? Math.max(MaxInlinedSize, MaxOnlySize) : MinGrowthBudget)
    let size          = Math.min(callee.code.count, limit + 1)
    return (size << 7) |
           (isCalledTwice and callee.isLocal ? 4_u64 : 0) |
           (isShort(callee, true) ? 32_u64 : 0) |
           (isCalledTwice and callee.isLocal and writesVariable(callee) ? 8_u64 : 0) |
           (makesCalls(callee) ? 1_u64 : 0) |
           (callers > FewCallers and alwaysCalls(callee) ? 64_u64 : 0) |
           (sizeOfSlots(callee) > MaxCalleeSlots ? 2_u64 : 0) |
           (callee.isLocal and isCalledOnce and sizeOfSlots(callee) > MaxOnlySlots ? 16_u64 : 0)
}

// Tells whether two copies of a function are better than two calls to it, where it runs often.
private func writesVariable(function: *const IrFunction)->bool
{
    if function.code.count > MaxPairSize or makesCalls(function)
    {
        return false
    }

    for ref store in function.code where store.op == .Store
    {
        for ref inst in function.code where inst.op == .GlobalAddress and inst.dst == store.a
        {
            return true
        }
    }

    return false
}

// Tells whether a call in a single loop is better left as it is. The function makes another call each time it runs, which costs
// more than the one to it, and its many callers would each hold a copy. In deeper loops, the call itself counts.
private func isBetterCalled(callee: *const IrFunction, callers: u32, depth: s32)->bool
{
    return depth == 1 and callers > FewCallers and callee.code.count > MaxLoopCaller and alwaysCalls(callee)
}

// Tells whether every way through a function makes a call.
private func alwaysCalls(function: *const IrFunction)->bool
{
    const MaxBlocks = 64_u64
    if function.blocks.count > MaxBlocks
    {
        return false
    }

    var seen = 1_u64
    var left = 1_u64
    while left
    {
        let at    = Swag.trailingZeros(left)
        let block = ref function.blocks[at]
        left &= left - 1

        var hasCall = false
        for i in block.first until block.first + block.count where isCall(function.code[i].op)
        {
            hasCall = true
            break
        }

        if hasCall
        {
            continue
        }

        let last = function.terminatorOf(cast(u32, at))
        if last.op == .Return
        {
            return false
        }

        let next = successorsOf(last)
        for target, i in [next.first, next.second] where i < next.count
        {
            let bit = 1_u64 << target
            left |= bit & ~seen
            seen |= bit
        }
    }

    return true
}

private func makesCalls(function: *const IrFunction)->bool
{
    for ref inst in function.code where isCall(inst.op)
    {
        return true
    }

    return false
}

private func sizeOfSlots(function: *const IrFunction)->u64
{
    var size = 0_u64
    for ref slot in function.slots
    {
        size += slot.size
    }

    return size
}

// Inlining exposes the allocation behind each row to LoopGuardMover.
private func hasByteSum(f: *IrFunction)->bool
{
    if f.code.count > 128 or makesCalls(f)
    {
        return false
    }

    for block in cast(u32, f.blocks.count) where startsByteSum(f, block)
    {
        return true
    }

    return false
}
