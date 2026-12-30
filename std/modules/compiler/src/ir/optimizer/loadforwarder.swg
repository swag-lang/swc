#global internal

using Core

// Keeps in a value what one turn of a loop writes in memory and the next one reads.
//
// A running sum such as `row[i + 1] = row[i] + x` reads at each turn what the turn before wrote. Through
// memory this costs several cycles, since the load waits for the store. The loop keeps the store, reads
// the element once before the first turn, and hands it from one turn to the next.
//
// Only the loops of one block are looked at: [[Compiler.StoreCarrier]] takes the simplest of the other ones. Each address is the sum of values that the loop does not
// change, of its counters and of a constant, so that the address of the next turn is known. Every other
// store must be proved to miss the element between the moment it is written and the moment it is read.
struct LoadForwarder
{
    private
    {
        definitions: maybe *Definitions
        lastWrite:   Array!{u32}     // Last instruction of the block that writes each value, or `NoValue`
        writeCount:  Array!{u32}     // Number of the ones that do
        steps:       Array!{Step}
        accesses:    Array!{Access}
        carried:     Array!{Carried}
        first:       u32     // First instruction of the block
        code:        Array!{IrInst}
        blocks:      Array!{IrBlock}
        newIndex:    Array!{u32}
        firstOf:     Array!{u32}     // First item of `carried` for each block, or `NoValue`
    }
}

private const MaxBlockSize = 160_u32
private const MaxAccesses  = 40
private const MaxCarried   = 4
private const MaxParts     = 5_u32
private const MaxDepth     = 8_u32     // Instructions followed from an address to what it is made of

// Holds a counter: a value that one instruction of the block increases by a constant.
private struct Step
{
    value:  u32
    at:     u32
    growth: u64
}

private enum PartKind: u8
{
    Value        // `value`
    Unsigned     // `value`, an `I32`, zero-extended
    Signed       // The same one, sign-extended
    Slot         // Address of stack variable `value`
    Data         // Address of the module data
}

// Holds a part of an address: `value * factor`, as it is when a turn starts.
private struct Part
{
    kind:   PartKind
    value:  u32
    factor: u64
}

private struct Access
{
    at:      u32
    type:    IrType
    isStore: bool
    isKnown: bool     // The next fields hold the address
    isEven:  bool     // The address changes by `stride` at each turn
    count:   u32
    parts:   [MaxParts] Part
    offset:  u64
    stride:  u64
}

// States that `load` reads what the access `from` of the turn before wrote or read.
private struct Carried
{
    block: u32
    from:  u32     // Instruction that has the value
    load:  u32     // Instruction that needs it
    value: u32     // What holds it between two turns
    start: Access
}

impl LoadForwarder
{
    // Rewrites the loops, and tells whether there was one. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *FlowGraph, bounds: *IndexSimplifier)->bool
    {
        var isReady: bool
        .carried.clear()
        for ref loop in graph.loops where .canCarry(function, graph, loop.header)
        {
            if not isReady
            {
                .definitions = graph.describeValues(function)
                bounds.prepare(function, graph)
                reset(ref .lastWrite, function.values.count, NoValue)
                reset(ref .writeCount, function.values.count, 0)
                isReady = true
            }

            .visitLoop(function, graph, bounds, loop.header)
        }

        if .carried.count == 0
        {
            return false
        }

        .rebuild(function)
        return true
    }
}

private impl LoadForwarder
{
    // Returns whether `header` is the only block of its loop, and both reads and writes memory in simple ways.
    mtd canCarry(function: *IrFunction, graph: *const FlowGraph, header: u32)->bool
    {
        let last  = function.terminatorOf(header)
        let block = function.blocks[header]
        if last.op != .Branch or
           (last.a == header) == (last.b == header) or
           block.count > MaxBlockSize or
           graph.predecessorsOf(header).count != 2
        {
            return false
        }

        var loads, stores: u32
        for at in block.first until block.first + block.count - 1
        {
            let inst = ref function.code[at]
            if inst.op == .Store
            {
                stores += 1
            }
            else if inst.op == .Load
            {
                loads += 1
            }
            else if inst.op != .Prefetch and traitsOf(inst.op) & (IrTraits.Effect | IrTraits.Divides)
            {
                // What stops the program could come before a load that is not valid.
                return false
            }
        }

        return loads != 0 and stores != 0 and loads + stores <= MaxAccesses
    }

    mtd visitLoop(function: *IrFunction, graph: *const FlowGraph, bounds: *IndexSimplifier, header: u32)
    {
        let block = function.blocks[header]
        let end   = block.first + block.count
        .first = block.first
        for at in block.first until end where writesValue(ref function.code[at])
        {
            let dst = function.code[at].dst
            .lastWrite[dst]  = at
            .writeCount[dst] += 1
        }

        .steps.clear()
        .accesses.clear()
        .findSteps(function, block)
        for at in block.first until end where function.code[at].op == .Load or function.code[at].op == .Store
        {
            .accesses.add(.accessAt(function, graph, bounds, at))
        }

        // Handing a loaded value over is only worth it in a loop that must run one turn at a time anyway.
        let known = .carried.count
        .findCarried(function, graph, bounds, header, true)
        if .carried.count != known
        {
            .findCarried(function, graph, bounds, header, false)
        }

        for at in block.first until end where writesValue(ref function.code[at])
        {
            let dst = function.code[at].dst
            .lastWrite[dst]  = NoValue
            .writeCount[dst] = 0
        }
    }

    mtd constantOf(function: *IrFunction, value: u32, bits: *u64)->bool
    {
        let inst = .definitions!.constantOf(function, value)
        if not inst
        {
            return false
        }

        deref bits = inst.imm
        return true
    }

    // Finds the counters. One instruction increases the value, or two when the sum has another name.
    mtd findSteps(function: *IrFunction, block: IrBlock)
    {
        for at in block.first until block.first + block.count
        {
            let inst = ref function.code[at]
            if not writesValue(inst) or .writeCount[inst.dst] != 1
            {
                continue
            }

            var sum = inst
            if inst.op == .Copy
            {
                let source = .lastWrite[inst.a]
                if source == NoValue or source > at or .writeCount[inst.a] != 1
                {
                    continue
                }

                sum = ref function.code[source]
            }

            var growth: u64
            if sum.op == .Add and sum.a == inst.dst and .constantOf(function, sum.b, ref growth)
            {
                .steps.add(Step{inst.dst, at, growth})
            }
        }
    }

    mtd stepOf(value: u32)->maybe *const Step
    {
        for ref step in .steps where step.value == value
        {
            return step
        }

        return null
    }

    mtd accessAt(function: *IrFunction, graph: *const FlowGraph, bounds: *IndexSimplifier, at: u32)->Access
    {
        let inst   = ref function.code[at]
        var result = Access{at: at, type: inst.type, isStore: inst.op == .Store, offset: inst.imm}
        result.isKnown = .collect(function, graph, bounds, ref result, inst.a, 1, at, MaxDepth)
        result.isEven  = result.isKnown
        for i in result.count
        {
            // Two parts can have cancelled each other.
            let part = ref result.parts[i]
            if part.kind == .Slot or part.kind == .Data or .lastWrite[part.value] == NoValue
            {
                continue
            }

            let step = .stepOf(part.value)
            if not step
            {
                result.isEven = false
                break
            }

            let growth = part.kind == .Value ? step.growth : cast(u64, signedOf(step.growth, .I32))
            result.stride = result.stride + #wrap (part.factor * #wrap growth)
        }

        return result
    }

    // Adds the parts of `value * factor` to `access`, `value` being read by instruction `at`.
    mtd collect(function: *IrFunction, graph: *const FlowGraph, bounds: *IndexSimplifier, access: *Access, value: u32, factor: u64, at, depth: u32)->bool
    {
        var bits: u64
        if .constantOf(function, value, ref bits)
        {
            access.offset = access.offset + #wrap (bits * #wrap factor)
            return true
        }

        let source = .lastWrite[value]
        if source == NoValue
        {
            // The address of a variable can come from outside of the loop.
            let from = .definitions!.at[value]
            if not .definitions.isVariable[value] and from != NoValue
            {
                let inst = ref function.code[from]
                if inst.op == .SlotAddress or inst.op == .GlobalAddress
                {
                    return addBase(access, inst, factor)
                }
            }

            return addPart(access, .Value, value, factor)
        }

        let step = .stepOf(value)
        if step
        {
            access.offset = access.offset + #wrap (step.at < at ? step.growth * #wrap factor : 0)
            return addPart(access, .Value, value, factor)
        }

        // Every other value must come from this turn.
        if .writeCount[value] != 1 or source > at
        {
            return false
        }

        let inst = ref function.code[source]
        if depth and inst.type == .I64
        {
            switch inst.op
            {
            case .Copy:
                return .collect(function, graph, bounds, access, inst.a, factor, source, depth - 1)

            case .Add:
                return .collect(function, graph, bounds, access, inst.a, factor, source, depth - 1) and
                       .collect(function, graph, bounds, access, inst.b, factor, source, depth - 1)

            case .Mul:
                if .constantOf(function, inst.b, ref bits)
                {
                    return .collect(function, graph, bounds, access, inst.a, factor * #wrap bits, source, depth - 1)
                }

            case .Shl:
                if .constantOf(function, inst.b, ref bits) and bits < 64
                {
                    return .collect(function, graph, bounds, access, inst.a, factor * #wrap (1_u64 << cast(u32, bits)), source, depth - 1)
                }

            case .ExtendU, .ExtendS:
                if .addExtension(function, graph, bounds, access, inst, factor, source)
                {
                    return true
                }

            case .SlotAddress, .GlobalAddress:
                return addBase(access, inst, factor)

            default:
                break
            }
        }

        return addPart(access, .Value, value, factor)
    }

    // Adds a 32-bit counter that `inst` extends, provided that it does not wrap.
    mtd addExtension(function: *IrFunction, graph: *const FlowGraph, bounds: *IndexSimplifier, access: *Access, inst: *const IrInst, factor: u64, at: u32)->bool
    {
        if function.values[inst.a] != .I32
        {
            return false
        }

        // The extension can read the sum instead of the counter that gets it.
        var step   = .stepOf(inst.a)
        var isNext = step and step.at < at
        if not step and .writeCount[inst.a] == 1 and .lastWrite[inst.a] < at
        {
            let sum = ref function.code[.lastWrite[inst.a]]
            var growth: u64
            step   = sum.op == .Add ? .stepOf(sum.a) : null
            isNext = true
            if not step or
               step.at < .lastWrite[inst.a] or
               not .constantOf(function, sum.b, ref growth) or
               growth != step.growth
            {
                return false
            }
        }

        if not step
        {
            return false
        }

        let most = bounds.mostOfCounter(function, graph, step.value, MaxDepth)
        if most > (inst.op == .ExtendU ? cast(u64, Swag.U32.Max) : cast(u64, Swag.S32.Max))
        {
            return false
        }

        access.offset = access.offset + #wrap (isNext ? step.growth * #wrap factor : 0)
        return addPart(access, inst.op == .ExtendU ? .Unsigned : .Signed, step.value, factor)
    }

    // Leave consecutive byte reads in place when the loop sets flags outside the
    // bits it reads. The vectorizer checks every use before it groups the reads.
    mtd setsOtherBits(function: *IrFunction, from, load: *const Access)->bool
    {
        if not from.isStore or load.type != .I8 or load.stride != 1 or from.at <= .first
        {
            return false
        }

        let read  = ref function.code[load.at + 1]
        let merge = ref function.code[from.at - 1]
        if read.op != .And or
           read.a != function.code[load.at].dst or
           merge.op != .Or or
           merge.dst != function.code[from.at].b or
           .lastWrite[merge.b] == NoValue
        {
            return false
        }

        let choice = ref function.code[.lastWrite[merge.b]]
        var mask, yes, no: u64
        return choice.op == .Select and
               .constantOf(function, choice.a, ref yes) and
               .constantOf(function, choice.b, ref no) and
               .constantOf(function, read.b, ref mask) and
               (mask & (yes | no)) == 0
    }

    // Keep passing a byte from turn to turn when a counter cannot even fill one vector.
    mtd canFillBytes(function: *IrFunction, graph: *const FlowGraph, bounds: *IndexSimplifier)->bool
    {
        const Bytes = 32
        for step in .steps where step.growth == 1
        {
            if bounds.mostOfCounter(function, graph, step.value, MaxDepth) < Bytes
            {
                return false
            }
        }

        return true
    }

    // Finds the loads that read what a store, or another load, accessed one turn before.
    mtd findCarried(function: *IrFunction, graph: *const FlowGraph, bounds: *IndexSimplifier, header: u32, fromStores: bool)
    {
        for ref load in .accesses where not load.isStore and load.isEven
        {
            if .carried.count >= MaxCarried and .carried[.carried.count - MaxCarried].block == header
            {
                return
            }

            if .isCarried(load.at)
            {
                continue
            }

            for ref from in .accesses where from.isStore == fromStores and from.type == load.type
            {
                if hasSameParts(load, from) and
                   from.offset == load.offset + #wrap load.stride and
                   (fromStores or load.stride != 0) and
                   .isUntouched(from, load) and
                   .lastsUntilEnd(function, from) and
                   not (.setsOtherBits(function, from, load) and .canFillBytes(function, graph, bounds))
                {
                    let value = cast(u32, function.values.count)
                    function.values.add(load.type)
                    .lastWrite.add(NoValue)
                    .writeCount.add(0)
                    .carried.add(Carried{header, from.at, load.at, value, deref load})
                    break
                }
            }
        }
    }

    mtd isCarried(at: u32)->bool
    {
        for ref it in .carried where it.load == at
        {
            return true
        }

        return false
    }

    // Returns whether no store changes the element after `from`, until `load` reads it at the next turn.
    mtd isUntouched(from, load: *const Access)->bool
    {
        for ref store in .accesses where store.isStore
        {
            if store.at > from.at and not areApart(store, from)
            {
                return false
            }

            if store.at < load.at and not areApart(store, load)
            {
                return false
            }
        }

        return true
    }

    // Returns whether the end of the block can still read what `from` has.
    mtd lastsUntilEnd(function: *IrFunction, from: *const Access)->bool
    {
        let last = .lastWrite[valueOf(function, from.at)]
        return last == NoValue or last <= from.at
    }

    // Writes the new loops, with a block before each one that reads the first elements.
    mtd rebuild(function: *IrFunction)
    {
        .code.clear()
        .blocks.clear()
        .newIndex.clear()
        reset(ref .firstOf, function.blocks.count, NoValue)
        for ref it, i in .carried where .firstOf[it.block] == NoValue
        {
            .firstOf[it.block] = cast(u32, i)
        }

        for i in cast(u32, function.blocks.count)
        {
            let old   = function.blocks[i]
            var first = cast(u32, .code.count)
            let from  = .firstOf[i]
            var next  = from
            while next < .carried.count and .carried[next].block == i
            {
                // The items of a block follow each other.
                .readFirst(function, ref .carried[next])
                next += 1
            }

            // The jumps to the block go to the new one, except from the loop itself.
            .newIndex.add(cast(u32, .blocks.count))
            if next != from
            {
                .code.add(IrInst{op: .Jump, dst: NoValue, a: i | IsLoop})
                .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
                first = cast(u32, .code.count)
            }

            let last = old.first + old.count - 1
            for at in old.first until last
            {
                .code.add(function.code[at])
                for k in from until next where .carried[k].load == at
                {
                    let load = .code.backPtr()
                    deref load = IrInst{.Copy, load.type, load.dst, .carried[k].value, NoValue, load.position}
                }
            }

            for k in from until next
            {
                let it     = ref .carried[k]
                let source = ref function.code[it.from]
                .code.add(IrInst{.Copy, source.type, it.value, valueOf(function, it.from), NoValue, source.position})
            }

            .code.add(function.code[last])
            let jump = .code.backPtr()
            if next != from
            {
                jump.a |= jump.a == i ? IsLoop : 0
                jump.b |= jump.b == i ? IsLoop : 0
            }

            .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
        }

        for block in .blocks
        {
            let jump = ref .code[block.first + block.count - 1]
            visitTargets(jump)
            {
                deref target = .targetOf(deref target)
            }
        }

        function.exchangeBlocks(ref .code, ref .blocks)
    }

    mtd targetOf(target: u32)->u32
    {
        return target & IsLoop ? .newIndex[target & ~IsLoop] + 1 : .newIndex[target]
    }

    // Reads before the loop what its first turn would.
    mtd readFirst(function: *IrFunction, it: *const Carried)
    {
        let position = function.code[it.load].position
        var sum      = NoValue
        for i in it.start.count
        {
            let part = it.start.parts[i]
            var term = part.value
            switch part.kind
            {
            case .Value:    break
            case .Unsigned: term = function.compute(ref .code, IrInst{.ExtendU, .I64, NoValue, part.value, NoValue, position})
            case .Signed:   term = function.compute(ref .code, IrInst{.ExtendS, .I64, NoValue, part.value, NoValue, position})
            case .Slot:     term = function.compute(ref .code, IrInst{.SlotAddress, .I64, NoValue, part.value, NoValue, position})
            case .Data:     term = function.compute(ref .code, IrInst{.GlobalAddress, .I64, NoValue, WholeData, NoValue, position})
            }

            if part.factor != 1
            {
                let factor = function.constant(ref .code, .I64, part.factor, position)
                term = function.compute(ref .code, IrInst{.Mul, .I64, NoValue, term, factor, position})
            }

            sum = sum == NoValue ? term : function.compute(ref .code, IrInst{.Add, .I64, NoValue, sum, term, position})
        }

        if sum == NoValue
        {
            sum = function.constant(ref .code, .I64, 0, position)
        }

        .code.add(IrInst{.Load, it.start.type, it.value, sum, NoValue, position, imm: it.start.offset})
    }
}

private const IsLoop = 0x8000_0000_u32     // The target is the loop itself, not the block before it

// Returns the value that a store writes, or that a load reads.
private func valueOf(function: *IrFunction, at: u32)->u32
{
    let inst = ref function.code[at]
    return inst.op == .Store ? inst.b : inst.dst
}

// Adds `value * factor` to `access`. The parts stay sorted, for two sums to be compared.
private func addPart(access: *Access, kind: PartKind, value: u32, factor: u64)->bool
{
    var at = 0_u32
    while at < access.count and (access.parts[at].kind < kind or access.parts[at].kind == kind and access.parts[at].value < value)
    {
        at += 1
    }

    if at < access.count and access.parts[at].kind == kind and access.parts[at].value == value
    {
        access.parts[at].factor = access.parts[at].factor + #wrap factor
        return true
    }

    if access.count == MaxParts
    {
        return false
    }

    var i = access.count
    while i > at
    {
        access.parts[i] = access.parts[i - 1]
        i -= 1
    }

    access.parts[at] = Part{kind, value, factor}
    access.count     += 1
    return true
}

// Returns whether two addresses only differ by a constant at each turn.
private func hasSameParts(one, other: *const Access)->bool
{
    if not one.isKnown or not other.isKnown or one.count != other.count
    {
        return false
    }

    for i in one.count
    {
        let a = one.parts[i]
        let b = other.parts[i]
        if a.kind != b.kind or a.value != b.value or a.factor != b.factor
        {
            return false
        }
    }

    return true
}

// Returns whether two accesses of the same turn are known not to share a byte.
private func areApart(one, other: *const Access)->bool
{
    if hasSameParts(one, other)
    {
        return other.offset - #wrap one.offset >= sizeOf(one.type) and one.offset - #wrap other.offset >= sizeOf(other.type)
    }

    // Two stack variables, or one and the module data, are separate objects.
    let a = objectOf(one)
    let b = objectOf(other)
    return a != NoValue and b != NoValue and a != b
}

// Returns a number for the variable that an address is in, or `NoValue` when it is not known.
private func objectOf(access: *const Access)->u32
{
    var found = NoValue
    if not access.isKnown
    {
        return NoValue
    }

    for i in access.count
    {
        let part = access.parts[i]
        if part.kind != .Slot and part.kind != .Data
        {
            continue
        }

        if found != NoValue or part.factor != 1
        {
            return NoValue
        }

        found = part.kind == .Data ? 0 : part.value + 1
    }

    return found
}

// Adds the address of a variable or of the data, `factor` times.
private func addBase(access: *Access, inst: *const IrInst, factor: u64)->bool
{
    access.offset = access.offset + #wrap (inst.imm * #wrap factor)
    return addPart(access, inst.op == .SlotAddress ? .Slot : .Data, inst.op == .SlotAddress ? inst.a : 0, factor)
}
