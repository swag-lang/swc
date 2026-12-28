#global internal
#global namespace X64

using Core

// What the flattener knows of a value that the loop reads or writes.
private struct FlatValue
{
    name:      u32      // Value that holds it at this point of the iteration
    defs:      u32      // Number of instructions of the loop that write it
    left:      u32      // Those that were not copied yet
    uses:      u32      // Number of operands of the loop that read it
    home:      u32      // Block of the loop that writes it
    lastWrite: u32      // Position of the last instruction that writes it in the loop
    isEscaped: bool     // Something reads it where its block may not have run
}

// Tells when an iteration goes from one block to another.
private struct FlatEdge
{
    into: u32
    test: u32     // Truth value, or `NoValue` when the iteration always does
}

// Bounds a number without a sign.
private struct FlatRange
{
    least: u64
    most:  u64
}

// Holds an instruction `value = Copy source` of a block that some iterations skip.
private struct FlatCopy
{
    at:     u32
    value:  u32
    source: u32
    isDone: bool     // It was made where `source` is computed
}

// Copies the iteration of a loop made of several blocks as a single sequence of instructions, after
// those of the body, for the vectorizer to read. Nothing runs the copy.
//
// Each block has a truth value that tells whether it runs. What it writes and others read goes
// through a `Select` on this value. The accesses to memory that depend on it are the only
// instructions that may not run: [[X64.LoopFlattener.maskOf]] gives the condition of each one.
struct LoopFlattener
{
    private
    {
        target:  maybe *Body
        infos:   Array!{FlatValue}
        touched: Array!{u32}
        edges:   Array!{FlatEdge}
        copies:  Array!{FlatCopy}
        masks:   Array!{u32}             // Condition of each instruction of the copy
        header:  u32                     // First block of the loop
        count:   u32                     // Number of blocks
        first:   u32                     // First instruction of the copy
        values:  u64                     // Number of values without the copy
        spots:   u64                     // Number of addresses without the copy
        before:  [MaxLoopBlocks] u32     // Blocks that every way to each one goes through, as a bit set
        after:   [MaxLoopBlocks] u32     // Blocks that every way from each one goes through
        tests:   [MaxLoopBlocks] u32     // Condition of each block
    }
}

// Blocks of a loop that becomes a sequence, at most.
const MaxLoopBlocks = 16_u32

// Instructions of such a loop, at most.
private const MaxLoopInstructions = 200_u32

// Instructions that only some iterations run, at most. Vectors run them for every iteration.
private const MaxSkippedInstructions = 40_u32

impl LoopFlattener
{
    // Returns the last block of the loop that starts at `header`, or `NoValue` when it is not made of
    // several consecutive blocks that all lead forward to the last one, the only one to leave.
    func findLatch(body: *const Body, header: u32)->u32
    {
        let end   = Math.min(header + MaxLoopBlocks, cast(u32, body.blocks.count))
        var latch = NoValue
        for k in header until end
        {
            let last = ref body.insts[body.blocks[k].end - 1]
            if last.op != .Jump and last.op != .Branch
            {
                return NoValue
            }

            if last.a == header or (last.op == .Branch and last.b == header)
            {
                latch = k
                break
            }

            if last.a <= k or (last.op == .Branch and (last.b <= k or last.a == last.b))
            {
                return NoValue
            }
        }

        if latch == NoValue or latch == header
        {
            return NoValue
        }

        let test = ref body.insts[body.blocks[latch].end - 1]
        let exit = test.a == header ? test.b : test.a
        if test.op != .Branch or
           not (test.flags & .Fused) or
           (exit >= header and exit <= latch) or
           body.blocks[latch].end - body.blocks[header].first > MaxLoopInstructions
        {
            return NoValue
        }

        // Nothing may enter or leave by another way.
        var entries: [MaxLoopBlocks] u32
        for k in header until latch
        {
            let last = ref body.insts[body.blocks[k].end - 1]
            if last.a > latch or (last.op == .Branch and last.b > latch)
            {
                return NoValue
            }

            entries[last.a - header] += 1
            if last.op == .Branch
            {
                entries[last.b - header] += 1
            }
        }

        for k in header + 1 until latch + 1
        {
            if not entries[k - header] or entries[k - header] != body.blocks[k].predecessors
            {
                return NoValue
            }
        }

        return latch
    }

    // Adds the copy of the loop from block `header` to block `latch`. Returns whether it could.
    mtd run(body: *Body, header, latch: u32)->bool
        where .target keeps body
        where ends .copies
        where ends .infos
        where ends .touched
        where ends body.addresses
        where ends body.insts
        where ends body.values
    {
        .target = body
        .header = header
        .count  = latch - header + 1
        .first  = cast(u32, body.insts.count)
        .values = body.values.count
        .spots  = body.addresses.count
        .edges.clear()
        .masks.clear()
        .orderBlocks()
        if .countSkipped() > MaxSkippedInstructions
        {
            return false
        }

        .countValues()
        for k in .count
        {
            if not .copyBlock(k)
            {
                .drop()
                return false
            }
        }

        .freeLoads()
        return true
    }

    // Removes the copy. Its values and addresses stay when `isUsed` tells that others follow them.
    mtd drop(isUsed = false)
        where ends any Body.addresses
        where ends any Body.insts
        where ends any Body.values
    {
        .body().insts.resize(.first)
        if not isUsed
        {
            .body().values.resize(.values)
            .body().addresses.resize(.spots)
        }
    }

    mtd const firstInst()->u32 => .first

    // Returns the truth value on which the memory access of instruction `at` depends, or `NoValue`.
    mtd const maskOf(at: u32)->u32 => .masks[at - .first]

    // Returns the number of operands of the loop itself that read `value`.
    mtd const usesOf(value: u32)->u32 => value < .infos.count ? .infos[value].uses : 0
}

private impl LoopFlattener
{
    #[Swag.Inline]
    mtd body()->*Body => unwrap .target

    // Finds which blocks run with which others.
    mtd orderBlocks()
    {
        for k in .count
        {
            .before[k] = k ? Swag.U32.Max : 1_u32
            .after[k]  = 0
        }

        for k in .count
        {
            .before[k] |= 1_u32 << k
            if k + 1 == .count
            {
                break
            }

            let last = .lastOf(k)
            let into = last.a - .header
            .before[into] &= .before[k]
            if last.op == .Branch
            {
                .before[last.b - .header] &= .before[k]
            }
        }

        var k = .count
        while k > 0
        {
            k -= 1
            if k + 1 != .count
            {
                let last = .lastOf(k)
                .after[k] = .after[last.a - .header]
                if last.op == .Branch
                {
                    .after[k] &= .after[last.b - .header]
                }
            }

            .after[k] |= 1_u32 << k
        }
    }

    // Returns the number of instructions in the blocks that some iterations skip.
    mtd countSkipped()->u32
    {
        var skipped: u32
        for k in .count where not (.after[0] & (1_u32 << k))
        {
            let block = .body().blocks[.header + k]
            skipped += block.end - block.first
        }

        return skipped
    }

    mtd lastOf(k: u32)->*const Inst => ref .body().insts[.body().blocks[.header + k].end - 1]

    // Returns whether instruction `inst` runs where it is, and not as part of another one.
    func isAlone(inst: *const Inst)->bool
    {
        return inst.op != .Nop and (not (inst.flags & .Fused) or inst.op == .Branch or inst.op == .Select)
    }

    mtd touch(value: u32)->*FlatValue
    {
        let info = ref .infos[value]
        if not info.defs and not info.uses
        {
            .touched.add(value)
            info.name = value
        }

        return info
    }

    // Finds who reads and writes each value.
    mtd countValues()
    {
        for value in .touched where value < .infos.count
        {
            .infos[value] = FlatValue{}
        }

        .touched.clear()
        .copies.clear()
        .infos.resize(.body().values.count)
        for k in .count
        {
            let block = .body().blocks[.header + k]
            for i in block.first until block.end
            {
                let inst = ref .body().insts[i]
                if isAlone(inst) and inst.dst != NoValue
                {
                    let info = .touch(inst.dst)
                    info.defs += 1
                    info.left += 1
                    info.home = k
                    info.lastWrite = i
                }
            }
        }

        for k in .count
        {
            let block = .body().blocks[.header + k]
            for i in block.first until block.end
            {
                let inst = ref .body().insts[i]
                if not isAlone(inst)
                {
                    continue
                }

                if inst.op == .Copy and k and k + 1 != .count and .infos[inst.dst].defs > 1
                {
                    .copies.add(FlatCopy{at: i, value: inst.dst, source: inst.a})
                }

                var uses: UseList
                .body().collectUses(inst, ref uses)
                for u in uses.count
                {
                    let info = .touch(uses.items[u])
                    info.uses += 1
                    // A read before the write, including the read of x in x += 1, can
                    // see an earlier iteration even in the block that writes x.
                    if info.defs and (i <= info.lastWrite or not (.before[k] & (1_u32 << info.home)))
                    {
                        info.isEscaped = true
                    }
                }
            }
        }

        for value in .touched
        {
            let info = ref .infos[value]
            info.isEscaped = info.isEscaped or info.uses != .body().values[value].uses
        }
    }

    // Adds an instruction that runs when `mask` is true.
    mtd add(inst: Inst, mask: u32 = NoValue)
    {
        .body().insts.add(inst)
        .masks.add(mask)
    }

    // Adds an operation between truth values and returns its result.
    mtd addTruth(op: IrOp, a, b: u32, imm: u64 = 0)->u32
    {
        let result = .body().addTemporary(.I8)
        .add(Inst{op: op, type: .I8, flags: b == NoValue ? .ImmB : .Zero, dst: result, a: a, b: b, c: NoValue, imm: imm})
        return result
    }

    mtd nameOf(value: u32)->u32
    {
        return value < .infos.count and (.infos[value].defs or .infos[value].uses) ? .infos[value].name : value
    }

    // Returns an address with the names that its values have now.
    mtd rename(index: u32)->u32
    {
        var address = .body().addresses[index]
        let old     = address

        // Read through an address that the iteration computed, to know when two of them are the same.
        if address.kind == .Value and
           address.index == NoValue and
           address.base < .infos.count and
           .infos[address.base].defs == 1
        {
            let block = .body().blocks[.header + .infos[address.base].home]
            for i in block.first until block.end
            {
                let inst = ref .body().insts[i]
                if inst.op == .SlotAddress and inst.dst == address.base
                {
                    let source = .body().addresses[inst.c]
                    let disp   = source.disp + address.disp
                    if fits32(disp) and .isSteady(source)
                    {
                        address      = source
                        address.disp = disp
                    }

                    break
                }
            }
        }

        if address.kind == .Value
        {
            address.base = .nameOf(address.base)
        }

        if address.index != NoValue
        {
            address.index = .nameOf(address.index)
        }

        return isSame(address, old) ? index : .body().addAddress(address)
    }

    // Returns whether the values of an address have had no other content since the iteration started.
    mtd isSteady(address: Address)->bool
    {
        for value in [address.kind == .Value ? address.base : NoValue, address.index] where value != NoValue
        {
            if not .isUnchanged(value)
            {
                return false
            }
        }

        return true
    }

    // Returns whether `value` had the same content since the iteration started, or since its only write.
    mtd isUnchanged(value: u32)->bool
    {
        return value >= .infos.count or
               .infos[value].left == .infos[value].defs or
               .body().values[value].defs == 1
    }

    // Returns the size of what `inst` reads or writes in memory, as a power of two.
    mtd sizeOf(inst: Inst)->u8
    {
        let isWider = inst.op == .ExtendS or inst.op == .ExtendU
        return sizeLog2(isWider ? .body().values[inst.a].type : inst.type)
    }

    func isSame(a, b: Address)->bool
    {
        return a.kind == b.kind and
               a.base == b.base and
               a.index == b.index and
               a.scale == b.scale and
               a.disp == b.disp
    }

    // Copies `inst` with the names that its operands have now.
    mtd renamed(inst: Inst)->Inst
    {
        var copy = inst
        if inst.op == .Load or
           inst.op == .Store or
           inst.op == .SlotAddress or
           (inst.flags & (.MemA | .MemB))
        {
            copy.c = .rename(inst.c)
        }
        else if inst.c != NoValue and not (inst.flags & .Fused)
        {
            copy.c = .nameOf(inst.c)
        }

        copy.a = inst.a == NoValue ? NoValue : .nameOf(inst.a)
        copy.b = inst.b == NoValue ? NoValue : .nameOf(inst.b)
        return copy
    }

    // Copies comparison `at`, computed where it is used, and returns the position of the copy.
    mtd copyCompare(at, mask: u32)->u32
    {
        var compare = .body().insts[at]
        compare.flags &= ~.Fused
        compare       = .renamed(compare)
        compare.flags |= .Fused
        .add(compare, mask)
        return cast(u32, .body().insts.count - 1)
    }

    // Returns the truth value of the condition of `branch`, in a block that runs when `mask` is true.
    mtd conditionOf(branch: Inst, mask: u32)->u32
    {
        if not (branch.flags & .Fused)
        {
            return .addTruth(.Ne, .nameOf(branch.c), NoValue)
        }

        let source  = .body().insts[branch.c]
        let low     = .shortCounter(source)
        let at      = .copyCompare(branch.c, mask)
        let result  = .body().addTemporary(.I8)
        let compare = ref .body().insts[at]
        compare.dst   = result
        compare.flags &= ~.Fused
        if low != NoValue
        {
            compare.type = .I32
            compare.a    = low
            compare.op   = compare.op == .LtS ? .LtU : compare.op == .LeS ? .LeU : compare.op
        }

        return result
    }

    // Returns the low half of what `compare` compares with a constant, when it says as much, or
    // `NoValue`. Vectors hold twice as many of them.
    mtd shortCounter(compare: Inst)->u32
    {
        if compare.type != .I64 or
           not (compare.flags & .ImmB) or
           (compare.flags & .MemA) or
           compare.imm > cast(u64, Swag.U32.Max) or
           not .isUnchanged(compare.a) or
           .greatestCounter(compare.a) > cast(u64, Swag.U32.Max)
        {
            return NoValue
        }

        let low = .body().addTemporary(.I32)
        .add(Inst{op: .Truncate, type: .I32, dst: low, a: compare.a, b: NoValue, c: NoValue})
        return low
    }

    mtd copyBlock(k: u32)->bool
    {
        // A block runs as often as the first one that always leads to it.
        var mask = NoValue
        var like = 0_u32
        while not (.before[k] & (1_u32 << like)) or not (.after[like] & (1_u32 << k))
        {
            like += 1
        }

        if like != k
        {
            mask = .tests[like]
        }
        else if k
        {
            for edge in .edges where edge.into == k
            {
                mask = mask == NoValue ? edge.test : .addTruth(.Or, mask, edge.test)
            }
        }

        .tests[k] = mask
        let block = .body().blocks[.header + k]
        for i in block.first until block.end
        {
            let inst = .body().insts[i]
            if not isAlone(ref inst)
            {
                continue
            }

            switch inst.op
            {
            case .Jump:
                .edges.add(FlatEdge{inst.a - .header, mask})

            case .Branch:
                if k + 1 == .count
                {
                    var last = inst
                    last.c = .copyCompare(inst.c, NoValue)
                    .add(last)
                    return true
                }

                let test       = .conditionOf(inst, mask)
                let other      = .addTruth(.Xor, test, NoValue, 1)
                let isInverted = (inst.flags & .Invert) == .Invert
                let yes        = isInverted ? other : test
                let no         = isInverted ? test : other
                .edges.add(FlatEdge{inst.a - .header, mask == NoValue ? yes : .addTruth(.And, mask, yes)})
                .edges.add(FlatEdge{inst.b - .header, mask == NoValue ? no : .addTruth(.And, mask, no)})

            case .Call, .CallHost, .CallIndirect, .MemCopy,
                 .MemZero, .MemEqual, .Prefetch, .Trap, .Return:
                return false

            default:
                if inst.op != .Copy or not .isCopied(i)
                {
                    .copyInst(inst, mask)
                    .advanceCopies(inst.dst, k, i + 1, mask)
                }
            }
        }

        return true
    }

    mtd isCopied(at: u32)->bool
    {
        for it in .copies where it.at == at
        {
            return it.isDone
        }

        return false
    }

    // Makes the copies of `source`, just computed in block `k`, that later blocks do. `t = s + a`
    // followed by `s = t + b` on one side and `s = t` on the other is then `s += a`, and `s += b` on
    // one side only.
    mtd advanceCopies(source, k, next, mask: u32)
    {
        if source == NoValue or .infos[source].defs != 1
        {
            return
        }

        for i in .copies.count
        {
            let it = .copies[i]
            if it.source != source or it.isDone
            {
                continue
            }

            // One instruction does the work of several.
            let done = .advance(it, k, next)
            if not done
            {
                continue
            }

            .infos[it.value].left -= done - 1
            .copyInst(Inst{op: .Copy, type: .body().values[source].type, dst: it.value, a: source, b: NoValue, c: NoValue}, mask)
        }
    }

    // Returns the blocks to which block `k` leads, one bit for each.
    mtd followers(k: u32)->u32
    {
        let last = .lastOf(k)
        let into = 1_u32 << (last.a - .header)
        return last.op == .Branch ? into | (1_u32 << (last.b - .header)) : into
    }

    // Marks the copies that have nothing to do when `copy` is made before instruction `next` of block `k`, and
    // returns their number. It is zero when something reads what the value of `copy` held then.
    mtd advance(copy: FlatCopy, k, next: u32)->u32
    {
        var some  = 1_u32 << k     // Blocks that the old content reaches
        var other = 0_u32          // Blocks that another content reaches too
        var useless: u32
        var found:   [MaxLoopBlocks] u32
        for block in k until .count
        {
            if not (some & (1_u32 << block))
            {
                // What another content reaches goes further, through a block that the old one does not reach.
                if other & (1_u32 << block) and block + 1 != .count
                {
                    other |= .followers(block)
                }

                continue
            }

            let info      = .body().blocks[.header + block]
            var isWritten = false
            for i in block == k ? next : info.first until info.end
            {
                let inst = ref .body().insts[i]
                if not isAlone(inst)
                {
                    continue
                }

                var uses: UseList
                .body().collectUses(inst, ref uses)
                for u in uses.count where uses.items[u] == copy.value
                {
                    return 0
                }

                if inst.dst == copy.value
                {
                    // A copy that was made earlier needs what it wrote.
                    if inst.op == .Copy and .isCopied(i)
                    {
                        return 0
                    }

                    if inst.op == .Copy and inst.a == copy.source and not (other & (1_u32 << block))
                    {
                        found[useless] = i
                        useless        += 1
                    }

                    isWritten = true
                    break
                }
            }

            if not isWritten and block + 1 == .count
            {
                return 0
            }

            if block + 1 == .count
            {
                break
            }

            let into = .followers(block)
            if isWritten
            {
                other |= into
            }
            else
            {
                some |= into
                if other & (1_u32 << block)
                {
                    other |= into
                }
            }
        }

        // The first block, which always runs, keeps its copies.
        var done: u32
        for ref it in .copies
        {
            for n in useless where found[n] == it.at
            {
                it.isDone = true
                done      += 1
            }
        }

        return done
    }

    mtd copyInst(inst: Inst, mask: u32)
    {
        var copy = .renamed(inst)
        if inst.op == .Select and (inst.flags & .Fused)
        {
            copy.c = .copyCompare(inst.c, mask)
        }

        if inst.dst == NoValue
        {
            .add(copy, mask)
            return
        }

        // `extend(i - 1)` is `extend(i) - 1` where the condition excludes zero.
        var place: u32
        var less:  u64
        if mask != NoValue and .isDistance(copy, mask, ref place, ref less)
        {
            if .body().values[place].type == .I32
            {
                copy.dst = .body().addTemporary(.I64)
                copy.a   = place
                .add(copy, mask)
                place = copy.dst
            }

            copy = Inst{op: .Add, type: .I64, flags: .ImmB, a: place, b: NoValue, c: NoValue, imm: 0 - #wrap less}
        }

        let info = ref .infos[inst.dst]
        let type = .body().values[inst.dst].type
        info.left -= 1

        // A value that only holds a part of the iteration needs no choice.
        let isChosen = mask != NoValue and (info.defs > 1 or info.isEscaped)
        let old      = info.name
        let target   = info.left ? .body().addTemporary(type) : inst.dst
        info.name = target
        if not isChosen
        {
            copy.dst = target
            .add(copy, mask)
            return
        }

        var new = copy.a
        if inst.op != .Copy
        {
            new      = .body().addTemporary(type)
            copy.dst = new
            .add(copy, mask)
        }

        let other = .otherSide(old, new, mask)
        .add(Inst{op: .Select, type: type, dst: target, a: new, b: other, c: mask})
    }

    // Returns what `old`, the content of a variable, holds where truth value `mask` is not set.
    //
    // When the last write of the variable was on the other side of the same condition, that is what it wrote, and the
    // content that the variable had before plays no part. `new` is what the variable takes now.
    //
    // A total stays as it is: the turn reads what it had before to add to it.
    mtd otherSide(old, new, mask: u32)->u32
    {
        let choice = .definitionOf(old)
        if not choice or
           choice.op != .Select or
           (choice.flags & .Fused) or
           not .areOpposite(choice.c, mask)
        {
            return old
        }

        var isAfter: bool
        var isRead = new == old
        for i in .first until cast(u32, .body().insts.count)
        {
            let inst = ref .body().insts[i]
            if inst.op == .Nop
            {
                continue
            }

            if inst == choice
            {
                isAfter = true
                continue
            }

            // The other side could have read a variable that has another content now.
            if isAfter and inst.dst == choice.a
            {
                return old
            }

            var uses: UseList
            .body().collectUses(inst, ref uses)
            for u in uses.count
            {
                if uses.items[u] == choice.b
                {
                    return old
                }

                isRead = isRead or uses.items[u] == old
            }
        }

        let value = choice.a
        if not isRead
        {
            choice.op  = .Nop
            choice.dst = NoValue
        }

        return value
    }

    // Returns whether one of two truth values is computed as the inverse of the other.
    mtd areOpposite(a, b: u32)->bool
    {
        for pair in [[a, b], [b, a]]
        {
            let inst = .definitionOf(pair[0])
            if inst and inst.op == .Xor and (inst.flags & .ImmB) and inst.imm == 1 and inst.a == pair[1]
            {
                return true
            }
        }

        return false
    }

    // Returns the only instruction of the copy that writes `value`, or null.
    mtd definitionOf(value: u32)->maybe *Inst
    {
        var found: maybe *Inst
        for i in .first until cast(u32, .body().insts.count)
        {
            let inst = ref .body().insts[i]
            if inst.dst == value and
               inst.op != .Nop and
               not (inst.flags & .Fused and inst.op != .Select)
            {
                if found
                {
                    return null
                }

                found = inst
            }
        }

        return found
    }

    // Returns whether `extend`, where truth value `mask` is set, gives `place` without a sign minus
    // `less`.
    mtd isDistance(extend: Inst, mask: u32, place: *u32, less: *u64)->bool
    {
        if extend.op != .ExtendU or extend.type != .I64 or (extend.flags & .MemA)
        {
            return false
        }

        let sum = .definitionOf(extend.a)
        if not sum or
           sum.op != .Add or
           sum.type != .I32 or
           not (sum.flags & .ImmB) or
           (sum.flags & .MemA)
        {
            return false
        }

        // The low half of a larger number is this number when it is small enough.
        let part   = .definitionOf(sum.a)
        let isPart = part and
                     part.op == .Truncate and
                     not (part.flags & .MemA) and
                     .body().values[part.a].type == .I64
        deref place = isPart ? (unwrap part).a : sum.a
        deref less  = zeroExtend(.I32, 0 - #wrap sum.imm)
        if not deref less or deref less > cast(u64, Swag.S32.Max) or not .isUnchanged(deref place)
        {
            return false
        }

        const Most = cast(u64, Swag.U32.Max)

        var range = FlatRange{0, isPart ? Swag.U64.Max : Most}
        var steps = 16_u32
        .applyTest(mask, true, deref place, ref range, ref steps)
        if range.most > Most
        {
            range.most = .greatestCounter(deref place)
        }

        return range.least >= deref less and range.most <= Most
    }

    // Restricts `range` to what `value`, without a sign, can be when truth value `test` is `isTrue`. It
    // gives up after `steps` instructions.
    mtd applyTest(test: u32, isTrue: bool, value: u32, range: *FlatRange, steps: *u32)
    {
        let def = .definitionOf(test)
        if not def or not deref steps
        {
            return
        }

        deref steps -= 1
        if def.op == .Xor and (def.flags & .ImmB) and def.imm == 1
        {
            .applyTest(def.a, not isTrue, value, range, steps)
            return
        }

        if (def.op == .And and isTrue) or (def.op == .Or and not isTrue)
        {
            if def.type == .I8 and not (def.flags & (.ImmB | .MemA | .MemB))
            {
                .applyTest(def.a, isTrue, value, range, steps)
                .applyTest(def.b, isTrue, value, range, steps)
            }

            return
        }

        if not (def.flags & .ImmB) or (def.flags & .MemA)
        {
            return
        }

        if def.a == value and def.type == .body().values[value].type
        {
            applyCompare(def, isTrue, range)
            return
        }

        // A number is at least its low half.
        let low = .definitionOf(def.a)
        if low and
           low.op == .Truncate and
           low.a == value and
           def.type == .I32 and
           not (low.flags & .MemA)
        {
            var half = FlatRange{0, Swag.U64.Max}
            applyCompare(def, isTrue, ref half)
            range.least = Math.max(range.least, half.least)
        }
    }

    // Does the same with comparison `compare`, of the value with a constant.
    func applyCompare(compare: *const Inst, isTrue: bool, range: *FlatRange)
    {
        let bound     = zeroExtend(compare.type, compare.imm)
        let isStrict  = compare.op == .LtU or compare.op == .LtS
        let isLoose   = compare.op == .LeU or compare.op == .LeS
        let hasSign   = compare.op == .LtS or compare.op == .LeS
        let isSwapped = (compare.flags & .Swapped) == .Swapped
        if (compare.op == .Ne and isTrue) or (compare.op == .Eq and not isTrue)
        {
            range.least = Math.max(range.least, bound == 0 ? 1_u64 : 0)
            return
        }

        if (not isStrict and not isLoose) or bound > greatestSigned(compare.type)
        {
            return
        }

        // `value < bound` and `value <= bound`, or the opposite of the reverse, give the greatest value.
        // A negative number is a large one without a sign.
        let isExcluded = isStrict == isTrue
        if isSwapped == isTrue
        {
            range.least = Math.max(range.least, bound + (isExcluded ? 1_u64 : 0))
        }
        else if not hasSign
        {
            range.most = Math.min(range.most, isExcluded and bound ? bound - 1 : bound)
        }
    }

    // Returns the greatest number of 64 bits that `value`, which the loop increases by one, can be in an
    // iteration.
    mtd greatestCounter(value: u32)->u64
    {
        let latch   = .lastOf(.count - 1)
        let compare = ref .body().insts[latch.c]
        let isLeft  = latch.a == .header
        if .header == 0 or
           .body().values[value].defs != 2 or
           .infos[value].defs != 1 or
           compare.a != value or
           compare.op != .LtU or
           compare.type != .I64 or
           (compare.flags & (.Swapped | .MemA | .MemB)) or
           isLeft == ((latch.flags & .Invert) == .Invert)
        {
            return Swag.U64.Max
        }

        // The comparison must read what the next iteration starts from.
        for i in latch.c until .body().blocks[.header + .count - 1].end where .body().insts[i].dst == value
        {
            return Swag.U64.Max
        }

        // What it is after the first iteration is below the limit.
        var limit = compare.imm
        if not (compare.flags & .ImmB)
        {
            let bound   = .body().onlyDef(compare.b)
            let isShort = bound and
                          bound.op == .ExtendU and
                          not (bound.flags & .MemA) and
                          .body().values[bound.a].type == .I32
            limit = isShort ? cast(u64, Swag.U32.Max) : Swag.U64.Max
        }

        let entry = .body().blocks[.header - 1]
        for i in entry.first until entry.end
        {
            let inst = ref .body().insts[i]
            var bits: u64
            if isAlone(inst) and inst.dst == value
            {
                let isKnown = inst.op == .Const or (inst.op == .Copy and .body().constantOf(inst.a, ref bits))
                return isKnown ? Math.max(limit, inst.op == .Const ? inst.imm : bits) : Swag.U64.Max
            }
        }

        return Swag.U64.Max
    }

    // Lets the loads run always when the iteration accesses the same place anyway.
    mtd freeLoads()
    {
        let insts = ref .body().insts
        for i in .first until cast(u32, insts.count)
        {
            let inst = insts[i]
            if .maskOf(i) == NoValue or inst.op == .Store
            {
                continue
            }

            // Only a memory access needs its condition.
            var isFree = inst.op != .Load and not (inst.flags & (.MemA | .MemB))
            for k in .first until cast(u32, insts.count) where not isFree
            {
                let other = insts[k]
                isFree = .maskOf(k) == NoValue and
                         (other.op == .Load or other.op == .Store or (other.flags & (.MemA | .MemB))) and
                         .sizeOf(other) >= .sizeOf(inst) and
                         isSame(.body().addresses[other.c], .body().addresses[inst.c])
            }

            if isFree
            {
                .masks[i - .first] = NoValue
            }
        }
    }
}
