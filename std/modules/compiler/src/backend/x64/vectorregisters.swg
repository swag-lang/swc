#global internal
#global namespace X64

using Core

// Tells what stays in memory through a vector loop, when there are not enough registers.
private enum PoolLevel: u8
{
    None
    Constants
    Invariants     // The constants, and what is computed before the loop
}

// Gives registers to the operations of a vector loop.
//
// When there are not enough of them, what the loop only reads stays in memory.
private impl Vectorizer
{
    // Leaves in memory what `level` tells and an instruction can read there, to free registers.
    mtd poolConstants(level: PoolLevel)
    {
        let ops   = .body().vectorOps.storage()
        let count = cast(u32, .body().vectorOps.count)
        for i in .firstOp until count
        {
            let op = ref ops[i]
            op.isPooled = op.shape == .Constant and level != .None and op.scalar == NoValue or op.shape == .Broadcast and level == .Invariants
        }

        for i in .firstOp until count where level != .None
        {
            // Only one operand can be in memory.
            let op = ref ops[i]
            if op.shape == .Binary and
               ops[op.a].isPooled and
               not ops[op.b].isPooled and
               isCommutative(op.code, op.type)
            {
                exchange(ref op.a, ref op.b)
            }

            var pooled = NoValue
            switch op.shape
            {
            case .Binary, .Compare:
                pooled = op.b

            case .Blend:
                pooled = op.a

            case .Store:
                pooled = op.from != op.type ? op.b : NoValue

            case .Widen, .ToDouble:
                pooled = op.isInterleaved ? op.b : NoValue

            case .MulAdd:
                for operand in [op.c, op.b, op.a] where pooled == NoValue and ops[operand].isPooled
                {
                    pooled = operand
                }

            default:
                break
            }

            var isMet: bool
            for operand in operandsOf(op) where operand != NoValue
            {
                if operand != pooled or isMet
                {
                    ops[operand].isPooled = false
                }

                isMet = isMet or operand == pooled
            }
        }
    }

    // Gives a register to each of the results of each operation, with as little as possible in memory. Returns false when
    // there are not enough.
    mtd assign(copies: u32, clobbers: *u32)->bool
    {
        .homes = 0
        for level in [PoolLevel.None, .Constants, .Invariants]
        {
            .poolConstants(level)
            if .assignPooled(copies, clobbers)
            {
                if level == .Invariants
                {
                    .bringBack(copies, clobbers)
                }

                return true
            }
        }

        return false
    }

    // Gives back registers to the values computed before the loop, as long as there are some left.
    mtd bringBack(copies: u32, clobbers: *u32)
    {
        let ops = .body().vectorOps.storage()
        for i in .firstOp until cast(u32, .body().vectorOps.count) where ops[i].shape == .Broadcast and ops[i].isPooled
        {
            ops[i].isPooled = false
            if not .assignPooled(copies, clobbers)
            {
                ops[i].isPooled = true
                ops[i].imm      = .homes
                .homes          += 1
            }
        }

        discard .assignPooled(copies, clobbers)
    }

    // Gives registers to what `poolConstants` left out of memory.
    mtd assignPooled(copies: u32, clobbers: *u32)->bool
    {
        let ops   = .body().vectorOps.storage()
        let count = cast(u32, .body().vectorOps.count)
        for i in .firstOp until count
        {
            ops[i].last = i
            if ops[i].registers(copies) > MaxVectors
            {
                return false
            }

            for operand in operandsOf(ref ops[i]) where operand != NoValue
            {
                ops[operand].last = i
            }
        }

        // What lives through the loop comes first.
        var free = 0xFFFF_u32
        var used = 0_u32
        for i in .firstOp until count
        {
            let op = ref ops[i]
            if not op.shape.isShared() and op.shape != .Accumulator and op.shape != .Index
            {
                continue
            }

            // Merging the partial results takes two registers.
            op.last = NoValue
            for c in Math.max(op.registers(copies), op.shape == .Accumulator ? 2_u32 : 0)
            {
                if not .take(op, c, ref free, ref used)
                {
                    return false
                }
            }
        }

        // The end of a search takes other ones, and the loop uses them too.
        if .searches.count
        {
            var spare = free
            for ref reg in .spares
            {
                if not spare
                {
                    return false
                }

                deref reg = FirstXmm + cast(u8, Math.trailingZeros(spare))
                spare     &= spare - 1
                used      |= 1_u32 << (deref reg - FirstXmm)
            }
        }

        for i in .firstOp until count
        {
            let op = ref ops[i]
            if op.shape == .Store and (op.from != op.type or op.imm)
            {
                // Packing takes two registers, only here.
                for c in 2
                {
                    if not .take(op, c, ref free, ref used)
                    {
                        return false
                    }
                }

                for c in 2
                {
                    free |= 1_u32 << (op.regs[c] - FirstXmm)
                }
            }

            if op.shape == .Store and op.c != NoValue
            {
                op.temp = NoReg
                // Two masked writes can test their union without changing either mask.
                if op.from == op.type and not op.imm and op.registers(copies) == 2 and free
                {
                    let bit = cast(u8, Math.trailingZeros(free))
                    op.temp = FirstXmm + bit
                    used   |= 1_u32 << bit
                }
            }

            let needsTemp = op.shape == .MulHigh or op.shape == .FromDouble
            if needsTemp
            {
                if not .take(op, 0, ref free, ref used)
                {
                    return false
                }

                op.temp = op.regs[0]
            }

            let registers = op.registers(copies)
            switch op.shape
            {
            case .Constant, .ByteTable, .Broadcast, .Accumulator, .Index:
                break

            case .Store, .Accumulate, .Keep:
                for k in MaxVectors
                {
                    .release(op, i, k, copies, ref free)
                }

            case .Widen, .ToDouble:

                // The part written first may not replace what the other one reads.
                let first = op.isInterleaved ? 0_u32 : 1
                for k in registers / 2
                {
                    if not .take(op, k * 2 + first, ref free, ref used)
                    {
                        return false
                    }

                    .release(op, i, k, copies, ref free)
                    if not .take(op, k * 2 + 1 - first, ref free, ref used)
                    {
                        return false
                    }
                }

            case .Narrow, .FromDouble:
                for k in registers
                {
                    .release(op, i, k * 2, copies, ref free)
                    .release(op, i, k * 2 + 1, copies, ref free)
                    if not .take(op, k, ref free, ref used)
                    {
                        return false
                    }
                }

            default:
                for k in registers
                {
                    .release(op, i, k, copies, ref free)

                    // A fused operation writes one of its operands: prefer one that nothing needs.
                    var isTaken: bool
                    if op.shape == .MulAdd
                    {
                        for operand in [op.c, op.a, op.b] where not isTaken and ops[operand].last == i
                        {
                            isTaken    = true
                            op.regs[k] = ops[operand].regs[k]
                            free       &= ~(1_u32 << (op.regs[k] - FirstXmm))
                        }
                    }

                    if not isTaken and not .take(op, k, ref free, ref used)
                    {
                        return false
                    }

                    // A result that nothing reads.
                    if op.last == i
                    {
                        free |= 1_u32 << (op.regs[k] - FirstXmm)
                    }
                }
            }

            if needsTemp
            {
                free |= 1_u32 << (op.temp - FirstXmm)
            }
        }

        deref clobbers = used << FirstXmm
        return true
    }

    // Gives back part `k` of the operands that operation `op`, at `index`, is the last one to read.
    mtd release(op: *const VectorOp, index, k, copies: u32, free: *u32)
    {
        for operand in operandsOf(op) where operand != NoValue
        {
            let from = ref .body().vectorOps[operand]
            if from.last == index and k < from.registers(copies)
            {
                deref free |= 1_u32 << (from.regs[k] - FirstXmm)
            }
        }
    }

    mtd take(op: *VectorOp, copy: u32, free, used: *u32)->bool
    {
        if not deref free
        {
            return false
        }

        let index = Math.trailingZeros(deref free)
        deref free    &= deref free - 1
        deref used    |= 1_u32 << cast(u32, index)
        op.regs[copy] = FirstXmm + cast(u8, index)
        return true
    }
}
