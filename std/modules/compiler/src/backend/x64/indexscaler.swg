#global #[Swag.StrictSafety]
#global internal
#global namespace X64

// Lets the addresses of a whole function do the shift of an index that they share.
//
// ```text
// at = i << 2                     if a[i] ... { b[i] = ... }
// x  = [a + at]           =>      x = [a + i * 4]
// ...
// [b + at] = y                    [b + i * 4] = y
// ```
//
// The optimizer computes the place of an element once for all the arrays that have the same index. The shift then needs an
// instruction and a register from the first array to the last one, although each address can do it for free. An address takes
// the shift of its own block when it is made. This comes later, when all the readers of a shift are known: it only goes away
// when each of them is an address that can do it.
//
// The number must be computed once, just before the shift in its block. Whatever way leads to an address, the number is then
// the one that the shift had.
private const MaxScale = 3_u64     // The processor multiplies an index by eight at most

impl Body
{
    mtd scaleIndexes()
        where ends .shifts
        where ends .addresses
    {
        if not .findShifts()
        {
            return
        }

        .visitAddresses(isCommit: false)
        .visitAddresses(isCommit: true)
    }

    // Tells whether `value` is a parameter that never changes, or is computed once, in the block of the instruction at `at` and
    // before it. Where the result of this instruction is known, `value` is then still the one that it read.
    mtd isComputedWith(value, at: u32)->bool
    {
        let info = .values[value]
        if info.defs != 1 or info.isParam
        {
            return info.defs == 1
        }

        // The blocks follow each other.
        let next  = countFirst(.blocks.toSlice(), it.first <= at)
        let block = .blocks[next - 1]
        return info.lastDef > block.first and info.lastDef <= at
    }
}

private impl Body
{
    // Finds the shifts that an address could do, and tells whether there is one.
    mtd findShifts()->bool
        where ends .shifts
    {
        var found = false
        for block in .blocks
        {
            for i in block.first until block.end where .insts[i].op == .Shl
            {
                let inst = .insts[i]
                if inst.type != .I64 or
                   inst.form != .None or
                   inst.flags != .ImmB or
                   inst.imm > MaxScale or
                   not .isComputedWith(inst.a, i)
                {
                    continue
                }

                let info = .values[inst.dst]
                if info.defs != 1 or info.uses == 0
                {
                    continue
                }

                if not found
                {
                    found = true
                    .shifts.clear()
                    .shifts.resize(.values.count)
                }

                .shifts[inst.dst] = info.uses + 1
            }
        }

        return found
    }

    // Counts the uses of the shifts in the addresses, or gives the shifts to them.
    mtd visitAddresses(isCommit: bool)
        where ends .addresses
    {
        for i in .insts.count
        {
            let inst = .insts[i]
            if inst.op != .SlotAddress and not usesAddress(ref inst)
            {
                continue
            }

            let place = .visit(inst.c, isCommit)
            .insts[i].c = place
            if usesTwoAddresses(ref inst)
            {
                let other = .visit(inst.a, isCommit)
                .insts[i].a = other
            }
        }
    }

    // Counts the shift of the address at `place`, or returns the address that does it.
    mtd visit(place: u32, isCommit: bool)->u32
        where ends .addresses
    {
        var address = .addresses[place]
        if address.index == NoValue
        {
            return place
        }

        // Without a scale, both parts can change places.
        if not .canTake(ref address)
        {
            if address.kind != .Value or address.scale
            {
                return place
            }

            let base = address.base
            address.base  = address.index
            address.index = base
            if not .canTake(ref address)
            {
                return place
            }
        }

        let shift = address.index
        if not isCommit
        {
            .shifts[shift] -= 1
            return place
        }

        if .shifts[shift] != 1
        {
            return place
        }

        let def = deref .definition(shift)
        address.index       = def.a
        address.scale       += cast(u8, def.imm)
        .values[def.a].uses += 1
        .release(shift)
        return .addAddress(address)
    }

    // Tells whether `address` can do the shift that gives its index.
    mtd canTake(address: *const Address)->bool
    {
        return .shifts[address.index] != 0 and address.scale + .definition(address.index).imm <= MaxScale
    }
}
