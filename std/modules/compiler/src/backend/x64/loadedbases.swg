#global #[Swag.StrictSafety]
#global internal
#global namespace X64

// Loads the address of an array alone, and leaves the index to the accesses.
//
// ```text
// at = index
// at = at + [table]          base = [table]
// x  = [at]             =>   x    = [base + index * 4]
// ```
//
// An addition can read its second operand from memory, which spares a load, but its result takes the place of the first one.
// An index that is still needed is then copied before, and one that comes from a shift needs this shift. The access does both
// for free. The load stays where it was, so nothing can change what it reads.

private const MaxAccesses = 4_u32      // Accesses that repeat the index of one sum
private const MaxScale    = 3_u64      // The processor multiplies an index by eight at most
private const MaxReach    = 32_u32     // Instructions between an index and the last access

impl Body
{
    mtd loadBases()
        where ends .addresses
    {
        for k in .blocks.count
        {
            let block = .blocks[k]
            for i in block.first until block.end where .insts[i].op == .Add
            {
                let sum = .insts[i]
                if sum.type == .I64 and
                   sum.form == .None and
                   sum.flags == .MemB
                {
                    .splitSum(i, block.first, block.end)
                }
            }
        }
    }
}

private impl Body
{
    // Makes a load of the sum at `at`, when only accesses of its block use it and an instruction goes away.
    mtd splitSum(at, first, end: u32)
        where ends .addresses
    {
        let sum  = .insts[at]
        let info = .values[sum.dst]
        if info.defs != 1 or info.uses == 0 or info.uses > MaxAccesses or sum.dst == sum.a
        {
            return
        }

        let last = .lastAccess(sum.dst, info.uses, at, end)
        if last == NoValue
        {
            return
        }

        var index = sum.a
        var scale = 0_u8
        let shift = .shiftOf(index, first, at)
        if shift != NoValue and (shift < first or .keepsValue(.insts[shift].a, shift, last))
        {
            index = .insts[shift].a
            scale = cast(u8, .insts[shift].imm)
        }
        else if not .keepsValue(index, at, last) or not .isNeededAfter(index, first, at)
        {
            return
        }

        for i in at + 1 to last
        {
            let access = .insts[i]
            if usesAddress(ref access) and .isBare(access.c, sum.dst)
            {
                let address = .indexed(access.c, index, scale)
                .insts[i].c = address
            }

            if usesTwoAddresses(ref access) and .isBare(access.a, sum.dst)
            {
                let address = .indexed(access.a, index, scale)
                .insts[i].a = address
            }
        }

        .insts[at] = Inst{op: .Load, type: .I64, dst: sum.dst, a: NoValue, b: NoValue, c: sum.c, position: sum.position}
        .release(sum.a)
    }

    // Tells whether operand `c` of `inst` is an address.
    func usesAddress(inst: *const Inst)->bool
    {
        switch inst.op
        {
        case .Load, .Store, .MemZero, .MemCopy: return true
        case .MemEqual: return usesTwoAddresses(inst)
        case .Nop, .Vector, .Packed, .Prefetch, .Branch, .Select: return false
        default:        return inst.flags & (.MemA | .MemB) != .Zero
        }
    }

    // Returns the last instruction that reads `value`, when all its `uses` are the bare addresses of accesses
    // between `at` and `end`, or `NoValue`.
    mtd lastAccess(value, uses, at, end: u32)->u32
    {
        var last = NoValue
        var left = uses
        for i in at + 1 until Swag.min(end, at + MaxReach)
        {
            let inst = ref .insts[i]
            if usesAddress(inst)
            {
                if .isBare(inst.c, value)
                {
                    left -= 1
                    last = i
                }

                if usesTwoAddresses(inst) and .isBare(inst.a, value)
                {
                    left -= 1
                    last = i
                }
            }

            if left == 0
            {
                break
            }
        }

        // The operands of a fused comparison are read by the branch or the selection that uses it.
        if left != 0
        {
            return NoValue
        }

        return .insts[last].isFused() ? end - 1 : last
    }

    mtd isBare(index, value: u32)->bool
    {
        let address = ref .addresses[index]
        return address.kind == .Value and address.base == value and address.index == NoValue
    }

    // Returns the shift that gives `value`, when an address can do it at `at`, in the block that starts at `first`, or `NoValue`.
    //
    // The shift is in this block. It is in another one when nothing else reads it: [[Compiler.X64.Body.scaleIndexes]] sees to those
    // that several addresses share.
    mtd shiftOf(value, first, at: u32)->u32
    {
        let info = .values[value]
        if info.defs != 1 or info.lastDef == 0
        {
            return NoValue
        }

        // Only a shift tells that `a` is a value.
        let def  = .insts[info.lastDef - 1]
        let fits = def.dst == value and
                   def.op == .Shl and
                   def.type == .I64 and
                   def.form == .None and
                   def.flags == .ImmB and
                   def.imm <= MaxScale
        if not fits
        {
            return NoValue
        }

        let isInside = info.lastDef > first and info.lastDef <= at
        let isFree   = isInside or info.uses == 1 and .isComputedWith(def.a, info.lastDef - 1)
        return isFree ? info.lastDef - 1 : NoValue
    }

    // Tells whether nothing writes `value` after `since`, up to `last`.
    mtd keepsValue(value, since, last: u32)->bool
    {
        for i in since + 1 to last where .insts[i].dst == value
        {
            return false
        }

        return true
    }

    // Tells whether something reads `value` elsewhere than from `first` to `at`.
    mtd isNeededAfter(value, first, at: u32)->bool
    {
        var before = 0_u32
        for i in first to at
        {
            // The operands of a fused comparison count once, where it stands.
            let inst = ref .insts[i]
            if inst.flags & .Fused and not inst.isFused()
            {
                continue
            }

            var uses: UseList
            .collectUses(inst, ref uses)
            for k in uses.count where uses.items[k] == value
            {
                before += 1
            }
        }

        return .values[value].uses > before
    }

    // Returns the address at `place` with an index.
    mtd indexed(place, index: u32, scale: u8)->u32
    {
        var address = .addresses[place]
        address.index       = index
        address.scale       = scale
        .values[index].uses += 1
        return .addAddress(address)
    }
}
