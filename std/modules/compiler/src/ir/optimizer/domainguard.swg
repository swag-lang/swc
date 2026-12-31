#global #[Swag.StrictSafety]
#global internal

using Core

// Several square roots of sums of squares can run together when their inputs
// are finite. A difference of finite numbers can overflow to infinity, but it
// cannot be NaN. Squaring it and adding other squares still gives a value >= 0.
//
// Keep the original chain of tests and stores on the other path. In particular
// an infinite input need not cause a trap, and a later NaN can follow writes.
struct DomainGuard
{
    private
    {
        facts:   Array!{DomainFact}
        inputs:  Array!{u64}     // Original words on which each fact depends
        needed:  u64
        code:    Array!{IrInst}
        base:    IrInst
        bytes:   u64
        changed: u64
    }
}

private enum DomainFact: u8
{
    Unknown
    Zero
    FalseValue
    Finite
    Ordered
    Sum
    Pass
    Fail
}

impl DomainGuard
{
    mtd run(f: *IrFunction, places: [..] const KeptPlace)->bool
        where ends .code
        where ends f.code
        where ends f.blocks
        where ends .inputs
        where ends .facts
        where ends f.values
    {
        // Only duplicate a bounded straight line ending in a return, with
        // all exceptional edges going to the same domain trap.
        if f.blocks.count < 6 or f.blocks.count > 18 or f.code.count > 768 or not places.count
        {
            return false
        }

        let stop = cast(u32, f.blocks.count - 1)
        let trap = f.terminatorOf(stop)
        if f.blocks[stop].count != 1 or
           trap.op != .Trap or
           trap.imm != cast(u8, IrTrap.Domain) or
           f.terminatorOf(stop - 1).op != .Return
        {
            return false
        }

        reset(ref .facts, f.values.count, DomainFact.Unknown)
        reset(ref .inputs, f.values.count, 0_u64)
        .needed  = 0
        .bytes   = 0
        .changed = 0
        .code.clear()
        for b in stop
        {
            let block = f.blocks[b]
            for at in block.first until block.first + block.count - 1
            {
                let inst = ref f.code[at]
                if not .read(inst, places)
                {
                    return false
                }

                .code.add(deref inst)
            }

            let term = f.terminatorOf(b)
            if b + 1 == stop
            {
                .code.add(deref term)
            }
            else if term.op != .Branch or term.a != stop or term.b != b + 1 or .facts[term.dst] != .Fail
            {
                return false
            }
        }

        if .needed == 0
        {
            return false
        }

        // Keep the entry and the straight line together. The original
        // chain, including the shared failure block, follows them.
        const Fast = 1_u32
        const Slow = 2_u32
        let count = cast(u32, f.blocks.count)
        f.blocks.resize(count + Slow)
        for i in count
        {
            let from = count - i - 1
            f.blocks[from + Slow] = f.blocks[from]
            if from + 1 < stop
            {
                let branch = f.terminatorOf(from + Slow)
                branch.a += Slow
                branch.b += Slow
            }
        }

        f.blocks[Fast] = IrBlock{cast(u32, f.code.count), cast(u32, .code.count)}
        f.code.add(.code.toSlice())
        .enter(f, Fast, Slow)
        return true
    }
}

private impl DomainGuard
{
    mtd read(inst: *const IrInst, places: [..] const KeptPlace)->bool
    {
        var fact  = DomainFact.Unknown
        var words = 0_u64
        switch inst.op
        {
        case .GlobalAddress:
            if .bytes or inst.a == WholeData or inst.detail != 0
            {
                return false
            }

            let obj = KeptCode.findPlace(places, inst.imm)
            if obj == NoValue or places[obj].offset != inst.imm
            {
                return false
            }

            .bytes = places[obj].size / 8 * 8
            if .bytes < 32 or .bytes > 512
            {
                return false
            }

            .base = deref inst

        case .Load, .Store:
            if not .bytes or
               inst.a != .base.dst or
               inst.type != .F64 or
               inst.imm % 8 != 0 or
               inst.imm > .bytes - 8
            {
                return false
            }

            // Only untouched, aligned words are covered by the entry test.
            let bit = 1_u64 << (inst.imm / 8)
            if inst.op == .Store
            {
                .changed |= bit
                return true
            }

            if not (.changed & bit)
            {
                fact  = .Finite
                words = bit
            }

        case .Const:
            if inst.imm == 0
            {
                if inst.type == .F64
                {
                    fact = .Zero
                }

                if inst.type == .I8
                {
                    fact = .FalseValue
                }
            }

        case .SubF:
            if inst.type == .F64 and .facts[inst.a] == .Finite and .facts[inst.b] == .Finite
            {
                fact  = .Ordered
                words = .inputs[inst.a] | .inputs[inst.b]
            }

        case .MulF, .MulAddF:
            if inst.type == .F64 and
               inst.a == inst.b and
               (.facts[inst.a] == .Finite or .facts[inst.a] == .Ordered) and
               (inst.op == .MulF or (inst.detail == 0 and .facts[inst.imm] == .Sum))
            {
                fact  = .Sum
                words = .inputs[inst.a] | .inputs[inst.b]
                if inst.op == .MulAddF
                {
                    words |= .inputs[inst.imm]
                }
            }

        case .AddF:
            if inst.type == .F64 and .facts[inst.a] == .Sum and .facts[inst.b] == .Sum
            {
                fact  = .Sum
                words = .inputs[inst.a] | .inputs[inst.b]
            }

        case .LeF:
            if inst.type == .F64 and .facts[inst.a] == .Zero and .facts[inst.b] == .Sum
            {
                fact    = .Pass
                .needed |= .inputs[inst.b]
            }

        case .Eq:
            if inst.type == .I8 and .facts[inst.a] == .Pass and .facts[inst.b] == .FalseValue
            {
                fact = .Fail
            }

        case .DivF, .NegF, .SqrtF:
            fact = .Unknown

        default:
            return false
        }

        if .bytes and inst.dst == .base.dst and inst.op != .GlobalAddress
        {
            return false
        }

        .facts[inst.dst]  = fact
        .inputs[inst.dst] = words
        return true
    }

    mtd wide(f: *IrFunction, op: IrVector, a, b: u32)->u32
    {
        return f.compute(ref .code, packedInst(packedDetail(op, .I64, true), a, b, .base.position))
    }

    // Test the exponent bits as integers, including for signaling NaNs.
    // Overlap the last vector as necessary without crossing the end.
    mtd enter(f: *IrFunction, fast, slow: u32)
    {
        .code.clear()
        .base.dst = f.addValue(.I64)
        .code.add(.base)
        let pos      = .base.position
        let exponent = f.addValue(.I64)
        .code.add(IrInst{.Const, .I64, exponent, NoValue, NoValue, pos, imm: 0x7FF0000000000000_u64})
        let bits = .wide(f, .Splat, exponent, exponent)
        var bad  = NoValue

        // Start each vector at the first uncovered input. Unrelated
        // fields between groups need no separate test.
        var left = .needed
        while left
        {
            let first = Math.min(cast(u64, Math.trailingZeros(left)), .bytes / 8 - 4)
            left &= ~(15_u64 << first)
            let at   = first * 8
            let data = f.addValue(.V256)
            .code.add(IrInst{.Load, .V256, data, .base.dst, NoValue, pos, imm: at})
            let exp  = .wide(f, .And, data, bits)
            let risk = .wide(f, .Eq, exp, bits)
            bad = bad == NoValue ? risk : .wide(f, .Or, bad, risk)
        }

        let mask = .wide(f, .SignMask, bad, bad)
        let zero = f.addValue(.I32)
        let pass = f.addValue(.I8)
        .code.add(IrInst{.Const, .I32, zero, NoValue, NoValue, pos})
        .code.add(IrInst{.Eq, .I32, pass, mask, zero, pos})
        .code.add(IrInst{.Branch, .Void, pass, fast, slow, pos})
        f.blocks[0] = IrBlock{cast(u32, f.code.count), cast(u32, .code.count)}
        f.code.add(.code.toSlice())
    }
}
