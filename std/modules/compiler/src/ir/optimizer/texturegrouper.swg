#global internal

using Core

// Puts the reads of textures that do not need one another side by side, for a device.
//
// ```text
// a = sample(t, p)          a = sample(t, p)
// x = a * k                 b = sample(t, q)
// b = sample(t, q)          x = a * k
// y = x + b                 y = x + b
// ```
//
// A read takes hundreds of cycles, during which the device computes what does not wait for it, and starts the next
// reads. Written one after the other with their computations, each one is waited for before the next one starts. The
// driver groups them too, but gives up when that would cost it registers.
struct TextureGrouper
{
    private
    {
        writes: Array!{u32}      // Number of instructions that write each value
        waits:  Array!{u32}      // Last group that each value waits for
        needed: Array!{u32}      // Last group whose reads need each value
        roles:  Array!{Role}     // Of each instruction of the block
        code:   Array!{IrInst}
        group:  u32
    }
}

private enum Role: u8
{
    Stays
    Needed     // The reads of the group need it
    Read       // One of the reads of the group
    Placed     // Already in the new code
}

private const MaxReads = 4_u32     // In one group, whose results are all kept at once. More cost a large shader registers that it lacks

impl TextureGrouper
{
    // Changes the order of the code of `function`, and tells whether something moved.
    mtd run(function: *IrFunction)->bool
    {
        reset(ref .writes, function.values.count, 0)
        for i in function.paramCount
        {
            .writes[i] = 1
        }

        for ref inst in function.code where traitsOf(inst.op) & .Writes and inst.dst != NoValue
        {
            .writes[inst.dst] += 1
        }

        reset(ref .waits, function.values.count, 0)
        reset(ref .needed, function.values.count, 0)
        .group = 0
        var changed = false
        for block in function.blocks
        {
            // What has an effect separates what can move.
            var first = block.first
            for at in block.first until block.first + block.count
            {
                if traitsOf(function.code[at].op) & .Effect
                {
                    changed = .groupRange(function, first, at) or changed
                    first   = at + 1
                }
            }
        }

        return changed
    }
}

private impl TextureGrouper
{
    mtd const isRead(inst: *const IrInst)->bool
    {
        if inst.op != .Compute
        {
            return false
        }

        let call = deref cast(*const IrDeviceCall, ref inst.detail)
        return readsTexels(call)
    }

    // Groups the reads from `first` until `last`, where nothing has an effect.
    mtd groupRange(function: *IrFunction, first, last: u32)->bool
    {
        var count = 0
        for at in first until last where .isRead(ref function.code[at])
        {
            count += 1
        }

        if count < 2
        {
            return false
        }

        reset(ref .roles, last - first, Role.Stays)
        .code.clear()
        var changed = false
        for i in last - first
        {
            if .roles[i] == .Placed
            {
                continue
            }

            let inst = ref function.code[first + i]
            if not .isRead(inst)
            {
                .code.add(deref inst)
                continue
            }

            changed = .place(function, first, i, last - first) or changed
        }

        Swag.assert(.code.count == last - first)
        for i in last - first
        {
            function.code[first + i] = .code[i]
        }

        return changed
    }

    // Writes the read `head` with those after it that do not wait for one of them, and what these need.
    mtd place(function: *IrFunction, first, head, count: u32)->bool
    {
        .group += 1
        var reads = 1_u32
        .roles[head] = .Read
        .waits[function.code[first + head].dst] = .group
        for i in head + 1 until count where .roles[i] != .Placed
        {
            // A value that is written several times stays where it is.
            let inst   = ref function.code[first + i]
            var isLate = inst.dst != NoValue and .writes[inst.dst] != 1
            visitReads(function, inst, #code(operand)
            {
                isLate = isLate or .waits[deref operand] == .group
            })

            if not isLate and .isRead(inst) and reads < MaxReads
            {
                .roles[i] = .Read
                reads     += 1
                isLate    = true
            }

            if isLate and inst.dst != NoValue
            {
                .waits[inst.dst] = .group
            }
        }

        // What they need, from the last one to the first.
        var i = count
        while i > head + 1
        {
            i -= 1
            let inst = ref function.code[first + i]
            if .roles[i] == .Placed or .roles[i] != .Read and (inst.dst == NoValue or .needed[inst.dst] != .group)
            {
                continue
            }

            if .roles[i] == .Stays
            {
                .roles[i] = .Needed
            }

            visitReads(function, inst, #code(operand)
            {
                .needed[deref operand] = .group
            })
        }

        for role in [Role.Needed, .Read]
        {
            for i in head until count where .roles[i] == role
            {
                .code.add(function.code[first + i])
                .roles[i] = .Placed
            }
        }

        return reads > 1
    }
}
