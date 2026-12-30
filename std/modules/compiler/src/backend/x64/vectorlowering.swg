#global internal
#global namespace X64

using Core

// Tells what a load becomes.
private struct LoadPlan
{
    type:     IrType     // Type of the lanes it gives
    isSigned: bool
    max:      u64     // The greatest value of a lane, read without a sign
}

// Fits the operations of a vector loop to registers.
//
// The analysis states what each lane holds, and lanes of several sizes meet in one loop. Here the size
// that fills one register for each copy is chosen, a wider value takes two or four registers, and what
// nothing reads is dropped.
//
// Two orders are possible for the lanes of a wide value. In order, its first register holds the first
// lanes. Interleaved, each half of a register was extended apart, which is cheaper and which packing
// undoes. All that touches memory must then have the base size.
struct VectorLowering
{
    private
    {
        source:        maybe [*] const VectorOp     // The operations of the loop
        count:         u32
        reads:         Array!{u32}     // Number of operations that read each one
        reader:        Array!{u32}     // One of them
        plans:         Array!{LoadPlan}
        absorbed:      Array!{bool}         // Extensions that a load does
        moved:         Array!{u32}          // New index of each operation
        fetches:       Array!{u32}          // For the first operations that share a `Fetch`, its new index
        ops:           Array!{VectorOp}     // The new operations
        first:         u32                  // Index of the first one in the body
        base:          u8                   // Size of the lanes that fill one register
        isInterleaved: bool
    }
}

impl VectorLowering
{
    // Rewrites the operations of `body` from index `first`. Returns false when they do not fit.
    //
    // [[X64.VectorLowering.newIndex]] then tells where each of them went, and `base` the size of the
    // lanes that fill one register.
    mtd run(body: *Body, first: u32, base: *u8)->bool
    {
        .source = body.vectorOps.storage() + first
        .count  = cast(u32, body.vectorOps.count) - first
        .first  = first
        .ops.clear()
        .moved.clear()
        .moved.resize(.count)
        for ref index in .moved
        {
            deref index = NoValue
        }

        .fetches.clear()
        .fetches.resize(.count)
        for ref index in .fetches
        {
            deref index = NoValue
        }

        .countReads()
        .chooseBase()
        .planLoads()
        if not .rewrite()
        {
            return false
        }

        body.vectorOps.resize(first)
        body.vectorOps.add(.ops.toSlice())
        deref base = .base
        return true
    }

    // Returns the new index of operation `index`, or `NoValue` when nothing needed it.
    mtd const newIndex(index: u32)->u32
    {
        return index == NoValue ? NoValue : .moved[index - .first]
    }
}

private impl VectorLowering
{
    #[Swag.Inline]
    {
        mtd const old(index: u32)->*const VectorOp => ref (unwrap .source)[index - .first]
        mtd op(index: u32)->*VectorOp => ref .ops[index - .first]
    }

    // Finds what is needed, from the operations that have an effect.
    mtd countReads()
    {
        .reads.clear()
        .reads.resize(.count)
        .reader.clear()
        .reader.resize(.count)
        var i = .count
        while i > 0
        {
            i -= 1
            let op = .old(.first + i)
            if not .reads[i] and op.shape != .Store and op.shape != .Accumulate and op.shape != .Keep
            {
                continue
            }

            // An operation that has an effect counts as read.
            .reads[i] = Math.max(.reads[i], 1)
            for operand in operandsOf(op) where operand != NoValue
            {
                .reads[operand - .first]  += 1
                .reader[operand - .first] = .first + i
            }
        }
    }

    // Returns the extension that alone reads operation `index`, or `NoValue`.
    mtd const onlyExtension(index: u32)->u32
    {
        let k = index - .first
        return .reads[k] == 1 and .old(.reader[k]).shape == .Widen ? .reader[k] : NoValue
    }

    // Returns whether `index` extends, always in the same way, a load that nothing else reads.
    mtd const isLoaded(index: u32)->bool
    {
        var at = index
        while .old(at).shape == .Widen and
              .old(at).isSigned == .old(index).isSigned and
              .reads[.old(at).a - .first] == 1
        {
            at = .old(at).a
        }

        // Only a load keeps the sign.
        let load = .old(at)
        return (load.shape == .Load and load.c == NoValue) or (load.shape == .Twice and (at == index or not .old(index).isSigned))
    }

    // Returns whether the only extension of operation `index` keeps the sign.
    mtd const isExtendedWithSign(index: u32)->bool
    {
        let extension = .onlyExtension(index)
        return extension != NoValue and .old(extension).isSigned
    }

    mtd chooseBase()
    {
        // The narrowest lanes that something computes on.
        .base = 4
        for i in .first until .first + .count where .reads[i - .first] != 0
        {
            let op = .old(i)
            if op.shape.isShared() or op.shape == .Accumulator or (op.shape == .Widen and .isLoaded(i))
            {
                continue
            }

            if (op.shape == .Load and op.c == NoValue) or (op.shape == .Twice and not .isExtendedWithSign(i))
            {
                if .onlyExtension(i) == NoValue
                {
                    .base = Math.min(.base, sizeLog2(op.type))
                }

                continue
            }

            .base = Math.min(.base, sizeLog2(op.type))
            for operand in operandsOf(op) where operand != NoValue
            {
                let from = .old(operand)
                if not from.shape.isShared() and from.shape != .Accumulator
                {
                    .base = Math.min(.base, sizeLog2(from.type))
                }
            }
        }

        if .hasOnlyHalves()
        {
            .base -= 1
        }

        .isInterleaved = true
        for i in .first until .first + .count where .reads[i - .first] != 0
        {
            let op       = .old(i)
            let size     = sizeLog2(op.type)
            let isWide   = (op.shape == .Load or op.shape == .Twice or op.shape == .Store) and sizeLog2(op.from) > .base
            let isMasked = (op.shape == .Load or op.shape == .Store) and op.c != NoValue and size > .base
            if isWide or
               isMasked or
               (op.shape == .Index and size != .base) or
               op.shape == .ToDouble or
               op.shape == .FromDouble
            {
                .isInterleaved = false
            }
        }
    }

    // Returns whether memory only holds elements of half the base size. A register then takes them whole,
    // and packing undoes the order that extending gives.
    mtd hasOnlyHalves()->bool
    {
        var isLoading, isStoring, hasSign: bool
        for i in .first until .first + .count where .reads[i - .first] != 0
        {
            let op = .old(i)
            switch op.shape
            {
            case .Load, .Store:
                if sizeLog2(op.from) + 1 != .base or
                   op.c != NoValue or
                   (op.shape == .Load and op.type != op.from)
                {
                    return false
                }

                isLoading = isLoading or op.shape == .Load
                isStoring = isStoring or op.shape == .Store

            case .Widen:
                hasSign = hasSign or op.isSigned

            case .Twice, .Pick, .Index, .Keep, .MulHigh:
                return false

            default:
                break
            }
        }

        // The sign takes one more operation, as much as a store saves.
        return isLoading and (isStoring or not hasSign)
    }

    // Lets the loads extend what they read, as far as nothing needs the narrow lanes.
    mtd planLoads()
    {
        .plans.clear()
        .plans.resize(.count)
        .absorbed.clear()
        .absorbed.resize(.count)
        for i in .first until .first + .count where .reads[i - .first] != 0
        {
            let op = .old(i)
            if op.shape != .Load and op.shape != .Twice
            {
                continue
            }

            let plan = ref .plans[i - .first]
            plan.type     = op.type
            plan.isSigned = op.isSigned
            plan.max      = op.max
            var at = op.c == NoValue ? .onlyExtension(i) : NoValue
            while at != NoValue
            {
                let wide    = .old(at)
                let isFirst = plan.type == op.type
                if (not isFirst and wide.isSigned != plan.isSigned) or
                   (op.shape == .Twice and wide.isSigned) or
                   (.isInterleaved and sizeLog2(wide.type) > .base)
                {
                    break
                }

                plan.type     = wide.type
                plan.isSigned = wide.isSigned
                plan.max      = wide.max
                .absorbed[at - .first] = true
                at            = .onlyExtension(at)
            }
        }
    }

    mtd add(op: VectorOp)->u32
    {
        .ops.add(op)
        return .first + cast(u32, .ops.count - 1)
    }

    mtd constant(type: IrType, bits: u64)->u32
    {
        let pattern = repeatLane(type, bits)
        for ref op, i in .ops where op.shape == .Constant and op.imm == pattern and op.type == type and op.scalar == NoValue
        {
            return .first + cast(u32, i)
        }

        return .add(VectorOp{shape: .Constant, type: type, imm: pattern, max: zeroExtend(type, bits)})
    }

    mtd rewrite()->bool
    {
        for i in .first until .first + .count where .reads[i - .first] != 0
        {
            var op = deref .old(i)
            if op.a != NoValue
            {
                op.a = .newIndex(op.a)
            }

            if op.b != NoValue and op.shape != .Shift
            {
                op.b = .newIndex(op.b)
            }

            if op.c != NoValue
            {
                op.c = .newIndex(op.c)
            }

            switch op.shape
            {
            case .Widen, .ToDouble:

                // An explicit high half needs the two unpack instructions.
                if op.b != NoValue and not .isInterleaved
                {
                    return false
                }

                .moved[i - .first] = .absorbed[i - .first] ? op.a : .widen(op)
                continue

            case .Narrow, .FromDouble:
                .moved[i - .first] = .narrow(op)
                continue

            case .Store:
                if .isInterleaved and sizeLog2(op.type) > .base
                {
                    .packStore(ref op)
                }

            case .Load, .Twice:
                op.type     = .plans[i - .first].type
                op.isSigned = .plans[i - .first].isSigned
                op.max      = .plans[i - .first].max
                op.level    = sizeLog2(op.type) - .base

            case .Spread:
                op.level = sizeLog2(op.type) - .base

            case .Pick:
                op.level         = sizeLog2(op.type) - .base
                op.isInterleaved = .isInterleaved
                .shareFetch(ref op)

            case .Index:

                // Each step adds the number of iterations, known later. Nothing shares this constant.
                op.b     = .add(VectorOp{shape: .Constant, type: op.type, scalar: 0})
                op.level = sizeLog2(op.type) - .base

            case .Binary:
                let product = vectorCodeOf(.Mul, .I32)
                if op.type == .I32 and
                   op.code.opcode == product.opcode and
                   op.code.map == product.map and
                   .op(op.a).max <= 0x7FFF and
                   .op(op.b).max <= 0x7FFF
                {
                    // The sum of the products of two halves, one of which is zero, takes half the time.
                    op.code = VectorCode{.P66, .Op0F, PairSumWords}
                }

            default:
                break
            }

            if op.shape != .Load and
               op.shape != .Twice and
               op.shape != .Spread and
               op.shape != .Pick and
               op.shape != .Index and
               op.shape != .Accumulator and
               not .setLevel(ref op)
            {
                return false
            }

            .moved[i - .first] = .add(op)
        }

        // An accumulator needs a register for each one that is added to it.
        for ref op in .ops where op.shape == .Accumulate or op.shape == .Keep
        {
            let total = .op(op.a)
            total.level = Math.max(total.level, op.level)
        }

        return true
    }

    // Makes `pick` read the bytes that it shares with others, when there are some.
    mtd shareFetch(pick: *VectorOp)
    {
        let first = pick.scalar
        var least = Swag.U8.Max
        var most  = 0_u8
        var count = 0_u32
        for i in .first until .first + .count where .reads[i - .first] != 0
        {
            let op = .old(i)
            if op.shape == .Pick and op.scalar == first
            {
                least = Math.min(least, op.offset)
                most  = Math.max(most, op.offset)
                count += 1
            }
        }

        pick.scalar = NoValue
        if first == NoValue or count < 2
        {
            pick.offset = 0
            return
        }

        pick.offset -= least
        if .fetches[first - .first] == NoValue
        {
            var fetch = deref pick
            fetch.shape  = .Fetch
            fetch.offset = most - least
            .fetches[first - .first] = .add(fetch)
        }

        pick.a = .fetches[first - .first]
    }

    // Finds how many registers `op` takes, which is the number that its operands take.
    mtd setLevel(op: *VectorOp)->bool
    {
        var level = NoLevel
        for operand in operandsOf(op) where operand != NoValue
        {
            let from = .op(operand)
            if from.shape.isShared() or from.shape == .Accumulator
            {
                continue
            }

            if level != NoLevel and level != from.level
            {
                return false
            }

            level = from.level
        }

        op.level = level != NoLevel ? level : op.shape.isShared() ? 0_u8 : sizeLog2(op.type) - .base
        return op.level <= 3
    }

    // Extends the lanes of `op.a` to twice their size.
    mtd widen(op: VectorOp)->u32
    {
        var wide = op
        let from = deref .op(op.a)
        wide.level         = from.level + 1
        wide.isInterleaved = .isInterleaved
        if not .isInterleaved or op.b != NoValue
        {
            return .add(wide)
        }

        // The high half of each lane comes from another register.
        let bits = 8_u32 << sizeLog2(from.type)
        if from.isMask
        {
            wide.b = op.a
        }
        else if not op.isSigned
        {
            wide.b = .constant(from.type, 0)
        }
        else if from.type == .I8
        {
            wide.b = .add(VectorOp{shape: .Binary, type: from.type, level: from.level, code: vectorCodeOf(.LtS, from.type), a: .constant(from.type, 0), b: op.a})
        }
        else
        {
            let code = VectorCode{.P66, .Op0F, 0x70 + cast(u16, sizeLog2(from.type))}
            wide.b = .add(VectorOp{shape: .Shift, type: from.type, level: from.level, code: code, a: op.a, b: 4, imm: bits - 1})
        }

        return .add(wide)
    }

    // Keeps the low half of the lanes of `op.a`.
    mtd narrow(op: VectorOp)->u32
    {
        var thin = op
        let from = deref .op(op.a)
        thin.level         = from.level - 1
        thin.isInterleaved = .isInterleaved
        thin.isSigned      = from.isMask
        if from.type != .I64 and op.shape != .FromDouble and not from.isMask
        {
            // Packing saturates: only what fits may reach it.
            thin.a = .cut(op.a, op.type)
        }

        return .add(thin)
    }

    // Clears what is above `type` in the lanes of operation `index`.
    mtd cut(index: u32, type: IrType)->u32
    {
        let from = deref .op(index)
        let most = zeroExtend(type, Swag.U64.Max)
        if from.max <= most
        {
            return index
        }

        let mask = .constant(from.type, most)
        return .add(VectorOp{shape: .Binary, type: from.type, level: from.level, code: vectorCodeOf(.And, from.type), a: index, b: mask, max: most})
    }

    // Brings the lanes that `op` stores to the base size, or to the size in memory when it is larger.
    mtd packStore(op: *VectorOp)
    {
        var value = op.a
        if op.type != .I64
        {
            value = .cut(value, op.from)
        }

        while sizeLog2(.op(value).type) > .base
        {
            let type = integerOf(sizeLog2(.op(value).type) - 1)
            value = .narrow(VectorOp{shape: .Narrow, type: type, a: value, max: Math.min(.op(value).max, zeroExtend(type, Swag.U64.Max))})
        }

        op.a    = value
        op.type = .op(value).type
        op.b    = NoValue
        if op.type != op.from and .op(value).max > zeroExtend(op.from, Swag.U64.Max)
        {
            op.b = .constant(op.type, zeroExtend(op.from, Swag.U64.Max))
        }
    }
}
