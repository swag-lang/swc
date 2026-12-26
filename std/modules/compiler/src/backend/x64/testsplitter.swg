#global internal
#global namespace X64

using Core

// Tests the limits of a set of integers, then its bits, with a branch for each one.
//
// [[Compiler.ConditionMerger]] tells whether `c` is a space or the end of a line with the bit `c` of a constant, and with
// `c <= 32`. Joining both truth values takes more work than the two tests, and the processor guesses each branch well:
// most often, one of them always goes the same way.
struct TestSplitter
{
    private
    {
        target:   maybe *Body
        joins:    Array!{TestJoin}
        moved:    Array!{u32}     // New position of each instruction, plus one
        newIndex: Array!{u32}
        insts:    Array!{Inst}
        blocks:   Array!{Block}
    }
}

// Names the instructions that compute the condition of a branch.
private struct TestJoin
{
    block: u32
    both:  u32     // Joins the two truth values
    limit: u32     // Compares with the limit
    part:  u32     // Keeps the low byte of the shift
    shift: u32
}

private const MaxDistance = 32_u32     // From the shift to the branch

impl TestSplitter
{
    // Changes the branches of `body`, whose loops and packs are final.
    mtd run(body: *Body)
        where .target keeps body
        where ends .joins
    {
        .target = body
        .joins.clear()
        for i in cast(u32, body.blocks.count)
        {
            var join = TestJoin{block: i}
            if .find(ref join)
            {
                .joins.add(join)
            }
        }

        if not .joins.isEmpty()
        {
            .rebuild()
        }
    }
}

private impl TestSplitter
{
    #[Swag.Inline]
    mtd const body()->*Body => unwrap .target

    mtd find(join: *TestJoin)->bool
    {
        let block = .body().blocks[join.block]
        let last  = ref .body().insts[block.end - 1]
        if last.op != .Branch or last.form != .None or last.flags != .Zero or last.a == last.b
        {
            return false
        }

        join.both = .homeOf(block, last.c, .And)
        if join.both == NoValue
        {
            return false
        }

        let both = .body().insts[join.both]
        for isFirst in [false, true]
        {
            let limit = isFirst ? both.a : both.b
            let bit   = isFirst ? both.b : both.a
            join.part = .homeOf(block, bit, .Truncate)
            if join.part == NoValue
            {
                continue
            }

            join.shift = .homeOf(block, .body().insts[join.part].a, .ShrU)
            if join.shift == NoValue
            {
                continue
            }

            for op in [IrOp.LtU, .LeU]
            {
                join.limit = .homeOf(block, limit, op, .ImmB)
                if join.limit != NoValue and
                   .isConstant(.body().insts[join.shift].a) and
                   .isStable(block, join)
                {
                    return true
                }
            }
        }

        return false
    }

    // Returns the instruction of `block` that computes `value` with operation `op` for its only reader, or `NoValue`.
    mtd homeOf(block: Block, value: u32, op: IrOp, flags: InstFlags = .Zero)->u32
    {
        let def = .body().onlyDef(value)
        if not def or
           def.op != op or
           def.form != .None or
           def.flags != flags or
           .body().values[value].uses != 1
        {
            return NoValue
        }

        let at = .body().values[value].lastDef - 1
        return at >= block.first and at < block.end and block.end - at <= MaxDistance ? at : NoValue
    }

    mtd isConstant(value: u32)->bool
    {
        let def = .body().onlyDef(value)
        return def and def.op == .Const
    }

    // Tells whether the comparison and the shift can run at the end of the block.
    mtd isStable(block: Block, join: *const TestJoin)->bool
    {
        for from in [join.limit, join.shift]
        {
            for at in from + 1 until block.end
            {
                if .body().changesOperand(ref .body().insts[at], ref .body().insts[from])
                {
                    return false
                }
            }
        }

        return true
    }

    // Writes each block again, with a new one after those that end by two tests.
    mtd rebuild()
    {
        let body = .body()
        .insts.clear()
        .blocks.clear()
        .moved.clear()
        .moved.resize(body.insts.count)
        .newIndex.clear()
        .newIndex.resize(body.blocks.count)
        var next = 0_u64
        for i in cast(u32, body.blocks.count)
        {
            let info   = body.blocks[i]
            let isJoin = next < .joins.count and .joins[next].block == i
            .newIndex[i] = cast(u32, .blocks.count)
            .blocks.add(info)
            .blocks.backPtr().first = cast(u32, .insts.count)
            .append(info.first, isJoin ? info.end - 1 : info.end)
            if isJoin
            {
                .writeTests(ref .joins[next], body.insts[info.end - 1], info)
                next += 1
            }

            .blocks.backPtr().end = cast(u32, .insts.count)
        }

        for ref block in .blocks
        {
            let last = ref .insts[block.end - 1]
            if last.op == .Jump or last.op == .Branch
            {
                last.a = last.a & IsNew ? last.a & ~IsNew : .newIndex[last.a]
            }

            if last.op == .Branch
            {
                last.b = .newIndex[last.b]
            }
        }

        for ref block in body.tableEntries
        {
            deref block = .newIndex[deref block]
        }

        for ref info in body.values where info.lastDef != 0
        {
            // A value that nothing computes any more can still name an instruction that is gone.
            info.lastDef = info.lastDef <= .moved.count ? .moved[info.lastDef - 1] : 0
        }

        swap(ref body.insts, ref .insts)
        swap(ref body.blocks, ref .blocks)
    }

    // Copies the instructions from `first` until `end`.
    mtd append(first, end: u32)
    {
        for i in first until end
        {
            var inst = .body().insts[i]
            .moved[i] = cast(u32, .insts.count) + 1
            if (inst.op == .Branch or inst.op == .Select) and (inst.flags & .Fused)
            {
                inst.c = .moved[inst.c] - 1
            }

            .insts.add(inst)
        }
    }

    // Writes the branch on the limit, then the block that tests the bit. The instructions before are written.
    mtd writeTests(join: *const TestJoin, branch: Inst, info: Block)
    {
        let body  = .body()
        let at    = .moved[join.limit] - 1
        let shift = .insts[.moved[join.shift] - 1]
        let both  = .insts[.moved[join.both] - 1]
        let limit = .insts[at].dst
        .insts[at].flags               |= .Fused
        body.values[limit].uses        = 0
        .insts[.moved[join.shift] - 1] = Inst{op: .Nop, dst: NoValue}
        .insts[.moved[join.part] - 1]  = Inst{op: .Nop, dst: NoValue}
        .insts[.moved[join.both] - 1]  = Inst{op: .Nop, dst: NoValue}
        for value in [shift.dst, body.insts[join.part].dst]
        {
            body.values[value].uses = 0
            body.values[value].defs = 0
        }

        var first = branch
        first.flags = .Fused
        first.c     = at
        first.a     = cast(u32, .blocks.count) | IsNew
        .insts.add(first)
        let start = cast(u32, .insts.count)
        .blocks.backPtr().end = start

        // The truth value that both made is the one of the bit now.
        .moved[join.both] = start + 1
        body.values[both.dst].uses = 0
        .insts.add(Inst{op: .Ne, type: shift.type, flags: .Fused, form: .Bit, dst: both.dst, a: shift.a, b: shift.b, c: NoValue, position: both.position})
        var second = branch
        second.flags = .Fused
        second.c     = start
        .insts.add(second)
        .blocks.add(Block{first: start, depth: info.depth, predecessors: 1, from: cast(u32, .blocks.count) - 1})
    }
}

private const IsNew = 0x8000_0000_u32     // The target is already the new index of a block
