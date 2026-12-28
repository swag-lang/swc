#global internal

using Core

// Keeps in a variable what a loop stores at one turn and loads at the next one.
//
// `row[i + 1] = row[i] + cost[i]` reads the number it has just written, which takes the machine several
// cycles, and each turn waits for the one before. The first number is loaded ahead of the loop.
//
// This is for the loops of several blocks, without a loop inside, where only one store that runs at each
// turn writes memory. [[Compiler.LoadForwarder]] takes the loops of one block, whatever they write.
struct StoreCarrier
{
    private
    {
        stores:   Array!{u32}     // The only instruction that writes memory in each loop, or `NoValue`
        latches:  Array!{u32}     // The only block of each loop that goes back, or `NoValue`
        landing:  Array!{u32}     // Block added before each loop, or `NoValue`
        loopAt:   Array!{u32}     // Loop each block is the header of, or `NoValue`
        newIndex: Array!{u32}
        carriers: Array!{Carrier}
        terms:    Array!{Term}     // What the address of the store, then the one of each load that changes, adds up
        code:     Array!{IrInst}
        blocks:   Array!{IrBlock}
    }
}

// Holds what replaces the loads of one loop.
private struct Carrier
{
    loop:      u32
    store:     u32     // Index of the instruction
    load:      u32     // One of the loads
    firstTerm: u32     // Address of the load, without its constant part
    endTerm:   u32
    offset:    u64     // This part
    value:     u32     // The variable
}

private const MaxSteps = 6_u32     // Instructions followed to the bounds of a counter
private const Changing = Swag.U32.Max - 1

impl StoreCarrier
{
    // Replaces the loads, and tells whether there was one. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *FlowGraph, indices: *IndexSimplifier)->bool
        where indices.definitions keeps graph
        where ends .carriers
        where ends .latches
        where ends .stores
        where ends .terms
        where ends function.values
        where ends indices.firstWriter
        where ends indices.terms
        where ends indices.writers
    {
        .carriers.clear()
        .terms.clear()
        if not .findStores(function, graph)
        {
            return false
        }

        indices.prepare(function, graph)
        for store, loop in .stores where store != NoValue and store != Changing
        {
            .findLoad(function, graph, indices, cast(u32, loop), store)
        }

        if not .carriers.count
        {
            return false
        }

        .rebuild(function, graph, indices)
        return true
    }
}

// Analysis.
private impl StoreCarrier
{
    mtd findStores(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        reset(ref .stores, graph.loops.count, NoValue)
        reset(ref .latches, graph.loops.count, NoValue)
        for loop, i in graph.loops
        {
            if loop.parent != NoValue
            {
                .stores[loop.parent] = Changing
            }

            for block in graph.predecessorsOf(loop.header) where graph.dominates(loop.header, block)
            {
                if .latches[i] != NoValue or block == loop.header
                {
                    .stores[i] = Changing
                }

                .latches[i] = block
            }
        }

        var found = false
        for block, b in function.blocks where graph.loopOf[b] != NoValue
        {
            let loop = graph.loopOf[b]
            for at in block.first until block.first + block.count
            {
                let inst   = ref function.code[at]
                let traits = traitsOf(inst.op)
                if not (traits & .Effect) or (traits & .Ends) or inst.op == .Prefetch
                {
                    continue
                }

                let isFirst = inst.op == .Store and
                              .stores[loop] == NoValue and
                              graph.dominates(cast(u32, b), .latches[loop])
                .stores[loop] = isFirst ? at : Changing
                found         = found or isFirst
            }
        }

        return found
    }

    // Finds a load of `loop` that reads what `store` wrote at the turn before.
    mtd findLoad(function: *IrFunction, graph: *const FlowGraph, indices: *IndexSimplifier, loop, store: u32)
    {
        let inst      = function.code[store]
        let firstTerm = cast(u32, .terms.count)
        var target, growth: u64
        if not indices.splitAddress(function, store, ref target) or
           not .growthOf(function, graph, indices, loop, store, ref growth)
        {
            return
        }

        target += #wrap inst.imm
        .terms.add(indices.terms.toSlice())
        let endTerm = cast(u32, .terms.count)

        // The first block runs whenever the loop does, so the load can come before it.
        let header = function.blocks[graph.loops[loop].header]
        for at in header.first until header.first + header.count
        {
            let load = function.code[at]
            if at == store or traitsOf(load.op) & .Divides
            {
                break
            }

            var offset, step: u64
            if load.op != .Load or
               load.type != inst.type or
               not indices.splitAddress(function, at, ref offset) or
               not .isSameSum(function, graph, indices, rangeOf(ref .terms, firstTerm, endTerm - firstTerm)) or
               not .growthOf(function, graph, indices, loop, at, ref step)
            {
                continue
            }

            offset += #wrap load.imm
            if offset + #wrap growth == target
            {
                .carriers.add(Carrier{loop, store, at, firstTerm, endTerm, offset, function.addValue(inst.type)})
                return
            }
        }

        .terms.resize(firstTerm)
    }

    // Tells whether the address that `indices` has split adds the same values as `terms`.
    mtd isSameSum(function: *IrFunction, graph: *const FlowGraph, indices: *IndexSimplifier, terms: [..] const Term)->bool
    {
        if terms.count != indices.terms.count
        {
            return false
        }

        for term in terms
        {
            var found = false
            for other in indices.terms
            {
                found = found or (other.factor == term.factor and .isSameValue(function, graph, indices, other.value, term.value))
            }

            if not found
            {
                return false
            }
        }

        return true
    }

    // Tells whether `a` and `b` are one value, or the two extensions of a counter that is never negative.
    mtd isSameValue(function: *IrFunction, graph: *const FlowGraph, indices: *IndexSimplifier, a, b: u32)->bool
    {
        if a == b
        {
            return true
        }

        let first  = indices.definitionOf(function, a)
        let second = indices.definitionOf(function, b)
        return first != null and
               second != null and
               (first.op == .ExtendU or first.op == .ExtendS) and
               (second.op == .ExtendU or second.op == .ExtendS) and
               first.type == second.type and
               first.a == second.a and
               function.values[first.a] == .I32 and
               indices.definitions!.isVariable[first.a] and
               indices.mostOfCounter(function, graph, first.a, MaxSteps) <= 0x7FFF_FFFF
    }

    // Finds how much the address that `indices` has split for the instruction at `at` grows from one turn of
    // `loop` to the next.
    mtd growthOf(function: *IrFunction, graph: *const FlowGraph, indices: *IndexSimplifier, loop, at: u32, growth: *u64)->bool
    {
        deref growth = 0
        for term in indices.terms
        {
            var step: u64
            if not .stepOf(function, graph, indices, loop, term.value, at, ref step)
            {
                return false
            }

            deref growth = deref growth + #wrap (term.factor * #wrap step)
        }

        return true
    }

    // Finds how much `value`, that the instruction at `at` depends on, grows from one turn of `loop` to the next.
    mtd stepOf(function: *IrFunction, graph: *const FlowGraph, indices: *IndexSimplifier, loop, value, at: u32, step: *u64)->bool
    {
        let definitions = unwrap indices.definitions
        deref step = 0
        if definitions.isVariable[value]
        {
            return .stepOfCounter(function, graph, indices, loop, value, at, step)
        }

        let defAt = definitions.at[value]
        if defAt == NoValue or not isInside(graph, graph.loopOf[definitions.block[value]], loop)
        {
            return true
        }

        // The extension of a counter grows like it as long as it does not wrap.
        let def = function.code[defAt]
        if (def.op != .ExtendU and def.op != .ExtendS) or
           def.type != .I64 or
           function.values[def.a] != .I32 or
           not definitions.isVariable[def.a] or
           not .stepOfCounter(function, graph, indices, loop, def.a, defAt, step)
        {
            return false
        }

        return indices.mostOfCounter(function, graph, def.a, MaxSteps) <= (def.op == .ExtendU ? 0xFFFF_FFFF_u64 : 0x7FFF_FFFF)
    }

    // Finds how much the variable `value` has grown each time the instruction at `at` reads it.
    mtd stepOfCounter(function: *IrFunction, graph: *const FlowGraph, indices: *IndexSimplifier, loop, value, at: u32, growth: *u64)->bool
    {
        const MaxWriters = 32

        // Only one instruction changes the counter in the loop.
        let definitions = unwrap indices.definitions
        var step        = NoValue
        var writer      = indices.firstWriter[value]
        for _ in MaxWriters
        {
            if writer == NoValue
            {
                break
            }

            if isInside(graph, graph.loopOf[indices.writers[writer].block], loop)
            {
                if step != NoValue
                {
                    return false
                }

                step = writer
            }

            writer = indices.writers[writer].next
        }

        if writer != NoValue
        {
            return false
        }

        if step == NoValue
        {
            return true
        }

        // It runs once at each turn, in the last block and after the one that reads.
        let stepAt = indices.writers[step].at
        let block  = indices.writers[step].block
        let range  = function.blocks[block]
        if block != .latches[loop] or (at > stepAt and at < range.first + range.count)
        {
            return false
        }

        var sum = function.code[stepAt]
        if sum.op == .Copy
        {
            let sumAt = definitions.at[sum.a]
            let def   = indices.definitionOf(function, sum.a)
            if not def or definitions.block[sum.a] != block or sumAt > stepAt
            {
                return false
            }

            sum = deref def
        }

        return sum.op == .Add and
               sum.type == function.values[value] and
               sum.a == value and
               indices.isConstant(function, sum.b, growth)
    }
}

// The new code.
private impl StoreCarrier
{
    mtd rebuild(function: *IrFunction, graph: *const FlowGraph, indices: *IndexSimplifier)
    {
        reset(ref .landing, graph.loops.count, NoValue)
        reset(ref .loopAt, function.blocks.count, NoValue)
        reset(ref .newIndex, function.blocks.count, 0)
        for loop, i in graph.loops
        {
            .loopAt[loop.header] = cast(u32, i)
        }

        // `landing` holds the carrier of each loop first.
        for carrier, i in .carriers
        {
            .landing[carrier.loop] = cast(u32, i)
        }

        var count = 0_u32
        for i in function.blocks.count
        {
            let loop = .loopAt[i]
            count        += loop != NoValue and .landing[loop] != NoValue ? 1 : 0
            .newIndex[i] = count
            count        += 1
        }

        .code.clear()
        .blocks.clear()
        for block, i in function.blocks
        {
            let loop = .loopAt[i]
            if loop != NoValue and .landing[loop] != NoValue
            {
                .writeLanding(function, graph, indices, .carriers[.landing[loop]], .newIndex[i])
            }

            let first   = cast(u32, .code.count)
            let around  = graph.loopOf[i]
            let carrier = around != NoValue ? .landing[around] : NoValue
            for at in block.first until block.first + block.count
            {
                .code.add(function.code[at])
                if carrier != NoValue
                {
                    .replace(.carriers[carrier], at)
                }
            }

            let last = .code.backPtr()
            if last.op == .Jump or last.op == .Branch
            {
                last.a = .targetOf(graph, cast(u32, i), last.a)
            }

            if last.op == .Branch
            {
                last.b = .targetOf(graph, cast(u32, i), last.b)
            }

            .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    // Loads the first number, at the address of the first turn, then goes to the loop at `header`.
    mtd writeLanding(function: *IrFunction, graph: *const FlowGraph, indices: *IndexSimplifier, carrier: Carrier, header: u32)
    {
        let first    = cast(u32, .code.count)
        let position = function.code[carrier.load].position
        var address  = .emit(function, IrInst{.Const, .I64, NoValue, NoValue, NoValue, position, imm: carrier.offset})
        for i in carrier.firstTerm until carrier.endTerm
        {
            let term        = .terms[i]
            let definitions = unwrap indices.definitions
            var value       = term.value
            if not definitions.isVariable[value] and
               definitions.at[value] != NoValue and
               isInside(graph, graph.loopOf[definitions.block[value]], carrier.loop)
            {
                // The counter already has its first value here.
                value = .emit(function, function.code[definitions.at[value]])
            }

            let factor = .emit(function, IrInst{.Const, .I64, NoValue, NoValue, NoValue, position, imm: term.factor})
            let part   = .emit(function, IrInst{.Mul, .I64, NoValue, value, factor, position})
            address = .emit(function, IrInst{.Add, .I64, NoValue, address, part, position})
        }

        .code.add(IrInst{.Load, function.code[carrier.load].type, carrier.value, address, NoValue, position})
        .code.add(IrInst{.Jump, .Void, NoValue, header, NoValue, position})
        .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
    }

    // Adds an instruction that computes a new value.
    mtd emit(function: *IrFunction, inst: IrInst)->u32
    {
        let value = function.addValue(inst.type)
        .code.add(inst)
        .code.backPtr().dst = value
        return value
    }

    // Changes the instruction at `at`, just copied, when it is one of the loads, and keeps what the store writes.
    mtd replace(carrier: Carrier, at: u32)
    {
        let inst = .code.backPtr()
        if at == carrier.store
        {
            let value = inst.b
            .code.add(IrInst{.Copy, inst.type, carrier.value, value, NoValue, inst.position})
            return
        }

        // The other loads that come before the store are the same one, already merged with it.
        if at == carrier.load
        {
            deref inst = IrInst{.Copy, inst.type, inst.dst, carrier.value, NoValue, inst.position}
        }
    }

    // Returns the new index of `target`, or the block before its loop when `from` enters that loop.
    mtd targetOf(graph: *const FlowGraph, from, target: u32)->u32
    {
        let loop = .loopAt[target]
        if loop != NoValue and .landing[loop] != NoValue and not graph.dominates(target, from)
        {
            return .newIndex[target] - 1
        }

        return .newIndex[target]
    }
}
