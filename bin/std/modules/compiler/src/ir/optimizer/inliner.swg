#global internal

using Core

// Orders functions so that each one comes after the ones it calls, and tells which are recursive.
struct CallOrder
{
    order:       Array!{u32}
    isRecursive: Array!{bool}

    private
    {
        firstCall: Array!{u32}     // Where the calls of each function start in `calls`
        calls:     Array!{u32}
        number:    Array!{u32}     // Order of the visit of each function, or `NoValue`
        low:       Array!{u32}     // Earliest function each one reaches
        isOpen:    Array!{bool}
        open:      Array!{u32}
        visits:    Array!{Visit}
    }
}

private struct Visit
{
    function: u32
    call:     u32     // Next call to follow
}

impl CallOrder
{
    // Reads the direct calls of `module`, and orders its functions as Tarjan does.
    mtd build(module: *const IrModule)
    {
        let count = module.functions.count
        .calls.clear()
        .firstCall.clear()
        for ref function in module.functions
        {
            .firstCall.add(cast(u32, .calls.count))
            for ref inst in function.code where inst.op == .Call
            {
                .calls.add(inst.a)
            }
        }

        .firstCall.add(cast(u32, .calls.count))
        .order.clear()
        .open.clear()
        .visits.clear()
        reset(ref .isRecursive, count, false)
        reset(ref .number, count, NoValue)
        reset(ref .low, count, 0)
        reset(ref .isOpen, count, false)

        var clock = 0_u32
        for i in cast(u32, count) where .number[i] == NoValue
        {
            .enter(i, ref clock)
            while .visits.count != 0
            {
                .advance(ref clock)
            }
        }
    }
}

private impl CallOrder
{
    mtd enter(function: u32, clock: *u32)
    {
        .number[function] = deref clock
        .low[function]    = deref clock
        .isOpen[function] = true
        deref clock       += 1
        .open.add(function)
        .visits.add(Visit{function, .firstCall[function]})
    }

    // Follows one call of the function being visited, or ends its visit.
    mtd advance(clock: *u32)
    {
        let visit    = .visits.backPtr()
        let function = visit.function
        if visit.call != .firstCall[function + 1]
        {
            let callee = .calls[visit.call]
            visit.call += 1
            if .number[callee] == NoValue
            {
                .enter(callee, clock)
            }
            else if .isOpen[callee]
            {
                .low[function] = Swag.min(.low[function], .number[callee])
                if callee == function
                {
                    .isRecursive[function] = true
                }
            }

            return
        }

        discard .visits.popBack()
        if .visits.count != 0
        {
            let caller = .visits.back().function
            .low[caller] = Swag.min(.low[caller], .low[function])
        }

        if .low[function] != .number[function]
        {
            return
        }

        // Everything opened since is in the same cycle.
        let isCycle = .open.back() != function
        for
        {
            let member = .open.popBack()
            .isOpen[member] = false
            .order.add(member)
            if isCycle
            {
                .isRecursive[member] = true
            }

            if member == function
            {
                break
            }
        }
    }
}

// Replaces the calls to small functions by their code.
//
// Callees must be optimized before their callers, which [[Compiler.CallOrder]] gives. What comes
// from a callee takes the position of the call, the only one that belongs to the source of the
// caller.
struct Inliner
{
    private
    {
        newIndex: Array!{u32}
        code:     Array!{IrInst}
        blocks:   Array!{IrBlock}
        chosen:   Array!{bool}     // Tells which of the calls, in order, are replaced
        original: IrFunction       // Copy of a function that is inserted in itself
    }
}

private const MaxCalleeSize   = 24      // Instructions
private const MaxCalleeSlots  = 128     // Bytes of stack variables
private const AlwaysInlined   = 6       // Instructions that cost no more than the call
private const MinGrowthBudget = 200     // Instructions a caller can always gain

impl Inliner
{
    // Replaces calls of function `index`, and tells whether there was one.
    mtd run(module: *IrModule, index: u32, calls: *const CallOrder)->bool
    {
        let function = ref module.functions[index]
        if calls.firstCall[index] == calls.firstCall[index + 1]
        {
            return false
        }

        if not .chooseCalls(module, function, index, calls)
        {
            return false
        }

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
                    if .chosen[call - 1]
                    {
                        .insertCallee(function, ref module.functions[inst.a], inst, first)
                        first = cast(u32, .code.count)
                        continue
                    }
                }

                .code.add(inst)
            }

            .endBlock(first)
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
        return true
    }
}

impl Inliner
{
    // Replaces the only call that function `index` makes to itself by its code, once: half of the
    // calls are gone. Returns false when it is too large or makes several.
    mtd runOnItself(function: *IrFunction, index: u32)->bool
    {
        var count = 0_u32
        for ref inst in function.code where inst.op == .Call and inst.a == index
        {
            count += 1
        }

        if count != 1 or not isSmall(function)
        {
            return false
        }

        .original = deref function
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
        for ref block in .original.blocks
        {
            var first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                let inst = .original.code[at]
                if isCallTo(ref inst, index)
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

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
        return true
    }
}

private impl Inliner
{
    // Ends a block of the caller, whose last instruction still names the old blocks.
    mtd endBlock(first: u32)
    {
        let last = .code.backPtr()
        if last.op == .Jump or last.op == .Branch
        {
            last.a = .newIndex[last.a]
        }

        if last.op == .Branch
        {
            last.b = .newIndex[last.b]
        }

        .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
    }

    // Selects the calls to replace, and numbers the blocks as they will be afterwards.
    mtd chooseCalls(module: *IrModule, function: *IrFunction, index: u32, calls: *const CallOrder)->bool
    {
        .newIndex.clear()
        .chosen.clear()
        var budget = Swag.max(function.code.count, MinGrowthBudget)
        var count  = 0_u32
        var found  = false
        for ref block in function.blocks
        {
            .newIndex.add(count)
            count += 1
            for at in block.first until block.first + block.count where function.code[at].op == .Call
            {
                let target = function.code[at].a
                let callee = ref module.functions[target]
                let size   = callee.code.count
                var chosen = target != index and
                             not calls.isRecursive[target] and
                             not callee.isKept and
                             isSmall(callee) and
                             (function.isStrictFloat or not needsStrictFloat(callee))
                if chosen and size > AlwaysInlined
                {
                    chosen = size <= budget
                    if chosen
                    {
                        budget -= size
                    }
                }

                .chosen.add(chosen)
                if chosen
                {
                    count += cast(u32, callee.blocks.count) + 1
                    found = true
                }
            }
        }

        return found
    }

    // Ends the block that starts at `first` where `call` is, then adds the blocks of `callee`. What
    // comes next belongs to the block after them.
    mtd insertCallee(function, callee: *IrFunction, call: IrInst, first: u32)
    {
        let firstValue    = cast(u32, function.values.count)
        let firstSlot     = cast(u32, function.slots.count)
        let firstArgument = cast(u32, function.arguments.count)
        let firstBlock    = cast(u32, .blocks.count) + 1
        let after         = firstBlock + cast(u32, callee.blocks.count)
        function.values.add(callee.values.toSlice())
        function.slots.add(callee.slots.toSlice())
        for argument in callee.arguments
        {
            function.arguments.add(argument + firstValue)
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
                let traits = traitsOf(inst.op)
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
                        deref operand += firstValue
                    }
                }

                if writesValue(ref inst)
                {
                    inst.dst += firstValue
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
        }
    }

    mtd emit(call, inst: IrInst)
    {
        .code.add(inst)
        .code.backPtr().position = call.position
    }
}

private func isCallTo(inst: *const IrInst, index: u32)->bool => inst.op == .Call and inst.a == index

// Tells whether a caller that is not strict could round once a product and a sum of `callee`, which are
// rounded one after the other in it.
private func needsStrictFloat(callee: *const IrFunction)->bool
{
    var hasProduct, hasSum: bool
    for ref inst in callee.code where callee.isStrictFloat
    {
        hasProduct = hasProduct or inst.op == .MulF
        hasSum     = hasSum or inst.op == .AddF or inst.op == .SubF
    }

    return hasProduct and hasSum
}

private func isSmall(callee: *const IrFunction)->bool
{
    if callee.code.count > MaxCalleeSize
    {
        return false
    }

    var size = 0_u64
    for ref slot in callee.slots
    {
        size += slot.size
    }

    return size <= MaxCalleeSlots
}
