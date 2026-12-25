#global internal
#global namespace X64

using Core

// Writes the end of a turn a second time before the loop, for the turns that stop early.
//
// ```text
// for cell in cells where cell == 0 { ... }
// ```
//
// A turn without work jumps to the test of the loop, then back to its start. With a copy of this test just before the
// start, it takes one jump instead of two.
//
// When all the turns end that way, the test moves there.
//
// The [[X64.Vectorizer]] and the passes that copy the turns of a loop want a single test, so this comes after them.
struct LatchCopier
{
    private
    {
        copied:     Array!{u32}      // Latch of each loop to copy, by header, or `NoValue`
        isMoved:    Array!{bool}     // Nothing else goes to this latch than the turns that take its copy
        newIndex:   Array!{u32}
        moved:      Array!{u32}     // New position of each instruction, plus one
        reads:      Array!{u32}     // Values that the latch being copied reads, once for each operand
        readCounts: Array!{u32}     // Number of operands that read each value, as the copies start
        insts:      Array!{Inst}
        blocks:     Array!{Block}
    }
}

private const MaxLatchSize = 8_u32     // Instructions, one of them the branch

impl LatchCopier
{
    // Copies the latches of `body`, whose loops are final.
    mtd run(body: *Body)
        where ends .blocks
        where ends .copied
        where ends .insts
        where ends .isMoved
        where ends body.addresses
        where ends body.values
        where body.blocks keeps me
        where body.insts keeps me
        where .blocks keeps body
        where .insts keeps body
    {
        .copied.clear()
        for i in 1 until cast(u32, body.blocks.count)
        {
            let header = headerOf(body, i)
            if header == NoValue
            {
                continue
            }

            if .copied.isEmpty()
            {
                .copied.resize(body.blocks.count)
                .copied.fill(NoValue)
                .isMoved.clear()
                .isMoved.resize(body.blocks.count)
            }

            .copied[header] = i
            .isMoved[i]     = countEarlyEnds(body, header, i) == countEntries(body, i)
        }

        if not .copied.isEmpty()
        {
            .rebuild(body)
        }
    }
}

private impl LatchCopier
{
    mtd rebuild(body: *Body)
    {
        .insts.clear()
        .blocks.clear()
        .moved.clear()
        .moved.resize(body.insts.count)
        .newIndex.clear()
        .newIndex.resize(body.blocks.count)
        .countReads(body)
        var count = 0_u32
        for i in cast(u32, body.blocks.count)
        {
            count        += .copied[i] != NoValue ? 1 : 0
            .newIndex[i] = count
            count        += .isMoved[i] ? 0 : 1
        }

        for latch, header in .copied where latch != NoValue and .isMoved[latch]
        {
            .newIndex[latch] = .newIndex[header] - 1
        }

        for i in cast(u32, body.blocks.count)
        {
            if .copied[i] != NoValue
            {
                .writeCopy(body, .copied[i], i)
            }

            if not .isMoved[i]
            {
                .writeBlock(body, i)
            }
        }

        for ref block in body.tableEntries
        {
            deref block = .newIndex[deref block]
        }

        for ref info in body.values where info.lastDef != 0 and info.lastDef <= .moved.count
        {
            info.lastDef = .moved[info.lastDef - 1]
        }

        swap(ref body.insts, ref .insts)
        swap(ref body.blocks, ref .blocks)
        for ref inst, i in body.insts where inst.op != .Nop and inst.dst != NoValue and not body.values[inst.dst].lastDef
        {
            body.values[inst.dst].lastDef = cast(u32, i) + 1
        }
    }

    // The counts of `body` are not exact: instructions that share an address count its values once.
    mtd countReads(body: *const Body)
    {
        .reads.clear()
        .reads.add(body.arguments.toSlice())
        collectReads(body, 0, cast(u32, body.insts.count), ref .reads)
        .readCounts.clear()
        .readCounts.resize(body.values.count)
        for value in .reads where value != NoValue
        {
            .readCounts[value] += 1
        }
    }

    mtd writeBlock(body: *const Body, index: u32)
    {
        let info = body.blocks[index]
        .append(body, info)
        let block = .blocks.backPtr()
        block.from = .newIndex[info.from]
        let last = .insts.backPtr()
        if last.op != .Jump and last.op != .Branch
        {
            return
        }

        if last.op == .Branch
        {
            last.b = .targetOf(body, index, last.b)
        }

        last.a = .targetOf(body, index, last.a)
    }

    // Writes the copy of block `latch` before block `header`.
    mtd writeCopy(body: *Body, latch, header: u32)
    {
        let info  = body.blocks[latch]
        let first = cast(u32, .insts.count)
        .append(body, info)
        let block = .blocks.backPtr()
        let last  = .insts.backPtr()
        last.a = .newIndex[last.a]
        last.b = .newIndex[last.b]
        block.predecessors = countEarlyEnds(body, header, latch)
        for from in header until latch where isEarlyEnd(body, from, latch)
        {
            block.from = .newIndex[from]
        }

        if .isMoved[latch]
        {
            return
        }

        body.blocks[latch].predecessors  -= block.predecessors
        body.blocks[header].predecessors += 1

        .reads.clear()
        collectReads(body, info.first, info.end, ref .reads)

        // Values that only the latch reads get another name in the copy, such as the result of a sum before a test.
        for i in first until cast(u32, .insts.count) where .insts[i].op != .Nop and .insts[i].dst != NoValue
        {
            let old  = .insts[i].dst
            var uses = 0_u32
            for value in .reads
            {
                uses += value == old ? 1 : 0
            }

            if body.values[old].defs != 1 or .readCounts[old] != uses
            {
                body.values[old].defs += 1
                continue
            }

            let renamed = body.addTemporary(body.values[old].type)
            body.values[renamed] = body.values[old]
            with body.values[renamed]
            {
                .uses    = 0
                .lastDef = 0
            }

            .insts[i].dst = renamed
            for k in i + 1 until cast(u32, .insts.count)
            {
                rename(body, ref .insts[k], old, renamed)
            }

            for ref value in .reads where deref value == old
            {
                deref value = renamed
            }
        }

        for value in .reads
        {
            body.values[value].uses += 1
        }
    }

    // Copies the instructions of `block`.
    mtd append(body: *const Body, block: Block)
    {
        let first = cast(u32, .insts.count)
        for i in block.first until block.end
        {
            var inst = body.insts[i]
            .moved[i] = cast(u32, .insts.count) + 1
            if (inst.op == .Branch or inst.op == .Select) and (inst.flags & .Fused)
            {
                inst.c = .moved[inst.c] - 1
            }

            .insts.add(inst)
        }

        .blocks.add(block)
        .blocks.backPtr().first = first
        .blocks.backPtr().end   = cast(u32, .insts.count)
    }

    // Returns where a jump from the old block `from` to the old block `target` goes now.
    mtd targetOf(body: *const Body, from, target: u32)->u32
    {
        if isEarlyEnd(body, from, target)
        {
            let header = headerOf(body, target)
            if header != NoValue
            {
                return .newIndex[header] - 1
            }
        }

        return .newIndex[target]
    }
}

// Returns the start of the loop that block `latch` alone ends, when a turn can jump there and a copy is worth it, or
// `NoValue`.
private func headerOf(body: *const Body, latch: u32)->u32
{
    let info = body.blocks[latch]
    let last = ref body.insts[info.end - 1]
    if last.op != .Branch or last.a == last.b
    {
        return NoValue
    }

    let header = Math.min(last.a, last.b)
    if header >= latch or header == 0 or Math.max(last.a, last.b) <= latch
    {
        return NoValue
    }

    if countEarlyEnds(body, header, latch) == 0
    {
        return NoValue
    }

    var count = 0_u32
    for i in info.first until info.end
    {
        let inst = ref body.insts[i]
        if inst.op == .Nop and not (inst.flags & .Vector)
        {
            continue
        }

        count += 1
        if count > MaxLatchSize or
           (inst.op != .Branch and not (traits(inst.op) & .Pure)) or
           (traits(inst.op) & .Address and inst.op != .Const) or
           (inst.flags & (.MemA | .MemB)) or
           isVector(inst.type)
        {
            return NoValue
        }
    }

    // Another way back would make this one a part of a turn.
    for i in header until cast(u32, body.blocks.count) where i != latch
    {
        let other = ref body.insts[body.blocks[i].end - 1]
        if (other.op == .Jump or other.op == .Branch) and (other.a == header or (other.op == .Branch and other.b == header))
        {
            return NoValue
        }
    }

    return header
}

// Returns the number of blocks of the loop from `header` to `latch` whose turns can stop early.
private func countEarlyEnds(body: *const Body, header, latch: u32)->u32
{
    var count = 0_u32
    for from in header until latch where isEarlyEnd(body, from, latch)
    {
        count += 1
    }

    return count
}

// Returns the number of blocks and of tables that lead to `target`.
private func countEntries(body: *const Body, target: u32)->u32
{
    var count = 0_u32
    for ref block in body.blocks
    {
        let last = ref body.insts[block.end - 1]
        count += (last.op == .Jump or last.op == .Branch) and (last.a == target or (last.op == .Branch and last.b == target)) ? 1 : 0
    }

    for entry in body.tableEntries
    {
        count += entry == target ? 1 : 0
    }

    return count
}

// Adds to `reads` the values that the instructions from `first` until `end` read, but for the arguments of the calls.
private func collectReads(body: *const Body, first, end: u32, reads: *Array!{u32})
{
    for at in first until end
    {
        let inst = ref body.insts[at]
        if inst.op == .Nop or ((inst.flags & .Fused) and inst.op != .Branch and inst.op != .Select)
        {
            continue
        }

        var uses: UseList
        body.collectUses(inst, ref uses)
        for i in uses.count
        {
            reads.add(uses.items[i])
        }
    }
}

// Tells whether `from` jumps over the rest of a turn to reach `latch`.
private func isEarlyEnd(body: *const Body, from, latch: u32)->bool
{
    let last = ref body.insts[body.blocks[from].end - 1]
    return last.op == .Branch and
           from + 1 < latch and
           (last.a == from + 1 and last.b == latch or last.b == from + 1 and last.a == latch)
}

// Makes `inst` read value `new` instead of `old`.
private func rename(body: *Body, inst: *Inst, old, new: u32)
{
    if inst.op == .Load
    {
        // Other instructions can share the address.
        var address = body.addresses[inst.c]
        let isBase  = address.kind == .Value and address.base == old
        if isBase or address.index == old
        {
            address.base  = isBase ? new : address.base
            address.index = address.index == old ? new : address.index
            inst.c        = cast(u32, body.addresses.count)
            body.addresses.add(address)
        }

        return
    }

    if inst.op != .Branch
    {
        inst.a = inst.a == old ? new : inst.a
        inst.b = inst.b == old ? new : inst.b
        if inst.op != .Select
        {
            inst.c = inst.c == old ? new : inst.c
        }
    }

    // A fused comparison has a place here instead of a value.
    if (inst.op == .Branch or inst.op == .Select) and not (inst.flags & .Fused)
    {
        inst.c = inst.c == old ? new : inst.c
    }
}
