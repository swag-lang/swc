#global public

using Core

// Separates the short way through a function from the rest of its code.
//
// Many functions look at one thing and return at once, most of the time. When what follows calls other functions, the code saves
// many registers first, even to return at once. The rest becomes another function, that the first one ends by calling: the
// machine code jumps there, and the short way needs no frame.
//
// It adds functions at the end of the module. Call it after the optimizer, and not when a debugger shows the variables. A program for
// Windows passes fewer values in registers.
//
// At most `workers` threads take part, or one per processor when it is zero, and the result does not depend on their number.
func splitEntries(module: *IrModule, isWindows: bool, workers = 0_u32)
    where ends module.functions
{
    let count = module.functions.count
    var found: Array!{Array!{SplitRest}}
    found.resize((count + GroupSize - 1) / GroupSize)
    forEachGroup(count, workersFor(module, workers), func|module, ref found, isWindows|(start, end: u64)
    {
        var splitter: EntrySplitter
        var deadCode: DeadCodeEliminator
        var cfg:      CfgSimplifier
        splitter.isWindows = isWindows
        for i in start until end
        {
            var rest: IrFunction
            if not splitter.run(ref module.functions[i], cast(u32, i), ref rest)
            {
                continue
            }

            for function in [ref module.functions[i], ref rest]
            {
                discard cfg.run(function)
                deadCode.compact(function)
                function.fit()
            }

            found[start / GroupSize].add(SplitRest{cast(u32, i), #move rest})
        }
    })

    // The new functions follow the order of those that they come from.
    for ref list in found
    {
        for ref it in list
        {
            for function in [ref module.functions[it.function], ref it.rest]
            {
                for ref inst in function.code where inst.op == .Call and inst.a == NoValue
                {
                    inst.a = cast(u32, module.functions.count)
                }
            }

            module.functions.add(#move it.rest)
        }
    }
}

// The second part of a function that [[Compiler.splitEntries]] cuts.
private struct SplitRest
{
    function: u32     // Index of the first part. Both call the second one `NoValue` until all are known
    rest:     IrFunction
}

private const MaxExits       = 3_u32     // Places of the rest where the short way can lead
private const MaxMoves       = 1_u32     // Values that change of register on the way to the rest
private const MaxEntryBlocks = 16_u32
private const MaxEntryInsts  = 40_u32

private struct EntrySplitter
{
    skipper:   EntrySkipper
    isWindows: bool
    arrivals:  Array!{u32}      // Jumps to each block
    seen:      Array!{u32}      // The ones that come from the short way
    places:    Array!{u32}      // New index of each block, or `NoValue`
    inRest:    Array!{bool}     // Blocks of the rest
    pending:   Array!{u32}
    writes:    Array!{u32}     // Definitions of each value
    origins:   Array!{u32}     // Instruction of the short way that writes each value, or `NoValue`
    isPassed:  Array!{bool}
    passed:    Array!{u32}     // Values that the rest receives
    repeated:  Array!{u32}     // Instructions of the short way that the rest does again
    entry:     Array!{u32}     // Blocks of the short way
    exits:     [MaxExits] u32
    exitCount: u32
    code:      Array!{IrInst}
    blocks:    Array!{IrBlock}
}

private impl EntrySplitter
{
    // Cuts `function`, of index `index`, in two, and tells whether it did. `rest` receives the second part, which the first one
    // calls `NoValue`.
    mtd run(function: *IrFunction, index: u32, rest: *IrFunction)->bool
    {
        if function.blocks.count < 3 or
           function.isWindows or
           function.isOpening or
           function.findsContext or
           function.words[0] != .Void or
           not function.shown.isEmpty() or
           not .isLight(function, 0)
        {
            return false
        }

        .countArrivals(function)
        if .arrivals[0] or
           not .findEntry(function) or
           not .findRest(function) or
           not .findPassed(function)
        {
            return false
        }

        if .exitCount == 1
        {
            let cut = EntryCut{index, .exits[0], .entry.toSlice(), .passed.toSlice(), ref .arrivals, ref .writes, ref .origins, ref .isPassed, ref .inRest}
            .skipper.run(function, ref cut)
        }

        .buildRest(function, rest)
        .buildEntry(function)
        return true
    }

    // Tells whether a block does nothing that needs a frame.
    mtd const isLight(function: *const IrFunction, index: u32)->bool
    {
        let block = function.blocks[index]
        for i in block.first until block.first + block.count
        {
            let inst = ref function.code[i]
            switch inst.op
            {
            case .Call, .CallHost, .CallIndirect, .MemCopy, .MemZero,
                 .MemEqual, .Trap, .Breakpoint, .Vector, .Packed:
                return false

            default: break
            }

            if isAtomic(inst.op)
            {
                return false
            }
        }

        return true
    }

    // Tells whether a block only returns, or almost: each part has its own then.
    mtd const isShortReturn(function: *const IrFunction, index: u32)->bool
    {
        const MaxInsts = 3_u32
        let block = function.blocks[index]
        return block.count <= MaxInsts and
               function.code[block.first + block.count - 1].op == .Return and
               .isLight(function, index)
    }

    mtd countArrivals(function: *IrFunction)
    {
        reset(ref .arrivals, function.blocks.count, 0)
        for i in cast(u32, function.blocks.count)
        {
            let next = successorsOf(function.terminatorOf(i))
            for k in next.count
            {
                .arrivals[k ? next.second : next.first] += 1
            }
        }
    }

    // Finds the blocks of the short way: only it leads to them, and one of its ends returns.
    mtd findEntry(function: *IrFunction)->bool
    {
        reset(ref .seen, function.blocks.count, 0)
        .entry.clear()
        var kept  = 0_u64
        var insts = 0_u32
        for i in cast(u32, function.blocks.count)
        {
            if i and (not .seen[i] or .seen[i] != .arrivals[i] or not .isLight(function, i))
            {
                continue
            }

            insts += function.blocks[i].count
            if .entry.count == MaxEntryBlocks or insts > MaxEntryInsts
            {
                break
            }

            .entry.add(i)
            let next = successorsOf(function.terminatorOf(i))
            for k in next.count
            {
                .seen[k ? next.second : next.first] += 1
            }

            if .findExits(function)
            {
                kept = .entry.count
            }
        }

        .entry.resize(kept)
        return kept != 0 and .findExits(function)
    }

    // Finds where the short way leads, and tells whether it is of use.
    mtd findExits(function: *IrFunction)->bool
    {
        var returns = false
        .exitCount = 0
        for block in .entry
        {
            let next = successorsOf(function.terminatorOf(block))
            returns = returns or next.count == 0
            for k in next.count
            {
                let target = k ? next.second : next.first
                if .isEntry(target)
                {
                    continue
                }

                if .isShortReturn(function, target)
                {
                    returns = true
                    continue
                }

                var isKnown = false
                for i in .exitCount
                {
                    isKnown = isKnown or .exits[i] == target
                }

                if isKnown
                {
                    continue
                }

                if .exitCount == MaxExits
                {
                    return false
                }

                .exits[.exitCount] = target
                .exitCount         += 1
            }
        }

        return returns and .exitCount != 0
    }

    mtd const isEntry(block: u32)->bool
    {
        for it in .entry where it == block
        {
            return true
        }

        return false
    }

    // Finds the blocks of the rest, and tells whether they call something.
    mtd findRest(function: *IrFunction)->bool
    {
        reset(ref .inRest, function.blocks.count, false)
        .pending.clear()
        for i in .exitCount
        {
            .visit(.exits[i])
        }

        var isCalling = false
        while not .pending.isEmpty()
        {
            let block = .pending.popBack()
            let info  = function.blocks[block]
            for i in info.first until info.first + info.count
            {
                isCalling = isCalling or isCall(function.code[i].op)
            }

            let next = successorsOf(function.terminatorOf(block))
            for k in next.count
            {
                .visit(k ? next.second : next.first)
            }
        }

        return isCalling
    }

    mtd visit(block: u32)
    {
        if not .inRest[block]
        {
            .inRest[block] = true
            .pending.add(block)
        }
    }

    // Finds the values of the short way that the rest reads, and tells whether they all go in registers.
    mtd findPassed(function: *IrFunction)->bool
    {
        reset(ref .writes, function.values.count, 0)
        for ref inst in function.code where writesValue(inst)
        {
            .writes[inst.dst] += 1
        }

        reset(ref .origins, function.values.count, NoValue)
        reset(ref .isPassed, function.values.count, false)
        for block in .entry
        {
            let info = function.blocks[block]
            for i in info.first until info.first + info.count where writesValue(ref function.code[i])
            {
                .origins[function.code[i].dst] = i
            }
        }

        .passed.clear()
        .repeated.clear()
        for i in cast(u32, function.blocks.count) where .inRest[i]
        {
            let info = function.blocks[i]
            for k in info.first until info.first + info.count
            {
                visitReads(function, ref function.code[k])
                {
                    .pass(function, deref operand)
                }
            }
        }

        // Its own variables stay with the rest.
        for block in .entry
        {
            let info = function.blocks[block]
            for i in info.first until info.first + info.count
            {
                visitReads(function, ref function.code[i])
                {
                    if .isSlot(function, deref operand)
                    {
                        return false
                    }
                }
            }
        }

        return .orderPassed(function)
    }

    // Leaves the parameters in the registers they arrived in, where possible. Returns false when the rest would receive too much.
    mtd orderPassed(function: *IrFunction)->bool
    {
        const MaxRegisters = 8
        var ints:   Array!{u32}
        var floats: Array!{u32}
        for value in .passed
        {
            let type = function.values[value]
            if isVector(type)
            {
                return false
            }

            if isFloat(type)
            {
                floats.add(value)
            }
            else
            {
                ints.add(value)
            }
        }

        let count = ints.count + floats.count + (.exitCount > 1 ? 1_u64 : 0)
        if .isWindows ? count > 4 : count - floats.count > 6 or floats.count > MaxRegisters
        {
            return false
        }

        var moves = .exitCount > 1 ? 1_u32 : 0
        .passed.clear()
        for list in [ref ints, ref floats]
        {
            var places: [MaxRegisters] u32 = NoValue
            for value in deref list
            {
                let place = .registerOf(function, value)
                if place < list.count
                {
                    places[place] = value
                }
            }

            var next = 0_u64
            for value in deref list where .registerOf(function, value) >= list.count
            {
                while places[next] != NoValue
                {
                    next += 1
                }

                places[next] = value
                moves        += 1
            }

            for i in list.count
            {
                .passed.add(places[i])
            }
        }

        return moves <= MaxMoves
    }

    // Returns the register of a parameter among those of its kind, or `NoValue` for another value.
    mtd const registerOf(function: *const IrFunction, value: u32)->u32
    {
        if value >= function.paramCount
        {
            return NoValue
        }

        let isInXmm = isFloat(function.values[value])
        var result  = 0_u32
        for i in value where isFloat(function.values[i]) == isInXmm
        {
            result += 1
        }

        return result
    }

    mtd const isSlot(function: *const IrFunction, value: u32)->bool
    {
        return .origins[value] != NoValue and function.code[.origins[value]].op == .SlotAddress
    }

    // Gives `value` to the rest, or makes it compute it again.
    mtd pass(function: *IrFunction, value: u32)
    {
        let origin = .origins[value]
        if .isPassed[value] or origin == NoValue and value >= function.paramCount
        {
            return
        }

        .isPassed[value] = true
        if origin != NoValue and .writes[value] == 1 and value >= function.paramCount
        {
            switch function.code[origin].op
            {
            case .Const, .SlotAddress, .GlobalAddress, .FuncAddress, .HostAddress:
                .repeated.add(origin)
                return

            default:
                break
            }
        }

        if value >= function.paramCount and .startsConstant(function, value, origin)
        {
            if function.code[origin].op == .Copy
            {
                .pass(function, function.code[origin].a)
            }

            .repeated.add(origin)
            return
        }

        .passed.add(value)
    }

    // Tells whether the short way only writes the variable `value` at `origin`, with a constant.
    mtd startsConstant(function: *IrFunction, value, origin: u32)->bool
    {
        let inst = ref function.code[origin]
        if inst.op != .Const and
           (inst.op != .Copy or
            .origins[inst.a] == NoValue or
            .writes[inst.a] != 1 or
            function.code[.origins[inst.a]].op != .Const)
        {
            return false
        }

        var count = 0_u32
        for block in .entry
        {
            let info = function.blocks[block]
            for ref it in function.code[info.first until info.first + info.count] where writesValue(it) and it.dst == value
            {
                count += 1
            }
        }

        return count == 1
    }

    mtd buildRest(function, rest: *IrFunction)
    {
        // The parameters come before the values of the function.
        let count = cast(u32, .passed.count) + (.exitCount > 1 ? 1_u32 : 0)
        rest.name          = function.name
        rest.returnType    = function.returnType
        rest.paramCount    = count
        rest.isLocal       = true
        rest.readsDigits   = function.readsDigits
        rest.isStrictFloat = function.isStrictFloat
        rest.hasNewResult  = function.hasNewResult and not .passed.isEmpty() and .passed[0] == 0
        for value in .passed
        {
            rest.values.add(function.values[value])
        }

        if .exitCount > 1
        {
            rest.values.add(.I8)
        }

        rest.values.add(function.values.toSlice())
        if not function.slots.isEmpty()
        {
            rest.slots.add(function.slots.toSlice())
        }

        reset(ref .places, function.blocks.count, NoValue)
        var next = .exitCount > 2 ? 2_u32 : 1
        for i in cast(u32, function.blocks.count) where .inRest[i]
        {
            .places[i] = next
            next       += 1
        }

        let position = function.code[function.blocks[.exits[0]].first].position
        for value, i in .passed
        {
            rest.code.add({op: .Copy, type: function.values[value], dst: value + count, a: cast(u32, i), position: position})
        }

        for origin in .repeated
        {
            var inst = function.code[origin]
            inst.dst += count
            inst.a   += inst.op == .Copy ? count : 0
            rest.code.add(inst)
        }

        let which = cast(u32, .passed.count)     // The last parameter tells which exit
        if .exitCount == 1
        {
            rest.code.add({op: .Jump, dst: NoValue, a: .places[.exits[0]], position: position})
        }
        else
        {
            rest.code.add({op: .Branch, type: .I8, dst: which, a: .exitCount == 2 ? .places[.exits[1]] : 1, b: .places[.exits[0]], position: position})
        }

        rest.blocks.add(IrBlock{0, cast(u32, rest.code.count)})
        if .exitCount > 2
        {
            let first = cast(u32, rest.code.count)
            let one   = rest.addValue(.I8)
            let test  = rest.addValue(.I8)
            rest.code.add({op: .Const, type: .I8, dst: one, imm: 1, position: position})
            rest.code.add({op: .Eq, type: .I8, dst: test, a: which, b: one, position: position})
            rest.code.add({op: .Branch, type: .I8, dst: test, a: .places[.exits[1]], b: .places[.exits[2]], position: position})
            rest.blocks.add(IrBlock{first, 3})
        }

        for i in function.blocks.count where .inRest[i]
        {
            let info  = function.blocks[i]
            let first = cast(u32, rest.code.count)
            for k in info.first until info.first + info.count
            {
                var inst = function.code[k]
                if traitsOf(inst.op) & .ReadsList
                {
                    let list = cast(u32, rest.arguments.count)
                    rest.arguments.add(rangeOf(ref function.arguments, inst.b, inst.imm))
                    inst.b = list
                }

                if writesValue(ref inst)
                {
                    inst.dst += count
                }

                visitReads(rest, ref inst)
                {
                    deref operand += count
                }

                .turn(ref inst)
                rest.code.add(inst)
            }

            rest.blocks.add(IrBlock{first, info.count})
        }
    }

    // Gives a jump the new places of its targets.
    mtd const turn(inst: *IrInst)
    {
        if inst.op == .Jump or inst.op == .Branch
        {
            inst.a = .places[inst.a]
        }

        if inst.op == .Branch
        {
            inst.b = .places[inst.b]
        }
    }

    mtd buildEntry(function: *IrFunction)
    {
        reset(ref .places, function.blocks.count, NoValue)
        .code.clear()
        .blocks.clear()
        for block, i in .entry
        {
            .places[block] = cast(u32, i)
        }

        // The returns, then the calls, in the order of the first jump there.
        var next = cast(u32, .entry.count)
        .pending.clear()
        for block in .entry
        {
            let targets = successorsOf(function.terminatorOf(block))
            for k in targets.count
            {
                let target = k ? targets.second : targets.first
                if .places[target] == NoValue and not .isExit(target)
                {
                    .places[target] = next
                    next += 1
                    .pending.add(target)
                }
            }
        }

        for i in .exitCount
        {
            .places[.exits[i]] = next + i
        }

        for list in [rangeOf(ref .entry, 0, .entry.count), rangeOf(ref .pending, 0, .pending.count)]
        {
            for block in list
            {
                let info  = function.blocks[block]
                let first = cast(u32, .code.count)
                for i in info.first until info.first + info.count
                {
                    var inst = function.code[i]
                    if inst.op != .SlotAddress
                    {
                        .turn(ref inst)
                        .code.add(inst)
                    }
                }

                .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
            }
        }

        for i in .exitCount
        {
            let first    = cast(u32, .code.count)
            let position = function.code[function.blocks[.exits[i]].first].position
            let list     = cast(u32, function.arguments.count)
            for value in .passed
            {
                function.arguments.add(value)
            }

            if .exitCount > 1
            {
                let which = function.addValue(.I8)
                .code.add({op: .Const, type: .I8, dst: which, imm: i, position: position})
                function.arguments.add(which)
            }

            let result = function.returnType == .Void ? NoValue : function.addValue(function.returnType)
            .code.add({op: .Call, type: function.returnType, dst: result, a: NoValue, b: list, imm: function.arguments.count - list, position: position})
            .code.add({op: .Return, type: function.returnType, dst: NoValue, a: result, position: position})
            .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    mtd const isExit(block: u32)->bool
    {
        for i in .exitCount where .exits[i] == block
        {
            return true
        }

        return false
    }
}
