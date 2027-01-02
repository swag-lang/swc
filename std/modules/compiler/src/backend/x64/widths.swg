#global #[Swag.StrictSafety]
#global internal
#global namespace X64

using Core

// Tells how many low bits of each value can be set, as an unsigned integer, for a division by a constant to be shorter.
//
// The remainder of a division by a billion has 30 bits, and `rest << 32 | digit` has 62 of them at each turn of a loop: the
// product that divides it needs no shift before.
struct ValueWidths
{
    private
    {
        bits:  Array!{u8}      // For each value, or empty when nothing needs them
        seen:  Array!{u32}     // Definitions of each value
        at:    Array!{u32}     // Position of the last one
        order: Array!{u32}     // Instructions that write an integer
    }
}

impl ValueWidths
{
    // Finds the widths for `body`, whose instructions are final.
    mtd run(body: *const Body)
        where ends .at
        where ends .bits
        where ends .order
        where ends .seen
    {
        .bits.clear()
        var isNeeded = false
        for ref inst in body.insts
        {
            isNeeded = isNeeded or (inst.op == .DivU or inst.op == .RemU) and inst.type == .I64 and inst.flags & .ImmB
        }

        if not isNeeded
        {
            return
        }

        // A value starts without any bit, and gets those that its definitions can give, again until none is new.
        // One that still grows after a few times takes all the bits at once.
        const MaxSteps  = 4
        const MaxRounds = 24
        reset(ref .bits, body.values.count, 0)
        reset(ref .seen, body.values.count, 0)
        reset(ref .at, body.values.count, NoValue)
        .order.clear()
        for ref inst, i in body.insts where inst.dst != NoValue
        {
            .seen[inst.dst] += 1
            .at[inst.dst]   = cast(u32, i)
            .order.add(cast(u32, i))
        }

        for ref info, i in body.values
        {
            // A parameter has a definition more. Those that work on vectors are not in the list either.
            if info.defs != .seen[i]
            {
                .bits[i] = 64
            }
        }

        for round in MaxRounds
        {
            var isChanged = false
            for at in .order
            {
                let inst = ref body.insts[at]
                let old  = .bits[inst.dst]
                let new  = cast(u8, .widthOf(body, inst))
                if new > old
                {
                    .bits[inst.dst] = round >= MaxSteps ? 64 : new
                    isChanged       = true
                }
            }

            if not isChanged
            {
                return
            }
        }

        .bits.clear()
    }

    // Returns the width of `value`, at most `limit`.
    mtd const widthAtMost(value, limit: u32)->u32 => value < .bits.count ? Math.min(limit, cast(u32, .bits[value])) : limit

    // Returns the destination of a branch whose unsigned comparison is settled by a known width, or NoValue.
    // The comparison must not contain a folded load: even an unnecessary comparison must not erase a read.
    mtd const knownBranch(body: *const Body, branch: *const Inst)->u32
    {
        if .bits.isEmpty() or branch.op != .Branch or branch.form != .None or not (branch.flags & .Fused) or branch.a == branch.b
        {
            return NoValue
        }

        let test = ref body.insts[branch.c]
        if test.op != .LtU and test.op != .LeU or test.form != .None or
           test.flags & ~(InstFlags.ImmB | .Swapped | .Fused) or not (test.flags & .ImmB) or
           test.a == NoValue or not isInteger(test.type)
        {
            return NoValue
        }

        let full = 8_u32 << sizeLog2(test.type)
        let bits = .widthAtMost(test.a, full)
        if bits >= full
        {
            return NoValue
        }

        let bound   = zeroExtend(test.type, test.imm)
        let swapped = test.flags & .Swapped != .Zero
        if bound >> bits == 0
        {
            // At the maximum representable value, only `value <= bound` and `bound < value` are settled.
            if (bound + 1) >> bits != 1 or swapped != (test.op == .LtU)
            {
                return NoValue
            }
        }

        let holds = (not swapped) != ((branch.flags & .Invert) != .Zero)
        return holds ? branch.a : branch.b
    }

    // Returns how many bits the result of `inst` can have.
    private mtd widthOf(body: *const Body, inst: *const Inst)->u32
    {
        let full = 8_u32 << sizeLog2(inst.type)
        if isFloat(inst.type) or isVector(inst.type)
        {
            return 64
        }

        if traits(inst.op) & .Compare
        {
            return 1
        }

        if inst.op == .Const
        {
            return bitCount(zeroExtend(inst.type, inst.imm))
        }

        if inst.op == .Load
        {
            return full
        }

        if inst.form != .None or inst.flags & ~(InstFlags.ImmB | .NonZero) or not hasKnownWidth(inst.op)
        {
            return 64
        }

        let isImm = inst.flags & .ImmB
        let left  = inst.a == NoValue ? full : Math.min(Math.min(full, 8_u32 << sizeLog2(body.values[inst.a].type)), cast(u32, .bits[inst.a]))
        let right = isImm ? bitCount(zeroExtend(inst.type, inst.imm)) : inst.b == NoValue ? full : Math.min(full, cast(u32, .bits[inst.b]))
        switch inst.op
        {
        case .Copy, .ExtendU, .Truncate: return left
        case .And:      return Math.min(left, right)
        case .Or, .Xor: return Math.max(left, right)
        case .Add:      return Math.min(full, Math.max(left, right) + 1)
        case .Mul:      return Math.min(full, left + right)
        case .DivU:     return left
        case .Sub:      return .remainderWidth(body, inst)
        case .RemU:     return isImm and inst.imm ? Math.min(left, bitCount(zeroExtend(inst.type, inst.imm) - 1)) : left
        case .Shl:      return isImm and inst.imm < full ? Math.min(full, left + cast(u32, inst.imm)) : full
        case .ShrU:     return isImm and inst.imm < full ? left - Math.min(left, cast(u32, inst.imm)) : left
        default:        return 64
        }
    }
}

impl Body
{
    // Returns a destination when the widths already computed for divisions settle this branch.
    mtd const knownWidthBranch(branch: *const Inst)->u32 => .widths.knownBranch(me, branch)
}

private impl ValueWidths
{
    // Returns the width of `inst`, when it takes from `a` the product of a constant and of the quotient of `a` by the
    // same one.
    mtd remainderWidth(body: *const Body, inst: *const Inst)->u32
    {
        let product = .definitionOf(body, inst.b)
        if not product or
           product.op != .Mul or
           product.form != .None or
           product.flags != .ImmB or
           product.type != inst.type
        {
            return 64
        }

        let quotient = .definitionOf(body, product.a)
        let isWhole  = quotient and
                       quotient.op == .DivU and
                       quotient.form == .None and
                       (quotient.flags & ~InstFlags.NonZero) == .ImmB and
                       quotient.type == inst.type and
                       quotient.a == inst.a and
                       quotient.imm == product.imm and
                       .definitionOf(body, inst.a)
        return isWhole and product.imm ? bitCount(zeroExtend(inst.type, product.imm) - 1) : 64
    }

    // Returns the only instruction that writes `value`.
    mtd definitionOf(body: *const Body, value: u32)->maybe *const Inst
    {
        return value != NoValue and .seen[value] == 1 and body.values[value].defs == 1 ? ref body.insts[.at[value]] : null
    }
}

// Tells whether the width of the operands of `op`, which are then values, gives the width of its result.
private func hasKnownWidth(op: IrOp)->bool
{
    switch op
    {
    case .Copy, .ExtendU, .Truncate, .And, .Or, .Xor, .Add, .Sub, .Mul, .DivU, .RemU, .Shl, .ShrU: return true
    default: return false
    }
}
