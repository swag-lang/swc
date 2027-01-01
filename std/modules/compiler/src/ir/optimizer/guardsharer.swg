#global internal

using Core

// Shares the checks of borrowed values between the writes near one address.
//
// ```text
// guard(p, 8); [p] = a; guard(p + 8, 8); [p + 8] = b      // both go to the runtime
// free = guard(p, 8); [p] = a; if not free { guard(p + 8, 8) }; [p + 8] = b
// ```
//
// The runtime answers that no call holds anything in the [[SharedBytes]] that follow the address, or it checks the write
// alone. In the first case the next writes in these bytes need no call. In the other one each write is checked where it is,
// with its own place in the source. A write in bytes that an earlier guard checked needs nothing at all.
//
// This stays true until something can hold another value: the function itself, or any code after an operation that another
// thread can wait for. A function gives back all that its calls hold before it returns. One that takes a value and has no
// such operation is still left out, so nothing here depends on how the record of a borrow is given back.
//
// Call it after the optimizer, when each address is computed once, and before [[Compiler.splitEntries]]. At most `workers`
// threads take part, or one per processor when it is zero, and the result does not depend on their number.
func shareWriteGuards(module: *IrModule, workers = 0_u32)
{
    var calls: GuardCalls
    if not calls.find(module)
    {
        return
    }

    forEachGroup(module.functions.count, workersFor(module, workers), func|module, ref calls|(start, end: u64)
    {
        var sharer:   GuardSharer
        var deadCode: DeadCodeEliminator
        for i in start until end
        {
            let function = ref module.functions[i]
            if sharer.run(function, ref calls)
            {
                deadCode.run(module, function)
                deadCode.compact(function)
            }
        }
    })
}

// Bytes from the address of a write that the runtime looks at in one test: at least the end of a block of 64 bytes and the
// next one. `__valueBorrowIsApart` states it.
private const SharedBytes = 65_u64

// Tells what the functions of a module do with borrowed values.
private struct GuardCalls
{
    guard:     u32 = NoValue     // Function that checks a write
    canBorrow: Array!{bool}      // A call can let another value be held, in this thread or in another one
}

private impl GuardCalls
{
    // Returns false when no write is checked.
    mtd find(module: *const IrModule)->bool
    {
        for ref function, i in module.functions where function.name == "Swag.__guardWrite"
        {
            .guard = cast(u32, i)
        }

        if .guard == NoValue
        {
            return false
        }

        .canBorrow.resize(module.functions.count)
        var quiet: Array!{bool}     // Functions of the checks, which only look at what is held or give it back
        quiet.reserve(module.functions.count)
        for ref function in module.functions
        {
            quiet.add(isQuietCheck(function.name))
        }

        var hasChanged = true
        while hasChanged
        {
            hasChanged = false
            for ref function, i in module.functions where not .canBorrow[i] and not quiet[i]
            {
                for ref inst in function.code where .isBarrier(inst)
                {
                    .canBorrow[i] = true
                    hasChanged    = true
                    break
                }
            }
        }

        return true
    }

    // Returns whether another value can be held after an instruction.
    mtd const isBarrier(inst: *const IrInst)->bool
        => inst.op == .Call ? .canBorrow[inst.a] : isCall(inst.op) or isAtomic(inst.op) or inst.op == .Device
}

private func isQuietCheck(name: string)->bool
{
    switch name
    {
    case "Swag.__guardWrite", "Swag.__guardRange", "Swag.__valueBorrowWrite",
         "Swag.__valueBorrowLeave", "Swag.__BorrowRecord.opDrop":
        return true

    default: return false
    }
}

// A check of a write of constant size.
private struct WriteGuard
{
    at:     u32     // Its call
    base:   u32     // Value from which its address is computed
    offset: s64     // Constant distance from `base`
    size:   u64
    leader: u32 = NoValue     // Guard whose answer it uses, or `NoValue`
    result: u32 = NoValue     // Answer that the others read, once one needs it
    isGone: bool     // An earlier one checked the same bytes
}

private struct GuardSharer
{
    graph:   FlowGraph
    cfg:     CfgSimplifier
    guards:  Array!{WriteGuard}
    guardAt: Array!{u32}      // For each instruction, its guard or `NoValue`
    isBase:  Array!{bool}     // For each value, whether a guard computes its address from it
    words:   u64              // Words of a set of guards
    outs:    Array!{u64}      // Guards done and still true at the end of each block
    current: Array!{u64}
    code:    Array!{IrInst}
    rare:    Array!{IrInst}     // Checks that depend on another one, for after the rest of the code
    blocks:  Array!{IrBlock}
}

private impl GuardSharer
{
    // More guards than this in one function are left as they are.
    const MaxGuards = 4096_u64

    // Returns whether a check goes or depends on another one.
    mtd run(f: *IrFunction, calls: *const GuardCalls)->bool
    {
        .guards.clear()
        var count = 0_u64
        for ref inst in f.code where inst.op == .Call and inst.a == calls.guard
        {
            count += 1
        }

        if count < 2 or count > MaxGuards
        {
            return false
        }

        // The passes before this one can leave blocks that nothing goes to.
        discard .cfg.run(f)
        .graph.forgetValues()
        .graph.build(f)
        let known = .graph.describeValues(f)
        .findGuards(f, known, calls.guard)
        if .guards.count < 2
        {
            return false
        }

        .follow(f, calls)
        if not .choose(f, calls)
        {
            return false
        }

        .rewrite(f, known)
        .graph.forgetValues()
        return true
    }

    mtd findGuards(f: *const IrFunction, known: *const Definitions, guard: u32)
    {
        reset(ref .guardAt, f.code.count, NoValue)
        reset(ref .isBase, f.values.count, false)
        for ref inst, i in f.code where inst.op == .Call and inst.a == guard and inst.detail != GuardQuery and inst.imm == 3
        {
            let size = f.arguments[inst.b + 1]
            if known.isVariable[size] or known.at[size] == NoValue
            {
                continue
            }

            let bytes = f.code[known.at[size]]
            if bytes.op != .Const or bytes.imm == 0 or bytes.imm > SharedBytes
            {
                continue
            }

            // A variable can change after the address is computed from it.
            const MaxSteps = 8
            var base   = f.arguments[inst.b]
            var offset = 0_s64
            for _ in MaxSteps where not known.isVariable[base] and known.at[base] != NoValue
            {
                let step = f.code[known.at[base]]
                if step.op != .Add and step.op != .Copy or known.isVariable[step.a]
                {
                    break
                }

                if step.op == .Add
                {
                    if known.isVariable[step.b] or known.at[step.b] == NoValue
                    {
                        break
                    }

                    let distance = f.code[known.at[step.b]]
                    if distance.op != .Const or distance.imm > cast(u64, Swag.S32.Max)
                    {
                        break
                    }

                    offset += cast(s64, distance.imm)
                }

                base = step.a
            }

            .isBase[base] = true
            .guardAt[i]   = cast(u32, .guards.count)
            .guards.add(WriteGuard{at: cast(u32, i), base: base, offset: offset, size: bytes.imm})
        }
    }

    // Finds the guards that are done at the end of each block, whatever the path.
    mtd follow(f: *IrFunction, calls: *const GuardCalls)
    {
        .words = (.guards.count + 63) / 64
        reset(ref .outs, f.blocks.count * .words, Swag.U64.Max)
        var hasChanged = true
        while hasChanged
        {
            hasChanged = false
            for block in .graph.order
            {
                .enter(block)
                let it = f.blocks[block]
                for at in it.first until it.first + it.count
                {
                    .pass(f, calls, at)
                }

                for i in .words
                {
                    let out = ref .outs[block * .words + i]
                    hasChanged = hasChanged or deref out != .current[i]
                    deref out  = .current[i]
                }
            }
        }
    }

    // Starts from what every block before `block` has.
    mtd enter(block: u32)
    {
        let before = .graph.predecessorsOf(block)
        reset(ref .current, .words, block == 0 or before.count == 0 ? 0_u64 : Swag.U64.Max)
        for other in before
        {
            for i in .words
            {
                .current[i] &= .outs[other * .words + i]
            }
        }
    }

    // Applies an instruction to `current`.
    mtd pass(f: *const IrFunction, calls: *const GuardCalls, at: u32)
    {
        let inst = ref f.code[at]
        if calls.isBarrier(inst)
        {
            for i in .words
            {
                .current[i] = 0
            }
        }
        else if writesValue(inst) and .isBase[inst.dst]
        {
            for ref guard, i in .guards where guard.base == inst.dst
            {
                .current[i / 64] &= ~(1_u64 << (i % 64))
            }
        }

        let own = .guardAt[at]
        if own != NoValue
        {
            .current[own / 64] |= 1_u64 << (own % 64)
        }
    }

    // Decides what each guard becomes. Returns false when they all stay.
    //
    // The order visits a guard after those that every path to it goes through.
    mtd choose(f: *IrFunction, calls: *const GuardCalls)->bool
    {
        var result = false
        for block in .graph.order
        {
            .enter(block)
            let it = f.blocks[block]
            for at in it.first until it.first + it.count
            {
                if .guardAt[at] != NoValue
                {
                    result = .judge(.guardAt[at]) or result
                }

                .pass(f, calls, at)
            }
        }

        return result
    }

    mtd judge(index: u32)->bool
    {
        let own = ref .guards[index]
        for ref other, i in .guards where i != index and other.base == own.base and .current[i / 64] >> (i % 64) & 1 != 0
        {
            if other.offset > own.offset
            {
                continue
            }

            let distance = cast(u64, own.offset - other.offset)
            if distance + own.size <= other.size
            {
                own.isGone = true
                return true
            }

            // Only a guard that is always called has an answer.
            if distance + own.size <= SharedBytes and other.leader == NoValue and not other.isGone
            {
                own.leader = cast(u32, i)
            }
        }

        return own.leader != NoValue
    }

    // Writes the code again. The guards that depend on another one go in blocks after all the others.
    mtd rewrite(f: *IrFunction, known: *const Definitions)
    {
        for ref guard in .guards where guard.leader != NoValue and not guard.isGone
        {
            let leader = ref .guards[guard.leader]
            if leader.result == NoValue
            {
                leader.result = f.addValue(.I8)
            }
        }

        // The blocks keep the order of the code, as the other passes need.
        var places: Array!{u32}     // New index of each block
        var count = 0_u32
        for ref block in f.blocks
        {
            places.add(count)
            count += 1
            for at in block.first until block.first + block.count where .isShared(at)
            {
                count += 1
            }
        }

        .code.clear()
        .blocks.clear()
        .rare.clear()
        var rareBlocks: Array!{IrBlock}
        for ref block in f.blocks
        {
            var first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                var inst  = f.code[at]
                let index = .guardAt[at]
                if .isShared(at)
                {
                    let next  = cast(u32, .blocks.count + 1)
                    let other = count + cast(u32, rareBlocks.count)
                    .code.add(IrInst{op: .Branch, type: .I8, dst: .guards[.guards[index].leader].result, a: next, b: other, position: inst.position})
                    .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
                    first = cast(u32, .code.count)

                    let start = cast(u32, .rare.count)
                    .addRare(f, known, ref inst)
                    .rare.add(IrInst{op: .Jump, type: .Void, dst: NoValue, a: next, b: NoValue, position: inst.position})
                    rareBlocks.add(IrBlock{start, cast(u32, .rare.count) - start})
                    continue
                }

                if index != NoValue and .guards[index].isGone
                {
                    continue
                }

                if index != NoValue and .guards[index].result != NoValue
                {
                    inst.type = .I8
                    inst.dst  = .guards[index].result
                }
                else if inst.op == .Jump or inst.op == .Branch
                {
                    inst.a = places[inst.a]
                    inst.b = inst.op == .Branch ? places[inst.b] : inst.b
                }

                .code.add(inst)
            }

            .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
        }

        let first = cast(u32, .code.count)
        .code.add(.rare.toSlice())
        for block in rareBlocks
        {
            .blocks.add(IrBlock{first + block.first, block.count})
        }

        f.exchangeBlocks(ref .code, ref .blocks)
    }

    // Returns whether an instruction is a guard that uses the answer of another one.
    mtd const isShared(at: u32)->bool
    {
        let index = .guardAt[at]
        return index != NoValue and not .guards[index].isGone and .guards[index].leader != NoValue
    }

    // Adds a call that is rarely made, with what only its arguments need.
    mtd addRare(f: *IrFunction, known: *const Definitions, call: *const IrInst)
    {
        let first = cast(u32, f.arguments.count)
        for i in 3_u32
        {
            var value = f.arguments[call.b + i]
            if not known.isVariable[value] and known.at[value] != NoValue
            {
                var from = f.code[known.at[value]]
                if from.op == .Add and
                   not known.isVariable[from.a] and
                   not known.isVariable[from.b] and
                   known.at[from.b] != NoValue and
                   f.code[known.at[from.b]].op == .Const
                {
                    var distance = f.code[known.at[from.b]]
                    distance.dst = f.addValue(f.values[distance.dst])
                    .rare.add(distance)
                    from.b   = distance.dst
                    from.dst = f.addValue(f.values[value])
                    .rare.add(from)
                    value = from.dst
                }
                else if from.op == .Const or from.op == .GlobalAddress
                {
                    from.dst = f.addValue(f.values[value])
                    .rare.add(from)
                    value = from.dst
                }
            }

            f.arguments.add(value)
        }

        var copy = deref call
        copy.b = first
        .rare.add(copy)
    }
}
