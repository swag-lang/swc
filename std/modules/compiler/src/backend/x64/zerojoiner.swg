#global internal
#global namespace X64

using Core

// Clears a place of memory at once when several stores of a block write zero next to each other.
//
// A structure is initialized field by field. The stores after the first one move up to it, which they can as long as
// nothing between them reads memory, writes the same bytes, or can stop the program.
struct ZeroJoiner
{
    private
    {
        address: Address     // What the places have in common
        zeros:   Array!{MemoryPart}
        others:  Array!{MemoryPart}     // Bytes that receive something else
    }
}

private struct MemoryPart
{
    first: s64
    end:   s64
    at:    u32
}

private const MinZeros = 16_s64     // The size of a vector
private const MaxZeros = 32_u64     // Stores looked at together

impl ZeroJoiner
{
    mtd run(body: *Body)
        where ends .others
        where ends .zeros
        where ends body.addresses
    {
        for block in body.blocks
        {
            .zeros.clear()
            .others.clear()
            for i in block.first until block.end
            {
                .visit(body, i)
            }

            .join(body)
        }
    }
}

private impl ZeroJoiner
{
    mtd visit(body: *Body, at: u32)
    {
        let inst = ref body.insts[at]
        if inst.op == .Nop and inst.flags == .Zero
        {
            return
        }

        let isZero = inst.op == .MemZero and inst.imm <= MaxInlineBytes or inst.op == .Store and inst.flags == .ImmB and inst.form == .None and inst.imm == 0
        if isZero or inst.op == .Store and inst.form == .None and inst.flags & (.MemA | .MemB) == .Zero
        {
            let address = body.addresses[inst.c]
            let size    = inst.op == .MemZero ? cast(s64, inst.imm) : 1_s64 << sizeLog2(inst.type)
            let part    = MemoryPart{address.disp, address.disp + size, at}
            if not fits32(part.first) or not fits32(part.end)
            {
                .join(body)
                return
            }

            if .zeros.isEmpty() or
               not .isSameBase(address) or
               .touches(part) or
               .zeros.count == MaxZeros
            {
                .join(body)
                .address = address
            }

            if isZero
            {
                .zeros.add(part)
            }
            else if not .zeros.isEmpty()
            {
                .others.add(part)
            }

            return
        }

        // The address must stay the same.
        if .zeros.isEmpty()
        {
            return
        }

        let isPure = traits(inst.op) & .Pure and inst.op != .Load and inst.flags & (.MemA | .MemB) == .Zero
        if not isPure or
           inst.dst != NoValue and
           (inst.dst == .address.index or .address.kind == .Value and inst.dst == .address.base)
        {
            .join(body)
        }
    }

    mtd const isSameBase(address: Address)->bool
    {
        return address.kind == .address.kind and
               address.base == .address.base and
               address.index == .address.index and
               address.scale == .address.scale
    }

    // Tells whether `part` has bytes in common with one of those already met.
    mtd const touches(part: MemoryPart)->bool
    {
        for it in .zeros where it.first < part.end and part.first < it.end
        {
            return true
        }

        for it in .others where it.first < part.end and part.first < it.end
        {
            return true
        }

        return false
    }

    // Replaces the stores met so far that write zero next to each other.
    mtd join(body: *Body)
    {
        if .zeros.count > 1
        {
            .zeros.sort(func(a, b) => a.first <=> b.first)
            var from = 0_u64
            while from < .zeros.count
            {
                var last = from + 1
                while last < .zeros.count and
                      .zeros[last].first == .zeros[last - 1].end and
                      .zeros[last].end - .zeros[from].first <= cast(s64, MaxInlineBytes)
                {
                    last += 1
                }

                .joinRange(body, from, last)
                from = last
            }
        }

        .zeros.clear()
        .others.clear()
    }

    mtd joinRange(body: *Body, from, last: u64)
    {
        let size = .zeros[last - 1].end - .zeros[from].first
        if last == from + 1 or size < MinZeros
        {
            return
        }

        var at = .zeros[from].at
        for i in from + 1 until last
        {
            at = Math.min(at, .zeros[i].at)
        }

        for i in from until last where .zeros[i].at != at
        {
            body.remove(ref body.insts[.zeros[i].at])
        }

        var address = .address
        address.disp = .zeros[from].first
        body.addresses.add(address)
        let inst = ref body.insts[at]
        deref inst = Inst{op: .MemZero, dst: NoValue, a: NoValue, b: NoValue, c: cast(u32, body.addresses.count - 1), position: inst.position, imm: cast(u64, size)}
    }
}
