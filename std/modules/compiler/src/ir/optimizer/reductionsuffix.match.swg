#global #[Swag.StrictSafety]
#global internal

using Core

impl ReductionSuffix
{
    // Round up the recomputed prefix to a whole vector. Even stores into
    // other globals must name valid bytes and have an independent bound.
    mtd prefix(f: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, t: u32, limit: u64)->u64
    {
        let block = f.blocks[t]
        var count = 0_u64
        for at in block.first until block.first + block.count - 1
        {
            let inst = ref f.code[at]
            if inst.op != .Store
            {
                if not isTotalInteger(inst) and not isIntegerLess(inst.op)
                {
                    return 0
                }

                continue
            }

            let address = defs.instructionOf(f, inst.a)
            if inst.type != .I32 or inst.imm != 0 or not address or address.op != .Add
            {
                return 0
            }

            let base  = defs.instructionOf(f, address.a)
            let shift = defs.instructionOf(f, address.b)
            if not base or not shift or shift.op != .Shl or defs.numberOf(f, shift.b, 0) != 2
            {
                return 0
            }

            let offset = defs.instructionOf(f, shift.a)
            let mask   = offset and offset.op == .ExtendU ? defs.instructionOf(f, offset.a) : offset
            if not mask or mask.op != .And
            {
                return 0
            }

            let largest = defs.numberOf(f, mask.b, NoValue)
            if largest >= limit / 16 or KeptCode.objectAt(places, base, (largest + 1) * 4 + 1) == NoValue
            {
                return 0
            }

            count = Math.max(count, (largest + 32) & ~31_u64)
        }

        return count
    }

    mtd matches(f: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, h: u32, counter: RowCounter)->bool
        where ends .locals
        where ends .parts
    {
        let seed = f.blocks[h]
        for at in seed.first until seed.first + seed.count - 1
        {
            let item = ref f.code[at]
            if item.op == .Load
            {
                let base = defs.instructionOf(f, item.a)
                if item.type != .I32 or item.imm > 1 << 20 or not base or
                   KeptCode.objectAt(places, base, item.imm + 5) == NoValue
                {
                    return false
                }
            }
            else if not isTotalInteger(item)
            {
                return false
            }
        }

        .parts.clear()
        reset(ref .locals, f.values.count, false)
        let body = f.blocks[h + 1]
        for at in body.first until body.first + body.count - 1
        {
            let inst = ref f.code[at]
            if inst.op == .Load
            {
                if inst.type != .I32 or sweepPlace(f, defs, places, h + 1, counter, inst) == NoValue
                {
                    return false
                }
            }
            else if not isTotalInteger(inst) and not isIntegerLess(inst.op) and inst.op != .Select
            {
                return false
            }

            .locals[inst.dst] = true
            if at < counter.step and defs.isVariable[inst.dst] and not .addPart(f, defs, h, at)
            {
                return false
            }
        }

        if .parts.count == 0
        {
            return false
        }

        for block, index in f.blocks
        {
            for at in block.first until block.first + block.count
            {
                visitReads(f, ref f.code[at])
                {
                    let v = deref operand
                    if index == h + 1
                    {
                        if not .locals[v] and (defs.isVariable[v] or defs.block[v] >= h)
                        {
                            return false
                        }

                        for part in .parts where v == part.value and at != part.test and at != part.update
                        {
                            return false
                        }
                    }
                    else if .locals[v]
                    {
                        var keeps = false
                        for part in .parts
                        {
                            keeps = keeps or v == part.value or (part.add and v == f.code[part.test].dst)
                        }

                        if not keeps
                        {
                            return false
                        }
                    }
                }
            }
        }

        return true
    }

    private mtd addPart(f: *IrFunction, defs: *const Definitions, h, at: u32)->bool
    {
        let inst  = f.code[at]
        let value = inst.dst
        if inst.type != .I32 or defs.writes[value] != 2
        {
            return false
        }

        var initialized = false
        let seed = f.blocks[h]
        for i in seed.first until seed.first + seed.count - 1
        {
            let init = f.code[i]
            if init.op == .Copy and init.dst == value
            {
                initialized = true
            }
        }

        if not initialized
        {
            return false
        }

        let input = inst.op == .Copy ? inst.a : cast(u32, inst.imm)
        let test  = defs.instructionOf(f, input)
        if not test or defs.block[input] != h + 1 or defs.at[input] >= at
        {
            return false
        }

        if inst.op == .Copy and test.op == .Add and (test.a == value) != (test.b == value)
        {
            .parts.add({value: value, test: defs.at[input], update: at, add: true})
            return true
        }

        if inst.op != .Select or not isIntegerLess(test.op) or
           not ((test.a == inst.a and test.b == inst.b) or (test.a == inst.b and test.b == inst.a)) or
           (inst.a == value) == (inst.b == value)
        {
            return false
        }

        .parts.add({value: value, test: defs.at[input], update: at, maximum: test.a == inst.b, order: test.op})
        return true
    }
}
