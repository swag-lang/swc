#global internal

using Core

// Walks a table by addition, even when only the loop knows the stride.
//
// ```text
// address = table + ((k * step) << 4)      // walk += step << 4, and address = table + walk
// ```
//
// The counter grows by a constant, and the stride does not change in the loop: their product becomes a variable, that
// the block before the loop starts and that grows right after the counter, so it is right wherever the loop reads it.
// Vectors cannot do such a loop, so the shifts of the same counters that an address cannot do become variables too.
// With a fixed stride and a shared record address, advance that address itself. Its base must stay the same.
//
// Only innermost loops are looked at. Each variable needs a register, so a loop that already reads many values stays
// as it is.
struct StrideReducer
{
    private
    {
        definitions: maybe *Definitions
        isAddress:   Array!{bool}     // The value is a part of an address
        reads:       Array!{u32}
        hasStride:   Array!{bool}     // The loop, which contains no other one, has a product to replace
        walks:       Array!{Walk}
        walkOf:      Array!{u32}     // Variable that holds what each instruction computes, or `NoValue`
        code:        Array!{IrInst}
        blocks:      Array!{IrBlock}
    }
}

private const MaxWalks      = 3_u64      // Of one loop
private const MaxLoopValues = 10_u64     // Integers that the loop reads, the new ones included
private const MinShift      = 4_u64      // Addresses do the smaller ones

// Holds a variable that is `base + ((counter * stride) << shift)` in a loop.
private struct Walk
{
    base:    u32 = NoValue     // `NoValue` for zero
    counter: u32
    stride:  u32 = NoValue     // `NoValue` for one
    shift:   u64
    count:   u64     // What each turn adds to the counter
    step:    u32     // Instruction that writes the counter
    before:  u32     // Block that enters the loop
    value:   u32
    test:    u32 = NoValue
    limit:   u32
    growth:  u32     // What each turn adds to the variable
}

impl StrideReducer
{
    // Rewrites the loops, and tells whether there was one. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *FlowGraph, indices: *IndexSimplifier)->bool
        where indices.definitions keeps graph
        where ends indices.firstWriter
        where ends indices.writers
    {
        if not graph.loops.count or not hasProduct(function, graph, includeShifts: true)
        {
            return false
        }

        .definitions = graph.describeValues(function)
        findAddresses(function, ref .isAddress)
        .countReads(function)
        .walks.clear()
        if not .findLoops(function, graph)
        {
            return false
        }

        reset(ref .walkOf, function.code.count, NoValue)
        for i in graph.loops.count where .hasStride[i]
        {
            .findWalks(function, graph, cast(u32, i))
        }

        if .walks.isEmpty()
        {
            return false
        }

        var prepared: bool
        for ref walk, i in .walks where walk.stride == NoValue and walk.base == NoValue
        {
            if not prepared
            {
                indices.prepare(function, graph)
                prepared = true
            }

            .useScaledTest(function, graph, indices, walk)
            if walk.test != NoValue
            {
                .walkOf[walk.test] = cast(u32, i)
            }
        }

        .rebuild(function)
        return true
    }
}

private impl StrideReducer
{
    mtd countReads(function: *IrFunction)
    {
        reset(ref .reads, function.values.count, 0)
        for ref inst in function.code
        {
            visitReads(function, inst)
            {
                .reads[deref operand] += 1
            }
        }
    }

    // Finds the loops that multiply by a stride or use a shared record address, and tells whether there is one.
    mtd findLoops(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        reset(ref .hasStride, graph.loops.count, false)
        for ref block, i in function.blocks where graph.loopOf[i] != NoValue
        {
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                if inst.type == .I64 and
                   (inst.op == .Mul or inst.op == .Shl) and
                   .isAddress[inst.dst] and
                   (inst.op == .Mul ? not .constantOf(function, inst.b) : .isRecord(function, block, at))
                {
                    .hasStride[graph.loopOf[i]] = true
                }
            }
        }

        for loop in graph.loops where loop.parent != NoValue
        {
            .hasStride[loop.parent] = false
        }

        return .hasStride.contains(true)
    }

    // Find products first. Without one, keep the index for vectorization
    // unless several accesses share the cost of a new register.
    mtd findWalks(function: *IrFunction, graph: *const FlowGraph, loop: u32)
    {
        let before = .entryOf(function, graph, loop)
        if before == NoValue
        {
            return
        }

        let first = .walks.count
        for isStride in [true, false]
        {
            let recordsOnly = not isStride and .walks.count == first
            for ref block, i in function.blocks where graph.loopOf[i] == loop
            {
                for at in block.first until block.first + block.count
                {
                    var walk = Walk{before: before}
                    if .readWalk(function, graph, block, at, ref walk) and
                       (walk.stride != NoValue) == isStride and
                       (not recordsOnly or .isRecord(function, block, at)) and
                       .findStep(function, graph, loop, ref walk)
                    {
                        if recordsOnly
                        {
                            let base = function.code[at + 1].a
                            if .definitions!.isVariable[base] or
                               .definitions.at[base] != NoValue and
                               graph.isInLoop(.definitions.block[base], loop)
                            {
                                continue
                            }

                            // With only the shift and the increment reading
                            // the index, a scaled test can remove it altogether.
                            if .reads[walk.counter] > 2
                            {
                                walk.base = base
                                .addWalk(at + 1, ref walk, first)
                                continue
                            }
                        }

                        .addWalk(at, ref walk, first)
                    }
                }
            }
        }

        if .walks.count == first
        {
            return
        }

        if .countIntegers(function, graph, loop) + .walks.count - first > MaxLoopValues
        {
            .walks.resize(first)
            for ref block, i in function.blocks where graph.loopOf[i] == loop
            {
                for at in block.first until block.first + block.count
                {
                    .walkOf[at] = NoValue
                }
            }
        }
    }

    // An address shared by several fields needs both the shift and
    // the base addition before any load can start.
    mtd isRecord(function: *IrFunction, block: *const IrBlock, at: u32)->bool
    {
        if at + 1 >= block.first + block.count
        {
            return false
        }

        let shift = function.code[at]
        let sum   = function.code[at + 1]
        return shift.op == .Shl and
               .constantOf(function, shift.b) >= MinShift and
               sum.op == .Add and
               sum.b == shift.dst and
               .reads[shift.dst] == 1 and
               not .definitions!.isVariable[sum.dst] and
               .reads[sum.dst] >= 4
    }

    // Returns the only block that enters the loop, when it always does, or `NoValue`.
    mtd entryOf(function: *IrFunction, graph: *const FlowGraph, loop: u32)->u32
    {
        var before = NoValue
        for block in graph.predecessorsOf(graph.loops[loop].header) where not graph.isInLoop(block, loop)
        {
            if before != NoValue
            {
                return NoValue
            }

            before = block
        }

        return before != NoValue and function.terminatorOf(before).op == .Jump ? before : NoValue
    }

    // Reads the shift or the product at `at`. A product that is only shifted belongs to the shift.
    mtd readWalk(function: *IrFunction, graph: *const FlowGraph, block: *const IrBlock, at: u32, walk: *Walk)->bool
    {
        let inst = ref function.code[at]
        if inst.type != .I64 or
           not writesValue(inst) or
           not .isAddress[inst.dst] or
           .definitions!.isVariable[inst.dst]
        {
            return false
        }

        if inst.op == .Mul
        {
            return not .isShiftedOnly(function, block, at) and .readProduct(function, graph, inst, walk)
        }

        walk.shift = inst.op == .Shl ? .constantOf(function, inst.b) : 0
        if not walk.shift or walk.shift > 63
        {
            return false
        }

        let product = .productBefore(function, block, at)
        if product != NoValue
        {
            return .readProduct(function, graph, ref function.code[product], walk)
        }

        walk.counter = inst.a
        return walk.shift >= MinShift
    }

    // Reads the counter and the stride of a product.
    mtd readProduct(function: *IrFunction, graph: *const FlowGraph, inst: *const IrInst, walk: *Walk)->bool
    {
        let isTurned = .definitions!.isVariable[inst.b]
        walk.counter = isTurned ? inst.b : inst.a
        walk.stride  = isTurned ? inst.a : inst.b

        // The stride is written once, outside of the loop.
        let loop = graph.loopOf[.definitions.block[inst.dst]]
        return not .definitions.isVariable[walk.stride] and
               not .constantOf(function, walk.stride) and
               not graph.isInLoop(.definitions.block[walk.stride], loop)
    }

    // Returns the product that the shift at `at` reads, when nothing else does and its operands did not change, or `NoValue`.
    mtd productBefore(function: *IrFunction, block: *const IrBlock, at: u32)->u32
    {
        let value = function.code[at].a
        let from  = .definitions!.at[value]
        if .definitions.isVariable[value] or
           from == NoValue or
           from < block.first or
           from >= at or
           function.code[from].op != .Mul or
           .reads[value] != 1
        {
            return NoValue
        }

        for k in from until at where writesValue(ref function.code[k])
        {
            let written = function.code[k].dst
            if written == function.code[from].a or written == function.code[from].b
            {
                return NoValue
            }
        }

        return from
    }

    mtd isShiftedOnly(function: *IrFunction, block: *const IrBlock, at: u32)->bool
    {
        for k in at + 1 until block.first + block.count where function.code[k].op == .Shl
        {
            if function.code[k].a == function.code[at].dst and .constantOf(function, function.code[k].b)
            {
                return .productBefore(function, block, k) == at
            }
        }

        return false
    }

    // Finds the only instruction of the loop that writes the counter, and tells whether it adds a constant.
    mtd findStep(function: *IrFunction, graph: *const FlowGraph, loop: u32, walk: *Walk)->bool
    {
        if not .definitions!.isVariable[walk.counter]
        {
            return false
        }

        walk.step = NoValue
        for ref block, i in function.blocks where graph.loopOf[i] == loop
        {
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                if not writesValue(inst) or inst.dst != walk.counter
                {
                    continue
                }

                if walk.step != NoValue
                {
                    return false
                }

                walk.step  = at
                walk.count = .countOf(function, graph, inst, loop)
            }
        }

        return walk.step != NoValue and walk.count != 0
    }

    // Returns the constant that `inst` adds to the counter it writes, or zero.
    mtd countOf(function: *IrFunction, graph: *const FlowGraph, inst: *const IrInst, loop: u32)->u64
    {
        var sum = inst
        if inst.op == .Copy
        {
            // The sum can have a name, as long as the same turn computes it.
            let at = .definitions!.at[inst.a]
            if .definitions.isVariable[inst.a] or
               at == NoValue or
               not graph.isInLoop(.definitions.block[inst.a], loop)
            {
                return 0
            }

            sum = ref function.code[at]
        }

        return sum.op == .Add and sum.a == inst.dst ? .constantOf(function, sum.b) : 0_u64
    }

    // Returns the constant that `value` holds, or zero.
    mtd constantOf(function: *IrFunction, value: u32)->u64
    {
        let at = .definitions!.at[value]
        return .definitions.isVariable[value] or at == NoValue or function.code[at].op != .Const ? 0_u64 : function.code[at].imm
    }

    // Gives the instruction at `at` the variable that `walk` describes. The ones of the loop start at `first`.
    mtd addWalk(at: u32, walk: *Walk, first: u64)
    {
        for i in first until .walks.count
        {
            let other = ref .walks[i]
            if other.counter == walk.counter and
               other.base == walk.base and
               other.stride == walk.stride and
               other.shift == walk.shift
            {
                .walkOf[at] = cast(u32, i)
                return
            }
        }

        if .walks.count - first < MaxWalks
        {
            .walkOf[at] = cast(u32, .walks.count)
            .walks.add(deref walk)
        }
    }

    // Counts the integers that the loop reads and that live from one turn to the next.
    mtd countIntegers(function: *IrFunction, graph: *const FlowGraph, loop: u32)->u64
    {
        var seen: Array!{u32}
        for ref block, i in function.blocks where graph.loopOf[i] == loop
        {
            for at in block.first until block.first + block.count
            {
                visitReads(function, ref function.code[at])
                {
                    let value = deref operand
                    let from  = .definitions!.at[value]
                    let isOld = .definitions.isVariable[value] or
                                from == NoValue or
                                not graph.isInLoop(.definitions.block[value], loop)
                    let isFree = not .definitions.isVariable[value] and
                                 from != NoValue and
                                 (function.code[from].op == .Const or function.code[from].op == .GlobalAddress)
                    if isInteger(function.values[value]) and
                       isOld and
                       not isFree and
                       not seen.contains(value)
                    {
                        seen.add(value)
                    }
                }
            }
        }

        return seen.count
    }

    // Compare the byte offset directly when both operands stay in range
    // after scaling. This lets the original induction variable disappear.
    mtd useScaledTest(function: *IrFunction, graph: *const FlowGraph, indices: *IndexSimplifier, walk: *Walk)
    {
        let block  = function.terminatorOf(walk.before).a
        let header = function.blocks[block]
        let end    = header.first + header.count - 1
        let branch = function.code[end]
        if branch.op != .Branch or
           branch.a != block or
           walk.step < header.first or
           walk.step + 2 != end
        {
            return
        }

        let step = function.code[walk.step]
        let test = function.code[end - 1]
        if (test.op != .LtS and test.op != .LtU) or
           test.type != .I64 or
           test.dst != branch.dst or
           (test.a != walk.counter and (step.op != .Copy or test.a != step.a))
        {
            return
        }

        for at in header.first until end where writesValue(ref function.code[at]) and function.code[at].dst == test.b
        {
            return
        }

        let top = (test.op == .LtU ? Swag.U64.Max : Swag.U64.Max >> 1) >> cast(u32, walk.shift)
        if indices.mostOf(function, graph, walk.counter, 6) <= top and indices.mostOf(function, graph, test.b, 6) <= top
        {
            walk.test = end - 1
        }
    }

    mtd rebuild(function: *IrFunction)
    {
        for ref walk in .walks
        {
            if walk.test != NoValue
            {
                walk.limit = function.addValue(.I64)
            }

            walk.value  = function.addValue(.I64)
            walk.growth = function.addValue(.I64)
        }

        .code.clear()
        .blocks.clear()
        for ref block, i in function.blocks
        {
            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                if at + 1 == block.first + block.count
                {
                    .startWalks(function, cast(u32, i), function.code[at].position)
                }

                var inst = function.code[at]
                if .walkOf[at] != NoValue
                {
                    let walk = ref .walks[.walkOf[at]]
                    if walk.test == at
                    {
                        inst.a = walk.value
                        inst.b = walk.limit
                    }
                    else
                    {
                        inst = IrInst{op: .Copy, type: .I64, dst: inst.dst, a: walk.value, position: inst.position}
                    }
                }

                .code.add(inst)
                for ref walk in .walks where walk.step == at
                {
                    .code.add(IrInst{op: .Add, type: .I64, dst: walk.value, a: walk.value, b: walk.growth, position: inst.position})
                }
            }

            .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    // Computes before a loop its variables, and what they grow by.
    mtd startWalks(function: *IrFunction, block, position: u32)
    {
        for ref walk in .walks where walk.before == block
        {
            let count = function.addValue(.I64)
            .code.add(IrInst{op: .Const, type: .I64, dst: count, imm: walk.count, position: position})
            let initial = walk.base == NoValue ? walk.value : function.addValue(.I64)
            .startWalk(function, walk, initial, walk.counter, position)
            if walk.base != NoValue
            {
                .code.add(IrInst{op: .Add, type: .I64, dst: walk.value, a: walk.base, b: initial, position: position})
            }

            .startWalk(function, walk, walk.growth, count, position)
            if walk.test != NoValue
            {
                .startWalk(function, walk, walk.limit, function.code[walk.test].b, position)
            }
        }
    }

    // Writes to `result` the value of `walk` for `counter`.
    mtd startWalk(function: *IrFunction, walk: *const Walk, result, counter, position: u32)
    {
        var from = counter
        if walk.stride != NoValue
        {
            from = function.addValue(.I64)
            .code.add(IrInst{op: .Mul, type: .I64, dst: from, a: counter, b: walk.stride, position: position})
        }

        let shift = function.addValue(.I64)
        .code.add(IrInst{op: .Const, type: .I64, dst: shift, imm: walk.shift, position: position})
        .code.add(IrInst{op: .Shl, type: .I64, dst: result, a: from, b: shift, position: position})
    }
}
