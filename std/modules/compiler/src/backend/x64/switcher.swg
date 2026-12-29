#global internal
#global namespace X64

using Core

// Holds the targets of a jump through a table.
//
// Value `first + i` goes to block `entries[firstEntry + i]`, and the ones past the last entry go to the
// target of the jump itself.
struct JumpTable
{
    first:      u64
    firstEntry: u32
    entryCount: u32
}

// Turns the tests that a switch makes one after the other into a jump through a table.
//
// Each test reads one integer and constants only, so the block that every value of the integer reaches
// can be found here. A test can also hold for two values that differ by one bit. Past the constants of the tests,
// all the values reach the same one.
//
// A test that another place of the code also leads to is not one of them: the tests from there on become a table on their
// own. The ones before then lead to this table, and a second look gives them a table for all the values.
struct Switcher
{
    private
    {
        target:       maybe *Body
        value:        u32     // The integer that the tests read
        type:         IrType
        predecessors: Array!{u32}
        chainOf:      Array!{u32}     // First block of the tests that each block belongs to, or `NoValue`
        chain:        Array!{u32}     // Blocks of the current tests, the first one first
        limits:       Array!{u64}     // Values whose tests can differ from the ones of the value before
        planned:      Array!{u32}     // Blocks of all the tests to replace
        moved:        Array!{u32}     // New position of each instruction
        newIndex:     Array!{u32}
        insts:        Array!{Inst}
        blocks:       Array!{Block}
        isAgain:      bool     // The tests can lead to a table that is already there
    }
}

private const MinTests       = 4_u64
private const MinTestsBefore = 2_u64     // The same, for the ones that lead to a table
private const MinTargets     = 3_u32
private const MaxTests       = 64_u64
private const MaxTestSize    = 12_u32     // Instructions of a block that holds one, removed ones included
private const MaxEntries     = 1024_u64
private const MaxRangeTests  = 6_u64
private const MinRangeWidth  = 4_u64
private const EntriesPerTest = 8_u64
private const EntriesPerRun  = 12_u64     // Entries for each run of values that leaves the main path

impl Switcher
{
    // Converts the tests of `body`, whose loops and packs are final.
    mtd run(body: *Body)
        where .target keeps body
        where ends .chain
        where ends .chainOf
        where ends .planned
        where ends .predecessors
    {
        if not hasTests(body)
        {
            return
        }

        .isAgain = false
        .convert(body)
        if not body.tables.isEmpty()
        {
            .isAgain = true
            .convert(body)
        }
    }
}

private impl Switcher
{
    mtd convert(body: *Body)
        where .target keeps body
        where ends .chain
        where ends .chainOf
        where ends .planned
        where ends .predecessors
    {
        .target = body
        .countPredecessors()
        .chainOf.clear()
        .chainOf.resize(body.blocks.count)
        .chainOf.fill(NoValue)
        .planned.clear()
        for i in cast(u32, body.blocks.count) where .chainOf[i] == NoValue and .findTests(i)
        {
            if .plan()
            {
                .planned.add(.chain.toSlice())
            }
            else
            {
                for block in .chain
                {
                    .chainOf[block] = NoValue
                }
            }
        }

        if .planned.count
        {
            .rebuild()
        }
    }
}

// Tells whether enough blocks of `body` end by the test of an integer against a constant.
private func hasTests(body: *Body)->bool
{
    var count = 0_u64
    for ref block in body.blocks
    {
        let last = ref body.insts[block.end - 1]
        if last.op == .Branch and (not (last.flags & .Fused) or body.insts[last.c].flags & .ImmB)
        {
            count += 1
        }
    }

    return count >= MinTests
}

private func isIntegerCompare(op: IrOp)->bool => traits(op) & (.Compare | .Float) == .Compare

private impl Switcher
{
    #[Swag.Inline]
    mtd const body()->*Body => unwrap .target

    mtd const lastOf(block: u32)->*Inst => ref .body().insts[.body().blocks[block].end - 1]

    mtd countPredecessors()
    {
        .predecessors.clear()
        .predecessors.resize(.body().blocks.count)
        for i in cast(u32, .body().blocks.count)
        {
            let last = .lastOf(i)
            if last.op == .Jump or last.op == .Branch
            {
                .predecessors[last.a] += 1
            }

            if last.op == .Branch
            {
                .predecessors[last.b] += 1
            }
        }

        for block in .body().tableEntries
        {
            .predecessors[block] += 1
        }
    }

    // Finds the tests of one integer that start with the one of block `head`.
    mtd findTests(head: u32)->bool
    {
        let last = .lastOf(head)
        if last.op == .Jump and last.form == .Table and .isAgain
        {
            // The values that this table has nothing for can go to another one.
            .value = last.c
            .type  = last.type
            if not .isTable(last.a) or last.a == head
            {
                return false
            }

            .chain.clear()
            .chain.add([head, last.a])
            .chainOf[head]   = head
            .chainOf[last.a] = head
            return true
        }

        if last.op != .Branch or last.a == last.b or not .findValue(head)
        {
            return false
        }

        .chain.clear()
        .chain.add(head)
        .chainOf[head] = head
        if not .conditionOf(head, 0).isKnown
        {
            .chainOf[head] = NoValue
            return false
        }

        var hasTable = false
        var i        = 0_u64
        while i < .chain.count
        {
            let test = .lastOf(.chain[i])
            i += 1
            if test.op != .Branch
            {
                continue
            }

            for block in [test.a, test.b] where .chain.count < MaxTests and (.isTest(block) or .isTable(block))
            {
                .chain.add(block)
                if .lastOf(block).op != .Branch
                {
                    .chainOf[block] = head
                    hasTable        = true
                    continue
                }

                .chainOf[block] = head
                if not .conditionOf(block, 0).isKnown
                {
                    discard .chain.popBack()
                    .chainOf[block] = NoValue
                }
            }
        }

        if hasTable ? .chain.count > MinTestsBefore : not .isAgain and .chain.count >= MinTests
        {
            return true
        }

        for block in .chain
        {
            .chainOf[block] = NoValue
        }

        return false
    }

    // Finds the integer that the test of `block` reads.
    mtd findValue(block: u32)->bool
    {
        let last    = .lastOf(block)
        var compare = (last.flags & .Fused) ? ref .body().insts[last.c] : .body().onlyDef(last.c)
        if compare and compare.op == .And and not (compare.flags & (.ImmB | .MemB))
        {
            // A bit of a constant, for the values below a limit.
            let second = .body().onlyDef(compare.b)
            compare = second and isIntegerCompare(second.op) ? second : .body().onlyDef(compare.a)
        }

        if not compare or
           not isIntegerCompare(compare.op) or
           not .isPlain(compare) or
           not (compare.flags & .ImmB)
        {
            return false
        }

        .value = compare.a
        .type  = .body().values[.value].type
        let sum = .body().onlyDef(.value)
        if sum and
           sum.op == .Add and
           (sum.flags & .ImmB) and
           .isPlain(sum) and
           .body().values[sum.a].defs == 1
        {
            .value = sum.a
        }

        return .type != .F32 and .type != .F64
    }

    // Tells whether `block` is only a jump through a table for the integer, that several blocks lead to.
    mtd const isTable(block: u32)->bool
    {
        let last = .lastOf(block)
        if not .isAgain or
           .predecessors[block] < 2 or
           .chainOf[block] != NoValue or
           last.op != .Jump or
           last.form != .Table or
           last.c != .value or
           last.type != .type
        {
            return false
        }

        let info = .body().blocks[block]
        for i in info.first until info.end - 1 where .body().insts[i].op != .Nop or .body().insts[i].flags & .Vector
        {
            return false
        }

        return true
    }

    // Tells whether `inst` only does what its operation says, on values and constants.
    mtd const isPlain(inst: *const Inst)->bool => inst.form == .None and not (inst.flags & (.MemA | .MemB))

    // Tells whether `block` does nothing but a test that one other test leads to.
    mtd isTest(block: u32)->bool
    {
        let info = ref .body().blocks[block]
        let last = .lastOf(block)
        if .chainOf[block] != NoValue or
           .predecessors[block] != 1 or
           last.op != .Branch or
           last.a == last.b or
           info.end - info.first > MaxTestSize
        {
            return false
        }

        // What it computes for other blocks will be computed before the jump, whatever its target.
        for i in info.first until info.end - 1
        {
            let inst = ref .body().insts[i]
            if inst.op == .Nop and not (inst.flags & .Vector)
            {
                continue
            }

            if not (traits(inst.op) & .Pure) or
               inst.op == .Load or
               inst.op == .Select or
               not .isPlain(inst) or
               inst.dst == NoValue or
               .body().values[inst.dst].defs != 1
            {
                return false
            }
        }

        return true
    }
}

// Evaluation.
private impl Switcher
{
    // Returns the condition of the branch of `block` when the integer is `number`.
    mtd conditionOf(block: u32, number: u64, isOutside = false)->Folded
    {
        let last = .lastOf(block)
        var test = (last.flags & .Fused) ? .resultOf(ref .body().insts[last.c], number, 0, isOutside)
                   : .bitsOf(last.c, number, 0, isOutside)
        if last.flags & .Invert
        {
            test.bits ^= 1
        }

        return test
    }

    // Returns the bits of `value` when the integer is `number`.
    //
    // With `isOutside`, `number` stands for all the values that no comparison with a constant tells
    // apart, and only what is the same for all of them is known.
    mtd bitsOf(value: u32, number: u64, depth: u32, isOutside: bool)->Folded
    {
        const MaxDepth = 8

        if value == .value
        {
            return isOutside ? {} : {true, number}
        }

        let def = .body().onlyDef(value)
        if not def or depth == MaxDepth
        {
            return {}
        }

        if def.op == .Const
        {
            return {true, zeroExtend(def.type, def.imm)}
        }

        return .isCurrent(value) ? .resultOf(def, number, depth, isOutside) : {}
    }

    mtd resultOf(inst: *const Inst, number: u64, depth: u32, isOutside: bool)->Folded
    {
        if not .isPlain(inst)
        {
            return {}
        }

        let isCompare = isIntegerCompare(inst.op)
        if isOutside and isCompare
        {
            var offset: u64
            let masked = .maskedOf(inst)
            if masked and .offsetOf(masked.a, ref offset)
            {
                return compute(inst, zeroExtend(inst.type, number + #wrap offset) & masked.imm, inst.imm)
            }

            let isPlaced = (inst.flags & .ImmB) and .offsetOf(inst.a, ref offset)
            return isPlaced ? compute(inst, zeroExtend(inst.type, number + #wrap offset), inst.imm) : {}
        }

        switch inst.op
        {
        case .Copy:
            return .bitsOf(inst.a, number, depth + 1, isOutside)

        case .Truncate, .ExtendU, .ExtendS:
            let a = .bitsOf(inst.a, number, depth + 1, isOutside)
            return a.isKnown ? foldUnary(inst.op, inst.type, .body().values[inst.a].type, a.bits) : {}

        case .Add, .Sub, .And, .Or, .Xor, .Shl, .ShrU, .ShrS:
            break

        default:
            if not isCompare
            {
                return {}
            }
        }

        let a = .bitsOf(inst.a, number, depth + 1, isOutside)
        let b = (inst.flags & .ImmB) ? Folded{true, inst.imm} : .bitsOf(inst.b, number, depth + 1, isOutside)
        if inst.op == .And and (a.isKnown and not a.bits or b.isKnown and not b.bits)
        {
            return {true, 0}
        }

        return a.isKnown and b.isKnown ? compute(inst, a.bits, b.bits) : {}
    }

    func compute(inst: *const Inst, a, b: u64)->Folded
    {
        let second = zeroExtend(inst.type, b)
        return (inst.flags & .Swapped) ? foldBinary(inst.op, inst.type, second, a) : foldBinary(inst.op, inst.type, a, second)
    }

    // Tells whether `value` was computed from what the integer still is at the tests.
    mtd isCurrent(value: u32)->bool
    {
        if .body().values[.value].defs == 1
        {
            return true
        }

        // The tests never write the integer, so only the first block needs a look.
        let at = .body().values[value].lastDef - 1
        for block in .chain
        {
            let info = .body().blocks[block]
            if at < info.first or at >= info.end
            {
                continue
            }

            for i in at + 1 until info.end where .body().insts[i].dst == .value
            {
                return false
            }

            return true
        }

        return false
    }

    // Returns the `And` of a test such as `(x & ~32) == 91`, which holds for two values.
    mtd maskedOf(inst: *const Inst)->maybe *const Inst
    {
        if (inst.op != .Eq and inst.op != .Ne) or not (inst.flags & .ImmB)
        {
            return null
        }

        let def = .body().onlyDef(inst.a)
        if not def or
           def.op != .And or
           not (def.flags & .ImmB) or
           not .isPlain(def) or
           not .isCurrent(inst.a) or
           Swag.countOnes(zeroExtend(inst.type, ~def.imm)) != 1
        {
            return null
        }

        return def
    }

    // Finds what `value` adds to the integer, if it is such a sum.
    mtd offsetOf(value: u32, offset: *u64)->bool
    {
        if value == .value
        {
            deref offset = 0
            return true
        }

        let def = .body().onlyDef(value)
        if not def or
           def.op != .Add or
           not (def.flags & .ImmB) or
           not .isPlain(def) or
           def.a != .value or
           not .isCurrent(value)
        {
            return false
        }

        deref offset = def.imm
        return true
    }
}

// The table.
private impl Switcher
{
    // Replaces the tests by a table, unless it would be too large or have too few targets.
    mtd plan()->bool
    {
        .limits.clear()
        for block in .chain
        {
            let last = .lastOf(block)
            if last.op != .Branch
            {
                let table = .body().tables[last.b]
                for i in table.entryCount + 1
                {
                    .addLimit(table.first + #wrap i)
                }

                continue
            }

            .findLimits((last.flags & .Fused) ? ref .body().insts[last.c] : .body().onlyDef(last.c), 0)
        }

        if .limits.count < 2
        {
            return false
        }

        // The table goes around the largest run of values that nothing tells apart.
        .limits.sort()
        let count  = .limits.count
        let body   = .body()
        var gap    = 0_u64
        var before = 0_u64
        var first  = 0_u64
        for limit, i in .limits
        {
            let next = .limits[i + 1 == count ? 0 : i + 1]
            let size = zeroExtend(.type, next - #wrap limit)
            if size > gap
            {
                gap    = size
                before = limit
                first  = next
            }
        }

        var entries = zeroExtend(.type, before - #wrap first)
        let head    = .chain[0]
        if entries < MinTests or
           entries > MaxEntries
        {
            return false
        }

        let other = .follow(before, true)
        if other == NoValue
        {
            return false
        }

        let firstEntry = cast(u32, body.tableEntries.count)
        var targets    = 1_u32
        var runs       = 0_u64
        var seen       = [other, NoValue]
        var previous   = other
        var covered    = 0_u64
        for i in entries
        {
            let block = .follow(zeroExtend(.type, first + #wrap i), false)
            if block == NoValue
            {
                body.tableEntries.resize(firstEntry)
                return false
            }

            if block == other and body.tableEntries.count == firstEntry
            {
                // The values before the first one that goes elsewhere need no entry.
                continue
            }

            body.tableEntries.add(block)
            covered  += block != other ? 1 : 0
            runs     += block != other and block != previous ? 1 : 0
            previous = block
            if block != seen[0] and block != seen[1]
            {
                targets += 1
                seen[1] = block
            }
        }

        first   = zeroExtend(.type, first + #wrap entries - #wrap (cast(u64, body.tableEntries.count) - #wrap firstEntry))
        entries = body.tableEntries.count - firstEntry
        let limit = Math.max(.chain.count * EntriesPerTest, runs * EntriesPerRun)

        // A short sequence of broad ranges can test the thresholds directly. Count only
        // values covered by the cases so that gaps do not penalize sparse singletons.
        let broad = .chain.count <= MaxRangeTests and covered >= runs * MinRangeWidth
        if targets < MinTargets or broad or
           entries < MinTests or
           entries > limit or
           (.type == .I64 and not fits32(0 - #wrap cast #bit(s64, first)))
        {
            body.tableEntries.resize(firstEntry)
            return false
        }

        // Nothing reads the conditions any more.
        body.values[.value].uses += 1
        var tests = 0_u64
        for block in .chain
        {
            let last = .lastOf(block)
            if last.op != .Branch and block != head
            {
                // Something else leads to this table.
                .chainOf[block] = NoValue
                continue
            }

            .chain[tests] = block
            tests         += 1
            if last.op != .Branch
            {
                body.tables[last.b].entryCount = 0
                body.values[last.c].uses       -= 1
                continue
            }

            let test  = last.c
            let fused = last.flags & .Fused != .Zero
            deref last = Inst{op: .Nop, dst: NoValue}
            if fused
            {
                body.remove(ref body.insts[test])
            }
            else
            {
                body.release(test)
            }
        }

        .chain.resize(tests)
        let table = cast(u32, body.tables.count)
        body.tables.add({first, firstEntry, cast(u32, entries)})
        deref .lastOf(head) = Inst{op: .Jump, type: .type, form: .Table, dst: NoValue, a: other, b: table, c: .value}
        return true
    }

    // Adds the values where a comparison that `inst` reads can change.
    mtd findLimits(inst: maybe *const Inst, depth: u32)
    {
        const MaxDepth = 3_u32

        if not inst or depth > MaxDepth
        {
            return
        }

        if inst.op == .And and not (inst.flags & (.ImmB | .MemB))
        {
            .findLimits(.body().onlyDef(inst.a), depth + 1)
            .findLimits(.body().onlyDef(inst.b), depth + 1)
            return
        }

        var offset: u64
        let masked = .maskedOf(inst)
        if masked and .offsetOf(masked.a, ref offset)
        {
            for number in [inst.imm, inst.imm ^ ~masked.imm]
            {
                .addLimit(number - #wrap offset)
                .addLimit(number + #wrap 1 - #wrap offset)
            }

            return
        }

        if not isIntegerCompare(inst.op) or
           not (inst.flags & .ImmB) or
           not .offsetOf(inst.a, ref offset)
        {
            return
        }

        .addLimit(inst.imm - #wrap offset)
        .addLimit(inst.imm + #wrap 1 - #wrap offset)
        switch inst.op
        {
        case .LtU, .LeU: .addLimit(0 - #wrap offset)
        case .LtS, .LeS: .addLimit((1_u64 << ((8_u32 << sizeLog2(inst.type)) - 1)) - #wrap offset)
        default:         break
        }
    }

    mtd addLimit(number: u64) { .limits.add(zeroExtend(.type, number)) }

    // Returns the block that the tests lead to when the integer is `number`, or `NoValue`.
    mtd follow(number: u64, isOutside: bool)->u32
    {
        let head  = .chain[0]
        var block = head
        for
        {
            let last = .lastOf(block)
            if last.op == .Branch
            {
                let test = .conditionOf(block, number, isOutside)
                if not test.isKnown
                {
                    return NoValue
                }

                block = test.bits & 1 ? last.a : last.b
            }
            else
            {
                let table = .body().tables[last.b]
                let index = zeroExtend(.type, number - #wrap table.first)
                block = index < table.entryCount ? .body().tableEntries[table.firstEntry + cast(u32, index)] : last.a
            }

            // The first block can read another integer each time: a loop that goes back there leaves the tests.
            if block == head or .chainOf[block] != head
            {
                return block
            }
        }
    }

    // Writes the code again without the blocks that were replaced.
    mtd rebuild()
    {
        let body = .body()
        .insts.clear()
        .blocks.clear()
        .moved.clear()
        .moved.resize(body.insts.count)
        .newIndex.clear()
        .newIndex.resize(body.blocks.count)
        for block, i in .planned where .chainOf[block] == block
        {
            .newIndex[block] = cast(u32, i)
        }

        for i in cast(u32, body.blocks.count) where .chainOf[i] == NoValue or .chainOf[i] == i
        {
            let info  = body.blocks[i]
            let first = cast(u32, .insts.count)
            if .chainOf[i] == NoValue
            {
                .append(info.first, info.end)
            }
            else
            {
                // What the tests computed for other blocks comes before the jump.
                .append(info.first, info.end - 1)
                for k in .newIndex[i] + 1 until cast(u32, .planned.count)
                {
                    let block = .planned[k]
                    if .chainOf[block] != i
                    {
                        break
                    }

                    .append(body.blocks[block].first, body.blocks[block].end - 1)
                }

                .append(info.end - 1, info.end)
            }

            .newIndex[i] = cast(u32, .blocks.count)
            .blocks.add(info)
            let added = .blocks.backPtr()
            added.first = first
            added.end   = cast(u32, .insts.count)
        }

        for ref block in .blocks
        {
            let last = ref .insts[block.end - 1]
            if last.op == .Jump or last.op == .Branch
            {
                last.a = .newIndex[last.a]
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
}
