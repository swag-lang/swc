#global internal

using Core

// Runs several turns of a loop at the same time in the loop inside of it.
//
// `for j { for k { s += a[k] * b[j][k] } }` adds one number after the other, and each sum waits for the one before.
// The totals of four turns of the loop around do not wait for one another. In `for k { for j { c[j] += a[k] * b[k][j] } }`
// four turns load and store each `c[j]` only once.
//
// The loop around adds one block before and one after the loop inside. Most inner loops are a single
// block. A second block can stop a turn early when the loop touches no memory. What each instruction
// computes stays the same, and so does the order of the operations on each number. Memory that a turn writes must
// not be something that another turn accesses, unless both do it at the same place and in the same order. The
// bounds of the counters tell so, for the variables of the module and of the function.
struct LoopJammer
{
    private
    {
        head:     u32     // The block before the loop inside
        inner:    u32
        check:    u32     // Second test of the loop inside, or `NoValue`
        tail:     u32
        exit:     u32
        counter:  u32     // Counter of the loop around
        next:     u32     // Another value that gets its sum, or `NoValue`
        growth:   u32     // Instruction that computes this sum
        test:     u32
        position: u32
        start:    u64
        step:     u64
        width:    u32 = NoValue     // Length of a run for a pair of rows, or `NoValue` for constant steps
        before:   u32     // Where the step and the scale of the shared table are computed
        stride:   u32
        limit:    u64
        turns:    u64
        firstEnd: u32              // First instruction of `inner` that writes a variable that all turns share
        packed:   bool
        carries:  Array!{u32}
        initial:  Array!{u32}
        vectorOf: Array!{u32}
        seen:     Array!{bool}
        triangle: u32              // Shift that computes a triangular number, or NoValue
        store:    u32              // The only store of `inner`, or `NoValue`
        isIn:     Array!{bool}     // The value is written in the blocks
        isOwn:    Array!{bool}     // Each turn has a value of its own
        accesses: Array!{JamAccess}
        shared:   Array!{u32}     // New names of the values that all turns share
        names:    Array!{u32}     // The ones of a copy, `NoValue` for the shared ones
        code:     Array!{IrInst}
        blocks:   Array!{IrBlock}
    }
}

private const Copies = 4_u32

private struct JamAccess
{
    at:    u32
    block: u32
    reach: Reach
}

// Holds the bytes that an expression can reach: from `low` to `high` after the start of a variable.
private struct Reach
{
    isKnown: bool
    base:    u32 = NoValue     // Stack variable, `ModuleData`, or `NoValue` for a plain number
    low:     s64
    high:    s64
}

private const ModuleData = Swag.U32.Max - 1
private const MaxReach   = 1_s64 << 40

impl LoopJammer
{
    // Changes the first loop that can be, and tells whether there was one. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *FlowGraph, indices: *IndexSimplifier)->bool
    {
        var isReady = false
        for i in cast(u32, graph.loops.count)
        {
            if not .findBlocks(function, graph, i)
            {
                continue
            }

            if not isReady
            {
                indices.prepare(function, graph)
                isReady = true
            }

            if not .findCounter(function, indices)
            {
                continue
            }

            if .check != NoValue
            {
                if not .canStopEarly(function, indices)
                {
                    continue
                }
            }
            else if .width != NoValue
            {
                if not .classValues(function, indices) or not .checkTiles(function, graph, indices)
                {
                    continue
                }
            }
            else if not .classValues(function, indices) or
                    not .isWorthwhile(function) or
                    not .checkMemory(function, graph, indices)
            {
                continue
            }

            .packed   = .check != NoValue and .packEarlyFloats(function)
            .triangle = .findTriangle(function, graph, indices)
            .rebuild(function)
            return true
        }

        return false
    }
}

// Analysis.
private impl LoopJammer
{
    // T(x) = x*(x+1)/2. Successive turns can add x to the previous
    // triangular number when x grows by one and the product cannot wrap.
    mtd findTriangle(function: *IrFunction, graph: *FlowGraph, indices: *IndexSimplifier)->u32
    {
        if .check != NoValue or .width != NoValue or .step != 1
        {
            return NoValue
        }

        let defs = unwrap indices.definitions
        let body = function.blocks[.inner]
        for at in body.first + 1 until Math.min(.firstEnd, body.first + body.count - 1)
        {
            let shift   = function.code[at]
            let product = function.code[at - 1]
            if (shift.op != .ShrS and shift.op != .ShrU) or
               shift.type != .I64 or
               product.op != .Mul or
               product.dst != shift.a or
               not .isOwn[shift.dst] or
               defs.isVariable[shift.dst] or
               defs.numberOf(function, shift.b, 0) != 1
            {
                continue
            }

            let low  = defs.instructionOf(function, product.a)
            let high = defs.instructionOf(function, product.b)
            if low == null or
               low.op != .Add or
               defs.block[product.a] != .inner or
               high == null or
               high.op != .Add or
               high.a != product.a or
               defs.numberOf(function, high.b, 0) != 1
            {
                continue
            }

            // The other addend is shared by the copies. Bound x in the
            // original loop, which visits every copy as a separate turn.
            if (low.a == .counter and not .isOwn[low.b]) or (low.b == .counter and not .isOwn[low.a])
            {
                let x = .reachOf(function, graph, indices, product.a, at - 1, .inner, 0)
                if x.isKnown and x.base == NoValue and x.low >= 0 and x.high < 1_s64 << 31
                {
                    return at
                }
            }
        }

        return NoValue
    }

    // Finds the blocks of the loop around `loop`, an innermost one.
    mtd findBlocks(function: *IrFunction, graph: *FlowGraph, loop: u32)->bool
    {
        let outer = graph.loops[loop].parent
        .inner = graph.loops[loop].header
        if outer == NoValue
        {
            return false
        }

        let last = function.terminatorOf(.inner)
        .check = NoValue
        if last.op == .Branch and
           last.b != .inner and
           last.a != .inner and
           graph.loopOf[last.a] == loop
        {
            let again = function.terminatorOf(last.a)
            if again.op != .Branch or
               again.a != .inner or
               again.b != last.b or
               graph.predecessorsOf(last.a).count != 1
            {
                return false
            }

            .check = last.a
        }
        else if last.op != .Branch or (last.a == .inner) == (last.b == .inner)
        {
            return false
        }

        .head = graph.loops[outer].header
        .tail = last.a == .inner or .check != NoValue ? last.b : last.a
        if .head == .inner or
           .head == .tail or
           graph.loopOf[.head] != outer or
           graph.loopOf[.tail] != outer
        {
            return false
        }

        let first = function.terminatorOf(.head)
        let end   = function.terminatorOf(.tail)
        if first.op != .Jump or
           first.a != .inner or
           end.op != .Branch or
           (end.a != .head) or
           (end.b == .head) or
           graph.predecessorsOf(.inner).count != 2 or
           graph.predecessorsOf(.tail).count != (.check == NoValue ? 1_u64 : 2) or
           graph.predecessorsOf(.head).count != 2
        {
            return false
        }

        .exit = end.b
        return true
    }

    // Finds what counts the turns of the loop around, and how many it makes.
    mtd findCounter(function: *IrFunction, indices: *IndexSimplifier)->bool
    {
        const MinTurns = 8_u64
        const MaxLimit = 1_u64 << 31

        let end   = function.terminatorOf(.tail)
        let range = function.blocks[.tail]
        let test  = indices.definitions!.instructionOf(function, end.dst)
        if not test or
           (test.op != .LtS and test.op != .LtU) or
           (test.type != .I32 and test.type != .I64) or
           indices.definitions.block[end.dst] != .tail
        {
            return false
        }

        var limit: u64
        .test     = indices.definitions.at[end.dst]
        .position = test.position
        if not indices.isConstant(function, test.b, ref limit)
        {
            return false
        }

        // The test reads the counter or the sum it gets.
        .next    = NoValue
        .counter = test.a
        if not indices.definitions.isVariable[test.a]
        {
            .next    = test.a
            .counter = NoValue
            for at in range.first until range.first + range.count
            {
                let inst = ref function.code[at]
                if inst.op == .Copy and inst.a == .next
                {
                    if .counter != NoValue
                    {
                        return false
                    }

                    .counter = inst.dst
                }
            }
        }

        if .counter == NoValue or
           .counter < function.paramCount or
           not indices.definitions.isVariable[.counter]
        {
            return false
        }

        // One writer is before the loop, and the other one in the last block.
        let one = indices.firstWriter[.counter]
        let two = one == NoValue ? NoValue : indices.writers[one].next
        if two == NoValue or indices.writers[two].next != NoValue
        {
            return false
        }

        let isOneIn = indices.writers[one].block == .tail
        let inside  = indices.writers[isOneIn ? one : two]
        let outside = indices.writers[isOneIn ? two : one]
        if inside.block != .tail or
           outside.block == .tail or
           outside.block == .inner or
           outside.block == .head
        {
            return false
        }

        // Several names of the sum would hide what it is.
        var writer = ref function.code[inside.at]
        .growth = inside.at
        if writer.op == .Copy
        {
            let sum = indices.definitions.instructionOf(function, writer.a)
            if not sum or
               indices.definitions.block[writer.a] != .tail or
               (.next != NoValue and .next != writer.a)
            {
                return false
            }

            .next   = writer.a
            .growth = indices.definitions.at[writer.a]
            writer  = sum
        }

        if writer.op != .Add or
           writer.a != .counter or
           writer.type != test.type
        {
            return false
        }

        let begin = ref function.code[outside.at]
        if begin.op == .Const
        {
            .start = begin.imm & maskOf(begin.type)
        }
        else if begin.op != .Copy or not indices.isConstant(function, begin.a, ref .start)
        {
            return false
        }

        .width = NoValue
        if not indices.isConstant(function, writer.b, ref .step)
        {
            if .check != NoValue or
               .start != 0 or
               test.type != .I64 or
               .growth >= .test or
               limit < MinTurns or
               limit > MaxLimit
            {
                return false
            }

            let growth = indices.definitions.instructionOf(function, writer.b)
            var shift: u64
            if not growth or
               growth.op != .Shl or
               not indices.isConstant(function, growth.b, ref shift) or
               shift != 1
            {
                return false
            }

            .width  = growth.a
            .stride = writer.b
            .limit  = limit
            return true
        }

        if not .step or .step > MaxLimit or limit > MaxLimit or .start >= limit
        {
            return false
        }

        .turns = (limit - .start + .step - 1) / .step
        return .turns >= MinTurns
    }

    // One turn visits two neighboring runs of width w. The next starts 2*w elements later.
    // The turns can share a read from another table when their runs never reach that table.
    mtd checkTiles(function: *IrFunction, graph: *const FlowGraph, indices: *IndexSimplifier)->bool
    {
        // The width can be a variable of an enclosing loop. Every expression that depends
        // on it must have read its current value on the way into this pair of loops.
        let incoming = graph.predecessorsOf(.head)
        .before = incoming[0] == .tail ? incoming[1] : incoming[0]
        if .countWriters(function, .before, .width) or indices.definitions!.block[.stride] != .before
        {
            return false
        }

        let it = function.blocks[.inner]
        if .isIn[.width] or
           .isIn[.stride] or
           it.count < 5 or
           it.count > 40 or
           function.terminatorOf(.inner).a != .inner or
           function.blocks[.tail].count != (.next == NoValue ? 3_u32 : 4)
        {
            return false
        }

        let last = it.first + it.count - 1
        let test = ref function.code[last - 1]
        let move = ref function.code[last - 2]
        let add  = move.op == .Copy ? ref function.code[last - 3] : move
        var step: u64
        if test.dst != function.code[last].dst or
           (test.op != .LtS and test.op != .LtU) or
           test.b != .width or
           test.a != add.dst or
           add.op != .Add or
           add.a != move.dst or
           (move.op == .Copy and move.a != add.dst) or
           not indices.isConstant(function, add.b, ref step) or
           step != 1 or
           .countWriters(function, .inner, add.a) != 1 or
           .countWriters(function, .head, add.a) != 1
        {
            return false
        }

        let head = function.blocks[.head]
        for at in head.first until head.first + head.count - 1 where function.code[at].dst == add.a
        {
            let init = ref function.code[at]
            var first: u64
            if init.op != .Copy or not indices.isConstant(function, init.a, ref first) or first
            {
                return false
            }
        }

        var table, shared: Reach
        var store = false
        for access in .accesses
        {
            if access.block != .inner
            {
                return false
            }

            let inst  = ref function.code[access.at]
            let own   = .isOwn[inst.a]
            let reach = .tileRange(function, indices, inst, add.a, own)
            if not reach.isKnown or (not own and inst.op != .Load)
            {
                return false
            }

            let known = own ? ref table : ref shared
            if known.isKnown and (known.low != reach.low or known.high != reach.high)
            {
                return false
            }

            deref known = reach
            store       = store or inst.op == .Store
        }

        return store and shared.isKnown and (shared.high <= table.low or table.high <= shared.low)
    }

    // Returns a half-open interval of module data. The field must fit in one element.
    mtd tileRange(function: *IrFunction, indices: *IndexSimplifier, inst: *const IrInst, index: u32, own: bool)->Reach
    {
        let defs    = unwrap indices.definitions
        let address = defs.instructionOf(function, inst.a)
        if not address or address.op != .Add or defs.block[inst.a] != .inner
        {
            return Reach{}
        }

        let offset = defs.instructionOf(function, address.b)
        var shift: u64
        if not offset or
           offset.op != .Shl or
           defs.block[address.b] != .inner or
           not indices.isConstant(function, offset.b, ref shift) or
           shift > 8 or
           inst.imm > 1_u64 << shift or
           inst.imm + sizeOf(inst.type) > 1_u64 << shift
        {
            return Reach{}
        }

        var base   = address.a
        var length = .limit
        if own
        {
            let row = defs.instructionOf(function, base)
            if offset.a != index or not row or row.op != .Add or defs.block[base] != .head
            {
                return Reach{}
            }

            let start = defs.instructionOf(function, row.b)
            if not start or
               start.op != .Shl or
               start.a != .counter or
               start.b != offset.b or
               defs.block[row.b] != .head
            {
                return Reach{}
            }

            base = row.a
            let half = defs.instructionOf(function, base)
            if half and half.op == .Add
            {
                let bytes = defs.instructionOf(function, half.b)
                if not bytes or
                   bytes.op != .Shl or
                   bytes.a != .width or
                   bytes.b != offset.b or
                   defs.block[half.b] != .before
                {
                    return Reach{}
                }

                base = half.a
            }
        }
        else
        {
            // k < w, so k * (length / w) < length when the length is positive.
            let product = defs.instructionOf(function, offset.a)
            if not product or
               product.op != .Mul or
               product.a != index or
               defs.block[offset.a] != .inner
            {
                return Reach{}
            }

            let stride = defs.instructionOf(function, product.b)
            if not stride or
               defs.block[product.b] != .before or
               (stride.op != .DivS and stride.op != .DivU) or
               stride.b != .width or
               not indices.isConstant(function, stride.a, ref length) or
               not length or
               length > 1_u64 << 31
            {
                return Reach{}
            }
        }

        let root = defs.instructionOf(function, base)
        if not root or root.op != .GlobalAddress or root.imm > cast(u64, MaxReach)
        {
            return Reach{}
        }

        return Reach{true, ModuleData, cast(s64, root.imm), cast(s64, root.imm + (length << shift))}
    }

    // A turn can stop at its limit or on a comparison of floats. All turns start their counters at
    // the same constant and advance by one. Only the comparison can make them stop at different times.
    mtd canStopEarly(function: *IrFunction, indices: *IndexSimplifier)->bool
    {
        const MaxWork = 40_u32
        let body  = function.blocks[.inner]
        let check = function.blocks[.check]
        if .next != NoValue or
           .growth >= .test or
           .step != 1 or
           .start + .turns > 0x7FFFFFFF or
           body.count < 3 or
           check.count < 2 or
           function.blocks[.head].count + body.count + check.count + function.blocks[.tail].count > MaxWork
        {
            return false
        }

        let cmp   = ref function.code[check.first + check.count - 2]
        let limit = ref function.code[body.first + body.count - 2]
        let add   = ref function.code[body.first + body.count - 3]
        var step, bound: u64
        if cmp.dst != function.terminatorOf(.check).dst or
           (cmp.op != .LtF and cmp.op != .LeF) or
           limit.dst != function.terminatorOf(.inner).dst or
           (limit.op != .LtS and limit.op != .LtU) or
           add.op != .Add or
           add.dst != limit.a or
           add.a != limit.a or
           not indices.isConstant(function, add.b, ref step) or
           step != 1 or
           not indices.isConstant(function, limit.b, ref bound) or
           bound < 16 or
           bound > 1_u64 << 30
        {
            return false
        }

        return .independentTurns(function, indices, body.first + body.count - 3)
    }

    // Only the last block may pass its results to another turn. It runs once per turn, in order.
    mtd independentTurns(function: *IrFunction, indices: *IndexSimplifier, step: u32)->bool
    {
        reset(ref .isIn, function.values.count, false)
        reset(ref .isOwn, function.values.count, true)
        var inTail: Array!{bool}
        reset(ref inTail, function.values.count, false)
        .store = NoValue
        var starts = false
        for block in [.head, .inner, .check, .tail]
        {
            let range = function.blocks[block]
            for at in range.first until range.first + range.count - 1
            {
                let inst = ref function.code[at]
                if inst.op == .Nop
                {
                    continue
                }

                if not writesValue(inst) or
                   traitsOf(inst.op) & (.LoadsMemory | .Effect | .Divides | .ReadsList) or
                   isOptional(inst)
                {
                    return false
                }

                if inst.dst == function.code[step].dst and at != step
                {
                    var initial: u64
                    if block != .head or
                       starts or
                       inst.op != .Copy or
                       not indices.isConstant(function, inst.a, ref initial) or
                       initial != 0
                    {
                        return false
                    }

                    starts = true
                }

                if block == .tail
                {
                    if .isIn[inst.dst]
                    {
                        return false
                    }

                    inTail[inst.dst] = true
                }
                else
                {
                    .isIn[inst.dst] = true
                }
            }
        }

        if not starts or .isIn[.counter]
        {
            return false
        }

        // The second test does not run when the counter is exhausted, so its definitions
        // cannot supply a missing argument of the last block.
        var written: Array!{bool}
        reset(ref written, function.values.count, false)
        inTail[.counter] = false
        for block in [.head, .inner, .tail, .check]
        {
            let range = function.blocks[block]
            for at in range.first until range.first + range.count
            {
                let inst  = ref function.code[at]
                var valid = true
                visitReads(function, inst)
                {
                    let v = deref operand
                    if (.isIn[v] and not written[v]) or
                       (block != .tail and inTail[v]) or
                       (v == function.code[.test].dst and inst.op != .Branch) or
                       (block == .tail and v == .counter and at > .growth and at != .test)
                    {
                        valid = false
                    }
                }

                if not valid
                {
                    return false
                }

                if block != .tail and writesValue(inst)
                {
                    written[inst.dst] = true
                }
            }
        }

        // The group also replaces the last comparison with its own.
        .isIn[function.code[.test].dst] = true
        for ref range, i in function.blocks where i != .head and i != .inner and i != .check and i != .tail
        {
            for at in range.first until range.first + range.count
            {
                var valid = true
                visitReads(function, ref function.code[at])
                {
                    valid = valid and not .isIn[deref operand]
                }

                if not valid
                {
                    return false
                }
            }
        }

        .isIn[.counter] = true
        return true
    }

    // Floating point state can stay packed while all four turns continue.
    // The integer limit is synchronized, and the tail only needs integers.
    mtd packEarlyFloats(function: *IrFunction)->bool
    {
        if function.isStrictFloat
        {
            return false
        }

        let inner = function.blocks[.inner]
        let check = function.blocks[.check]
        let stop  = function.code[check.first + check.count - 2]
        if stop.type != .F64 or inner.count + check.count < 9
        {
            return false
        }

        .carries.clear()
        .initial.clear()
        reset(ref .seen, function.values.count, false)
        reset(ref .vectorOf, function.values.count, NoValue)
        for block in [.inner, .check]
        {
            let item = function.blocks[block]
            let end  = item.first + item.count - (block == .inner ? 3_u32 : 2_u32)
            for at in item.first until end
            {
                let inst = ref function.code[at]
                if inst.op == .Nop
                {
                    continue
                }

                if inst.type != .F64
                {
                    return false
                }

                switch inst.op
                {
                case .Const, .Copy, .AddF, .SubF, .MulF, .NegF, .MulAddF: break
                default: return false
                }

                visitReads(function, inst)
                {
                    let v = deref operand
                    if function.values[v] != .F64
                    {
                        return false
                    }

                    if not .seen[v]
                    {
                        .initial.add(v)
                        .seen[v] = true
                    }
                }

                .seen[inst.dst] = true
            }
        }

        for v in [stop.a, stop.b] where not .seen[v]
        {
            .initial.add(v)
            .seen[v] = true
        }

        for v in .initial where .isIn[v]
        {
            // A scalar continuation starts after the vector comparison.
            // Every value it reads before writing keeps the current lane.
            .carries.add(v)
        }

        let tail = function.blocks[.tail]
        for at in tail.first until tail.first + tail.count
        {
            visitReads(function, ref function.code[at])
            {
                let v = deref operand
                if function.values[v] == .F64 and .isIn[v]
                {
                    return false
                }
            }
        }

        return true
    }

    // Finds the values that are the same in every turn of the loop around, and checks that no turn reads what
    // another one computed.
    mtd classValues(function: *IrFunction, indices: *IndexSimplifier)->bool
    {
        reset(ref .isIn, function.values.count, false)
        reset(ref .isOwn, function.values.count, false)
        .accesses.clear()
        .store = NoValue
        for block in [.head, .inner, .tail]
        {
            let range = function.blocks[block]
            for at in range.first until range.first + range.count - 1
            {
                let inst   = ref function.code[at]
                let traits = traitsOf(inst.op)
                if inst.op == .Load or inst.op == .Store
                {
                    .accesses.add(JamAccess{at, block, Reach{}})
                    if inst.op == .Store and block == .inner and .width == NoValue
                    {
                        if .store != NoValue
                        {
                            return false
                        }

                        .store = at
                    }
                }
                else if inst.op != .Nop and
                        ((traits & (IrTraits.LoadsMemory | IrTraits.Effect | IrTraits.Divides)) or
                         (.width != NoValue and traits & .ReadsList) or
                         isOptional(inst))
                {
                    return false
                }

                if writesValue(inst)
                {
                    .isIn[inst.dst] = true
                }
            }
        }

        // What is read was written before in the same turn, except for the counter of the loop around.
        var written: Array!{bool}
        reset(ref written, function.values.count, false)
        for block in [.head, .inner, .tail]
        {
            let range = function.blocks[block]
            for at in range.first until range.first + range.count
            {
                let inst   = ref function.code[at]
                var isGood = true
                visitReads(function, inst)
                {
                    let value = deref operand
                    if .isIn[value] and value != .counter and not written[value]
                    {
                        isGood = false
                    }

                    // The sum stays with the loop.
                    if value == .next and at != .test and inst.op != .Copy
                    {
                        isGood = false
                    }

                    if value == .counter and block == .tail and at > .growth and at != .test
                    {
                        isGood = false
                    }
                }

                if not isGood
                {
                    return false
                }

                if writesValue(inst)
                {
                    written[inst.dst] = true
                }
            }
        }

        // Nothing reads the values after the loop, but for the counter and the other value that is the same then.
        for ref block, i in function.blocks where i != .head and i != .inner and i != .tail
        {
            for at in block.first until block.first + block.count
            {
                var isGood = true
                visitReads(function, ref function.code[at])
                {
                    isGood = isGood and (not .isIn[deref operand] or deref operand == .counter or deref operand == .next)
                }

                if not isGood
                {
                    return false
                }
            }
        }

        .spreadOwn(function)
        return .checkShared(function, indices)
    }

    // Marks what depends on the counter, or on a load that can read something else.
    mtd spreadOwn(function: *IrFunction)
    {
        .isOwn[.counter] = true
        var changed = true
        while changed
        {
            changed = false
            for block in [.head, .inner, .tail]
            {
                let range = function.blocks[block]
                for at in range.first until range.first + range.count
                {
                    let inst = ref function.code[at]
                    if not writesValue(inst) or .isOwn[inst.dst]
                    {
                        continue
                    }

                    var isOwn = inst.op == .Load and (block != .inner or .isStored(function, inst))
                    visitReads(function, inst)
                    {
                        isOwn = isOwn or .isOwn[deref operand]
                    }

                    if isOwn
                    {
                        .isOwn[inst.dst] = true
                        changed = true
                    }
                }
            }
        }
    }

    // Tells whether `inst` accesses the place that the store of `inner` writes.
    mtd isStored(function: *IrFunction, inst: *const IrInst)->bool
    {
        if .store == NoValue
        {
            return false
        }

        let store = ref function.code[.store]
        return store.a == inst.a and store.imm == inst.imm and store.type == inst.type
    }

    // Checks that writing once the shared values is possible.
    mtd checkShared(function: *IrFunction, indices: *IndexSimplifier)->bool
    {
        // The store has the same address in every turn, and all the turns go on together.
        let last = function.terminatorOf(.inner)
        if .isOwn[last.dst] or (.store != NoValue and .isOwn[function.code[.store].a])
        {
            return false
        }

        .firstEnd = NoValue
        for block in [.head, .inner, .tail]
        {
            let range = function.blocks[block]
            for at in range.first until range.first + range.count - 1
            {
                let inst = ref function.code[at]
                if not writesValue(inst) and inst.op != .Store
                {
                    continue
                }

                let isShared = inst.op != .Store and not .isOwn[inst.dst]
                if block == .inner
                {
                    if isShared and indices.definitions!.isVariable[inst.dst]
                    {
                        .firstEnd = Swag.min(.firstEnd, at)
                    }
                    else if not isShared and at > .firstEnd
                    {
                        return false
                    }
                }
                else if isShared and indices.definitions!.isVariable[inst.dst]
                {
                    // One place gives the first value of the counter.
                    if block == .tail or .countWriters(function, block, inst.dst) != 1
                    {
                        return false
                    }
                }
            }
        }

        return true
    }

    mtd countWriters(function: *IrFunction, block, value: u32)->u32
    {
        let range = function.blocks[block]
        var count = 0_u32
        for at in range.first until range.first + range.count
        {
            let inst = ref function.code[at]
            count += writesValue(inst) and inst.dst == value ? 1 : 0
        }

        return count
    }

    // Tells whether the turns wait for a sum of floats, or load and store the same places. A long loop has
    // enough to do while it waits.
    mtd isWorthwhile(function: *IrFunction)->bool
    {
        const MaxInner = 16_u32

        let range   = function.blocks[.inner]
        var count   = 0_u32
        var isGood  = false
        var isTotal = false
        for at in range.first until range.first + range.count
        {
            let inst = ref function.code[at]
            if inst.op == .Nop or inst.op == .Const or inst.op == .Copy
            {
                continue
            }

            count  += 1
            isGood = isGood or (inst.op == .Load and .store != NoValue and .isStored(function, inst))
            if writesValue(inst) and
               .isOwn[inst.dst] and
               (inst.op == .AddF or inst.op == .SubF or inst.op == .MulAddF)
            {
                isTotal = isTotal or .isTotal(function, inst)
            }
        }

        return count <= MaxInner and (isGood or isTotal)
    }

    // Tells whether `sum`, in the loop inside, adds to a variable that then gets the result.
    mtd isTotal(function: *IrFunction, sum: *IrInst)->bool
    {
        let range = function.blocks[.inner]
        for at in range.first until range.first + range.count
        {
            let inst = ref function.code[at]
            let into = inst.op == .Copy and inst.a == sum.dst ? inst.dst : inst == sum ? sum.dst : NoValue
            if into != NoValue and
               (sum.a == into or
                (sum.op != .MulAddF and sum.b == into) or
                (sum.op == .MulAddF and cast(u32, sum.imm) == into))
            {
                return true
            }
        }

        return false
    }
}

// Memory.
private impl LoopJammer
{
    // Tells whether the accesses can change their order.
    mtd checkMemory(function: *IrFunction, graph: *const FlowGraph, indices: *IndexSimplifier)->bool
    {
        const MaxAccesses = 24_u64

        if .accesses.count > MaxAccesses
        {
            return false
        }

        for ref access in .accesses
        {
            let inst = function.code[access.at]
            access.reach = .reachOf(function, graph, indices, inst.a, access.at, access.block, 0)
            access.reach = sumOf(access.reach, Reach{true, NoValue, cast #bit(s64, inst.imm), cast #bit(s64, inst.imm)})
        }

        for ref one, i in .accesses
        {
            for k in i to .accesses.count - 1
            {
                let other = ref .accesses[k]
                if function.code[one.at].op != .Store and function.code[other.at].op != .Store
                {
                    continue
                }

                // The first blocks stay in order, and the last ones too.
                if one.block == other.block and one.block != .inner
                {
                    continue
                }

                if not .areApart(function, one, other) and not .areTogether(function, indices, one, other)
                {
                    return false
                }
            }
        }

        return true
    }

    mtd areApart(function: *IrFunction, one, other: *const JamAccess)->bool
    {
        if not one.reach.isKnown or
           not other.reach.isKnown or
           one.reach.base == NoValue or
           other.reach.base == NoValue
        {
            return false
        }

        return one.reach.base != other.reach.base or
               one.reach.high + sizeOf(function.code[one.at].type) <= other.reach.low or
               other.reach.high + sizeOf(function.code[other.at].type) <= one.reach.low
    }

    // Tells whether both access one place at each turn of the loop inside, never the one of another turn.
    mtd areTogether(function: *IrFunction, indices: *IndexSimplifier, one, other: *const JamAccess)->bool
    {
        let inst = ref function.code[one.at]
        if one.block != .inner or
           other.block != .inner or
           not .isStored(function, inst) or
           not .isStored(function, ref function.code[other.at])
        {
            return false
        }

        var stride: s64
        if not .strideOf(function, indices, inst.a, 0, ref stride)
        {
            return false
        }

        let size = cast(s64, sizeOf(inst.type))
        return stride >= size or stride <= -size
    }

    // Finds how much `value` grows from one turn of the loop inside to the next.
    mtd strideOf(function: *IrFunction, indices: *IndexSimplifier, value, depth: u32, stride: *s64)->bool
    {
        const MaxDepth  = 6_u32
        const MaxFactor = 1_u64 << 24

        deref stride = 0
        if not .isWrittenIn(function, .inner, value)
        {
            return true
        }

        var bits: u64
        if indices.definitions!.isVariable[value]
        {
            // One instruction adds a constant to the counter, after what reads it.
            if .countWriters(function, .inner, value) != 1
            {
                return false
            }

            let range = function.blocks[.inner]
            for at in range.first until range.first + range.count
            {
                var inst = ref function.code[at]
                if not writesValue(inst) or inst.dst != value
                {
                    continue
                }

                if inst.op == .Copy
                {
                    let sum = indices.definitions.instructionOf(function, inst.a)
                    if not sum or indices.definitions.block[inst.a] != .inner
                    {
                        return false
                    }

                    inst = sum
                }

                if inst.op != .Add or
                   inst.a != value or
                   not indices.isConstant(function, inst.b, ref bits) or
                   not bits or
                   bits > MaxFactor
                {
                    return false
                }

                deref stride = cast(s64, bits)
                return true
            }

            return false
        }

        let def = indices.definitions.instructionOf(function, value)
        if not def or depth > MaxDepth or def.type != .I64
        {
            return false
        }

        var other: s64
        switch def.op
        {
        case .Copy:
            return .strideOf(function, indices, def.a, depth + 1, stride)

        case .Add:
            if not .strideOf(function, indices, def.a, depth + 1, stride) or not .strideOf(function, indices, def.b, depth + 1, ref other)
            {
                return false
            }

            deref stride += other
            return deref stride < MaxReach and deref stride > -MaxReach

        case .Mul, .Shl:
            if not .strideOf(function, indices, def.a, depth + 1, stride) or not indices.isConstant(function, def.b, ref bits)
            {
                return false
            }

            if def.op == .Shl
            {
                bits = bits < 24 ? 1_u64 << cast(u32, bits) : 0
            }

            if not bits or bits > MaxFactor or deref stride > MaxReach / cast(s64, MaxFactor)
            {
                return false
            }

            deref stride *= cast(s64, bits)
            return true

        default:
            return false
        }
    }

    mtd isWrittenIn(function: *IrFunction, block, value: u32)->bool => .isIn[value] and .countWriters(function, block, value) != 0

    // Finds the bytes that `value` can point to where the instruction at `at` of `block` reads it.
    mtd reachOf(function: *IrFunction, graph: *const FlowGraph, indices: *IndexSimplifier, value, at, block, depth: u32)->Reach
    {
        const MaxDepth = 10_u32
        const MaxSteps = 6_u32

        if depth > MaxDepth
        {
            return Reach{}
        }

        if indices.definitions!.isVariable[value]
        {
            return numberReach(.mostAt(function, graph, indices, value, at, block))
        }

        let def = indices.definitions.instructionOf(function, value)
        if not def
        {
            return Reach{}
        }

        let defAt    = indices.definitions.at[value]
        let defBlock = indices.definitions.block[value]
        var bits: u64
        switch def.op
        {
        case .SlotAddress:
            return shiftedReach(def.a, def.imm)

        case .GlobalAddress:
            return shiftedReach(ModuleData, def.imm)

        case .Const:
            return def.type == .I64 ? shiftedReach(NoValue, def.imm) : Reach{}

        case .Copy:
            return .reachOf(function, graph, indices, def.a, defAt, defBlock, depth + 1)

        case .ExtendU, .ExtendS:
            if def.type != .I64 or function.values[def.a] != .I32
            {
                return Reach{}
            }

            let most = indices.definitions.isVariable[def.a] ?
                       .mostAt(function, graph, indices, def.a, defAt, defBlock) :
                       indices.mostOf(function, graph, def.a, MaxSteps)
            return def.op == .ExtendU or most <= 0x7FFF_FFFF ? numberReach(most) : Reach{}

        case .Add:
            if def.type != .I64
            {
                return Reach{}
            }

            return sumOf(.reachOf(function, graph, indices, def.a, defAt, defBlock, depth + 1),
                         .reachOf(function, graph, indices, def.b, defAt, defBlock, depth + 1))

        case .Mul, .Shl:
            if def.type != .I64 or not indices.isConstant(function, def.b, ref bits)
            {
                return Reach{}
            }

            if def.op == .Shl
            {
                bits = bits < 32 ? 1_u64 << cast(u32, bits) : 0
            }

            let reach = .reachOf(function, graph, indices, def.a, defAt, defBlock, depth + 1)
            if not bits or bits > 1_u64 << 32 or not reach.isKnown or reach.base != NoValue
            {
                return Reach{}
            }

            let factor = cast(s64, bits)
            let most   = MaxReach / factor
            return reach.low < -most or reach.high > most ? Reach{} : Reach{true, NoValue, reach.low * factor, reach.high * factor}

        default:
            return Reach{}
        }
    }

    // Returns the greatest value of the counter `value` where the instruction at `at` of `block` reads it.
    mtd mostAt(function: *IrFunction, graph: *const FlowGraph, indices: *IndexSimplifier, value, at, block: u32)->u64
    {
        const MaxSteps = 6_u32

        let most = indices.mostOfCounter(function, graph, value, MaxSteps)
        if most == Swag.U64.Max
        {
            return most
        }

        // Before the step of the turn, it has not grown yet.
        var writer = indices.firstWriter[value]
        for _ in 2
        {
            let step = indices.writers[writer]
            var inst = ref function.code[step.at]
            if inst.op == .Copy
            {
                inst = indices.definitions!.instructionOf(function, inst.a) orelse inst
            }

            var bits: u64
            if inst.op == .Add and
               inst.a == value and
               indices.isConstant(function, inst.b, ref bits) and
               graph.isInLoop(block, graph.loopOf[step.block]) and
               (block != step.block or at < step.at)
            {
                return most - bits
            }

            writer = step.next
        }

        return most
    }
}

private func numberReach(most: u64)->Reach => most > cast(u64, MaxReach) ? Reach{} : Reach{true, NoValue, 0, cast(s64, most)}

private func shiftedReach(base: u32, bits: u64)->Reach
{
    let offset = cast #bit(s64, bits)
    return offset > MaxReach or offset < -MaxReach ? Reach{} : Reach{true, base, offset, offset}
}

private func sumOf(one, other: Reach)->Reach
{
    if not one.isKnown or not other.isKnown or (one.base != NoValue and other.base != NoValue)
    {
        return Reach{}
    }

    if other.low > MaxReach or other.low < -MaxReach or other.high > MaxReach or other.high < -MaxReach
    {
        return Reach{}
    }

    let low  = one.low + other.low
    let high = one.high + other.high
    return low < -MaxReach or high > MaxReach ? Reach{} : Reach{true, one.base != NoValue ? one.base : other.base, low, high}
}

// The new code.
private impl LoopJammer
{
    // Writes the new loop before the old one, which makes the turns that are left.
    mtd rebuild(function: *IrFunction)
    {
        // With two exits each turn gets a branch and both blocks to resume on its own.
        let added = .width != NoValue ? 5_u32 : .check == NoValue ? 3_u32 : (.packed ? 6_u32 : 4_u32) + 3 * Copies
        let old   = OldLoop{head: .head, tail: .tail, counter: .counter, next: .next, added: added}

        let isAll = .width == NoValue and .turns % Copies == 0
        reset(ref .shared, function.values.count, NoValue)
        reset(ref .names, function.values.count * Copies, NoValue)
        .code.clear()
        .blocks.clear()
        for i in cast(u32, function.blocks.count)
        {
            if i == .head
            {
                .writeLoop(function, ref old, i, isAll)
            }

            old.copyBlock(function, ref .code, ref .blocks, i)
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    mtd writeLoop(function: *IrFunction, old: *const OldLoop, place: u32, isAll: bool)
    {
        // Before the loop inside.
        var first = cast(u32, .code.count)
        let type  = function.values[.counter]
        var head  = place
        var growth, limit, bound: u32
        if .width != NoValue
        {
            // A complete group fits exactly when 0 < w <= limit / (2 * Copies).
            let one     = .constant(function, type, 1)
            let less    = function.compute(ref .code, IrInst{op: .Sub, type: type, dst: NoValue, a: .width, b: one})
            let maximum = .constant(function, type, .limit / (Copies * 2))
            let run     = function.addValue(.I8)
            .code.add(IrInst{op: .LtU, type: type, dst: run, a: less, b: maximum})
            let copies = .constant(function, type, Copies)
            growth = function.compute(ref .code, IrInst{op: .Mul, type: type, dst: NoValue, a: .stride, b: copies})
            bound  = .constant(function, type, .limit)
            limit  = function.compute(ref .code, IrInst{op: .Sub, type: type, dst: NoValue, a: bound, b: growth})
            .branch(first, run, place + 1, place + old.added)
            head  += 1
            first = cast(u32, .code.count)
        }

        .names[.counter] = .counter
        for copy in 1 until Copies
        {
            let distance = .width != NoValue ? .stride : .constant(function, type, .step * copy)
            let base     = .width != NoValue ? .names[(copy - 1) * .shared.count + .counter] : .counter
            .names[copy * .shared.count + .counter] = function.compute(ref .code, IrInst{op: .Add, type: type, dst: NoValue, a: base, b: distance, position: .position})
        }

        .copyTurns(function, .head, NoValue)
        if .packed
        {
            .writeInitialVectors(function)
        }

        .code.add(IrInst{op: .Jump, dst: NoValue, a: head + 1, position: .position})
        .blocks.add(IrBlock{first, cast(u32, .code.count) - first})

        // The loop inside.
        if .packed
        {
            .writePackedUntilExit(function, head + 1, place + old.added - 1)
        }
        else if .check != NoValue
        {
            .writeUntilExit(function, head + 1, place + old.added - 1)
        }
        else
        {
            first = cast(u32, .code.count)
            .copyTurns(function, .inner, .firstEnd)
            let range = function.blocks[.inner]
            for at in Swag.min(.firstEnd, range.first + range.count - 1) until range.first + range.count
            {
                .copy(function, at, 0)
            }

            let last = .code.backPtr()
            last.a = last.a == .inner ? head + 1 : head + 2
            last.b = last.b == .inner ? head + 1 : head + 2
            .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
        }

        // After it.
        first = cast(u32, .code.count)
        .copyTurns(function, .tail, NoValue)
        if .width == NoValue
        {
            growth = .constant(function, type, .step * Copies)
        }

        .code.add(IrInst{op: .Add, type: type, dst: .counter, a: .counter, b: growth, position: .position})
        if .width == NoValue
        {
            limit = .constant(function, type, .start + .step * (.turns / Copies * Copies))
        }

        let truth = function.addValue(.I8)
        let cmp   = .width != NoValue ? IrOp.LeU : function.code[.test].op
        .code.add(IrInst{op: cmp, type: type, dst: truth, a: .counter, b: limit, position: .position})
        if .width == NoValue
        {
            .branch(first, truth, head, isAll ? old.targetOf(.tail, .exit) : place + old.added)
        }
        else
        {
            .branch(first, truth, head, head + 3)
            first = cast(u32, .code.count)
            let remains = function.addValue(.I8)
            .code.add(IrInst{op: .LtU, type: type, dst: remains, a: .counter, b: bound, position: .position})
            .branch(first, remains, place + old.added, old.targetOf(.tail, .exit))
        }
    }

    mtd writeInitialVectors(function: *IrFunction)
    {
        for v in .initial
        {
            let first = .nameOf(function, v, 0)
            var vector = function.compute(ref .code, packedInst(packedDetail(.Splat, .F64, true), first, first, .position))
            if .isIn[v]
            {
                for lane in 1 until Copies
                {
                    let scalar = .nameOf(function, v, lane)
                    vector = function.compute(ref .code, packedInst(packedDetail(.Insert, .F64, true, cast(u8, lane)), vector, scalar, .position))
                }
            }

            .vectorOf[v] = vector
        }
    }

    mtd writeFloatPart(function: *IrFunction, block, end: u32)
    {
        let home = function.blocks[block]
        for at in home.first until home.first + home.count - end
        {
            let inst = function.code[at]
            if inst.op == .Nop
            {
                continue
            }

            var next: IrInst
            switch inst.op
            {
            case .Const:
                let value = .constant(function, .F64, inst.imm)
                next = packedInst(packedDetail(.Splat, .F64, true), value, value, inst.position)

            case .Copy:
                next = {op: .Copy, type: .V256, a: .vectorOf[inst.a], position: inst.position}

            case .MulAddF:
                next = packedInst(packedDetail(.MulAdd, .F64, true), .vectorOf[inst.b], .vectorOf[inst.imm], inst.position)
                next.imm = .vectorOf[inst.a]

            case .NegF:
                let sign = .constant(function, .I64, 1_u64 << 63)
                let bits = function.compute(ref .code, packedInst(packedDetail(.Splat, .I64, true), sign, sign, inst.position))
                next = packedInst(packedDetail(.Xor, .I64, true), .vectorOf[inst.a], bits, inst.position)

            default:
                let op = inst.op == .AddF ? IrVector.Add : inst.op == .SubF ? IrVector.Sub : IrVector.Mul
                next = packedInst(packedDetail(op, .F64, true, isRounded(ref inst) ? RoundedLanes : 0_u8), .vectorOf[inst.a], .vectorOf[inst.b], inst.position)
            }

            if .vectorOf[inst.dst] == NoValue
            {
                .vectorOf[inst.dst] = function.addValue(.V256)
            }

            next.dst = .vectorOf[inst.dst]
            .code.add(next)
        }
    }

    mtd writePackedUntilExit(function: *IrFunction, start, done: u32)
    {
        let body  = function.blocks[.inner]
        let end   = body.first + body.count - 1
        let first = cast(u32, .code.count)
        .writeFloatPart(function, .inner, 3)
        .copy(function, end - 2, 0)
        .copy(function, end - 1, 0)
        let more = .nameOf(function, function.code[end].dst, 0)
        .branch(first, more, start + 1, start + 2)

        let next  = cast(u32, .code.count)
        let check = function.blocks[.check]
        let cmp   = function.code[check.first + check.count - 2]
        .writeFloatPart(function, .check, 2)
        let op    = cmp.op == .LeF ? IrVector.Ge : IrVector.Gt
        let lanes = function.compute(ref .code, packedInst(packedDetail(op, .F64, true), .vectorOf[cmp.b], .vectorOf[cmp.a], cmp.position))
        let mask  = function.compute(ref .code, packedInst(packedDetail(.SignMask, .I64, true), lanes, lanes, cmp.position))
        let full  = .constant(function, .I32, (1_u64 << Copies) - 1)
        let all   = function.compute(ref .code, IrInst{op: .Eq, type: .I32, a: mask, b: full, position: cmp.position})
        .branch(next, all, start, start + 3)

        let leave = cast(u32, .code.count)
        .sharePackedCount(function, function.code[end - 2].dst)
        .code.add(IrInst{op: .Jump, dst: NoValue, a: done, position: cmp.position})
        .blocks.add(IrBlock{leave, cast(u32, .code.count) - leave})

        let resume = cast(u32, .code.count)
        .sharePackedCount(function, function.code[end - 2].dst)
        for v in .carries
        {
            for lane in Copies
            {
                let vector = .vectorOf[v]
                var pick   = packedInst(packedDetail(.Extract, .F64, true, cast(u8, lane)), vector, vector, cmp.position)
                pick.dst   = .nameOf(function, v, lane)
                .code.add(pick)
            }
        }

        .code.add(IrInst{op: .Jump, dst: NoValue, a: start + 4, position: cmp.position})
        .blocks.add(IrBlock{resume, cast(u32, .code.count) - resume})

        for lane in Copies
        {
            let here = cast(u32, .blocks.count)
            let begin = cast(u32, .code.count)
            let bit   = .constant(function, .I32, 1_u64 << lane)
            let zero  = .constant(function, .I32, 0)
            let live  = function.compute(ref .code, IrInst{op: .And, type: .I32, a: mask, b: bit, position: cmp.position})
            let keep  = function.compute(ref .code, IrInst{op: .Ne, type: .I32, a: live, b: zero, position: cmp.position})
            .branch(begin, keep, here + 1, here + 3)
            for block in [.inner, .check]
            {
                let before = cast(u32, .code.count)
                let item   = function.blocks[block]
                for at in item.first until item.first + item.count - 1
                {
                    .copy(function, at, lane)
                }

                let test = .nameOf(function, function.terminatorOf(block).dst, lane)
                .branch(before, test, block == .inner ? here + 2 : here + 1, here + 3)
            }
        }
    }

    mtd sharePackedCount(function: *IrFunction, value: u32)
    {
        let original = .nameOf(function, value, 0)
        for lane in 1 until Copies
        {
            let scalar = .nameOf(function, value, lane)
            .code.add(IrInst{op: .Copy, dst: scalar, type: function.values[value], a: original, position: .position})
        }
    }

    // Run the turns together until their limit or the first different answer. In the latter
    // case each turn that said yes resumes with its own values, right after the comparison.
    mtd writeUntilExit(function: *IrFunction, start, done: u32)
    {
        let first = cast(u32, .code.count)
        .copyTurns(function, .inner, NoValue)
        let more = function.terminatorOf(.inner).dst
        .branch(first, .nameOf(function, more, 0), start + 1, done)
        let next = cast(u32, .code.count)
        .copyTurns(function, .check, NoValue)
        let keep = function.terminatorOf(.check).dst
        var all  = .nameOf(function, keep, 0)
        for copy in 1 until Copies
        {
            let test = .nameOf(function, keep, copy)
            all = function.compute(ref .code, IrInst{op: .And, type: .I8, dst: NoValue, a: all, b: test, position: .position})
        }

        .branch(next, all, start, start + 2)
        for copy in Copies
        {
            let here = cast(u32, .blocks.count)
            .branch(cast(u32, .code.count), .nameOf(function, keep, copy), here + 1, here + 3)
            for block in [.inner, .check]
            {
                let before = cast(u32, .code.count)
                let it     = function.blocks[block]
                for at in it.first until it.first + it.count - 1
                {
                    .copy(function, at, copy)
                }

                let test = .nameOf(function, function.terminatorOf(block).dst, copy)
                .branch(before, test, block == .inner ? here + 2 : here + 1, here + 3)
            }
        }
    }

    mtd branch(first, test, yes, no: u32)
    {
        .code.add(IrInst{op: .Branch, dst: test, a: yes, b: no, position: .position})
        .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
    }

    // Writes the instructions of `block` before `end` for each turn, the ones that all share only once.
    mtd copyTurns(function: *IrFunction, block, end: u32)
    {
        let range = function.blocks[block]
        let after = Swag.min(end, range.first + range.count - 1)
        var kept  = NoValue     // What the place of the store holds
        for copy in Copies
        {
            for at in range.first until after
            {
                let inst = ref function.code[at]
                if inst.op == .Nop or
                   (block == .tail and (at == .test or at == .growth or inst.dst == .counter)) or
                   (copy and writesValue(inst) and not .isOwn[inst.dst])
                {
                    continue
                }

                if block == .inner and
                   inst.op == .Load and
                   kept != NoValue and
                   .isStored(function, inst)
                {
                    .code.add(IrInst{op: .Copy, type: inst.type, dst: .nameOf(function, inst.dst, copy), a: kept, b: NoValue, position: inst.position})
                    continue
                }

                // Only the last turn stores.
                if at == .store
                {
                    let name  = .nameOf(function, inst.b, copy)
                    let value = function.addValue(inst.type)
                    .code.add(IrInst{op: .Copy, type: inst.type, dst: value, a: name, b: NoValue, position: inst.position})
                    kept = value
                    if copy != Copies - 1
                    {
                        continue
                    }
                }

                // T(x) = T(x-1) + x. Leave the product to its other uses.
                if at == .triangle and copy != 0
                {
                    let x      = .nameOf(function, function.code[at - 1].a, copy)
                    let prev   = .nameOf(function, inst.dst, copy - 1)
                    let result = .nameOf(function, inst.dst, copy)
                    .code.add(IrInst{op: .Add, type: .I64, dst: result, a: prev, b: x, position: inst.position})
                    continue
                }

                .copy(function, at, copy)
            }
        }
    }

    // Writes the instruction at `at` with the names of a turn.
    mtd copy(function: *IrFunction, at, copy: u32)
    {
        var inst = function.code[at]
        visitReads(function, ref inst)
        {
            deref operand = .nameOf(function, deref operand, copy)
        }

        if writesValue(ref inst)
        {
            inst.dst = .nameOf(function, inst.dst, copy)
        }

        .code.add(inst)
    }

    // Returns the name of `value` in a turn.
    mtd nameOf(function: *IrFunction, value, copy: u32)->u32
    {
        if value >= .shared.count or not .isIn[value]
        {
            return value
        }

        let name = .isOwn[value] ? ref .names[copy * .shared.count + value] : ref .shared[value]
        if deref name == NoValue
        {
            deref name = function.addValue(function.values[value])
        }

        return deref name
    }

    mtd constant(function: *IrFunction, type: IrType, bits: u64)->u32
    {
        return function.compute(ref .code, IrInst{op: .Const, type: type, dst: NoValue, imm: bits, position: .position})
    }
}
