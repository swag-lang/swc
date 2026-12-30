#global internal
#global namespace X64

using Core

// Writes the body of small loops several times, to count and to test only once for all of them.
//
// The optimizer already wrote out the loops of a few turns, with [[Compiler.LoopUnroller]]. This is for the
// ones that stay loops and that the vectorizer left as they are, when their number of turns is a constant
// that the number of copies divides: the only exit is then the test of the last copy. The counter keeps the
// value it has at the start of the first copy. The other ones add their distance to the addresses that use
// it, and to a value of their own when something else reads it.
//
// A value that each turn changes to `s * a + c` does not go from copy to copy: each one computes it from what the first
// copy starts with, with constants of its own, so that none waits for the one before.
struct Unroller
{
    private
    {
        target:    maybe *Body
        insts:     Array!{Inst}
        blocks:    Array!{Block}
        places:    Array!{u32}     // New index of each block of the body
        moved:     Array!{u32}     // New position of each instruction
        names:     Array!{u32}     // Value that replaces each value, in the current copy
        renamed:   Array!{u32}     // Values of `names` that are not themselves
        head:      u32             // First block of the loop
        latch:     u32             // Last block, that jumps back
        counter:   u32
        growth:    u32     // Position of the instruction that changes the counter
        compare:   u32
        step:      u64
        copies:    u32
        isRead:    bool     // Something else than an address reads the counter
        isStarted: bool
        scaled:    u32     // Product of the counter used only in addresses
        stride:    s64     // Bytes between successive products
        sequences: Array!{Sequence}
    }
}

// Holds a value that each turn of a loop multiplies by a constant, then adds another one to.
private struct Sequence
{
    value:   u32
    product: u32     // Positions of the multiplication, of the sum, and of what gives it to `value`
    sum:     u32
    change:  u32
    factor:  u64     // Constants of the current copy
    term:    u64
    stepFactor, stepTerm: u64     // Advance between copies, possibly two steps of the sequence
}

private const NoCopy = Swag.U32.Max

// Computes the constants of the next copy.
private func advance(item: *Sequence, factor, term: u64, type: IrType)
{
    item.factor = cast #bit(u64, signExtend(type, item.factor * #wrap factor))
    item.term   = cast #bit(u64, signExtend(type, item.term * #wrap factor + #wrap term))
}

impl Unroller
{
    mtd run(body: *Body)
        where .blocks keeps body
        where .insts keeps body
        where .target keeps body
        where ends .blocks
        where ends .insts
        where ends .moved
        where ends .names
        where ends .places
    {
        .target    = body
        .isStarted = false
        var from = 0_u32
        var next = 0_u32
        while next < body.blocks.count
        {
            let last = next
            next += 1
            if not .findLoop(last) or .head < from
            {
                continue
            }

            if not .isStarted
            {
                .start()
            }

            for i in from until .head
            {
                .copyBlock(i)
            }

            .writeLoop()
            from = next
        }

        if .isStarted
        {
            for i in from until cast(u32, body.blocks.count)
            {
                .copyBlock(i)
            }

            .finish()
        }
    }
}

// Analysis.
private impl Unroller
{
    #[Swag.Inline]
    mtd body()->*Body => unwrap .target

    // Tells whether `block` ends a loop to unroll.
    mtd findLoop(block: u32)->bool
    {
        const MaxBlocks = 6_u32

        let last = ref .body().insts[.body().blocks[block].end - 1]
        if last.op != .Branch or
           not (last.flags & .Fused) or
           last.a > block or
           (last.b != block + 1 and last.b >= last.a) or
           block - last.a >= MaxBlocks
        {
            return false
        }

        .head    = last.a
        .latch   = block
        .compare = last.c
        return .findCounter() and .checkBody() and .checkEntry()
    }

    // Finds what counts the turns, from the test at the end.
    mtd findCounter()->bool
    {
        let test = ref .body().insts[.compare]
        if (test.type != .I32 and test.type != .I64) or
           test.flags & (.MemA | .MemB | .Swapped) or
           not (test.flags & .ImmB)
        {
            return false
        }

        switch test.op
        {
        case .LtU, .LtS, .Ne: break
        default: return false
        }

        .counter = test.a
        let info = ref .body().values[.counter]
        if info.isParam or (info.defs != 2 and info.defs != 3) or info.type != test.type
        {
            return false
        }

        let first = .body().blocks[.latch].first
        for i in first until .compare
        {
            let inst = ref .body().insts[i]
            if inst.dst == .counter
            {
                .growth = i
                .step   = inst.imm
                return inst.op == .Add and
                       inst.form == .None and
                       inst.a == .counter and
                       inst.type == test.type and
                       (inst.flags & .ImmB) and
                       .step - #wrap 1 < 4096
            }
        }

        return false
    }

    // Tells whether the blocks of the loop only leave it at its end, and are small enough.
    mtd checkBody()->bool
    {
        const MaxSize = 40_u32

        .isRead = false
        var count = 0_u32
        let body  = .body()
        for i in body.blocks[.head].first until body.blocks[.latch].end
        {
            let inst = ref body.insts[i]
            if inst.op == .Nop or inst.op == .Vector
            {
                if inst.op == .Vector or (inst.flags & .Vector)
                {
                    return false
                }

                continue
            }

            if (inst.op == .Jump or inst.op == .Branch) and i != body.blocks[.latch].end - 1
            {
                if not .isForward(inst.a, i) or (inst.op == .Branch and not .isForward(inst.b, i))
                {
                    return false
                }
            }
            else if inst.op != .Load and
                    inst.op != .Store and
                    inst.op != .Branch and
                    not (traits(inst.op) & .Pure)
            {
                return false
            }

            if not (inst.flags & .Fused) or inst.op == .Select or inst.op == .Branch
            {
                count += 1
            }

            if i != .compare and i != .growth and not .checkCounter(inst, i)
            {
                return false
            }
        }

        // Moving through a long loop costs more than its test.
        .copies = count <= MaxSize / 4 ? 4 : 2
        return count <= MaxSize / 2
    }

    // Tells whether `block` is in the loop, after the instruction at `at`.
    mtd isForward(block, at: u32)->bool
    {
        return block <= .latch and .body().blocks[block].first > at and block > .head
    }

    // Tells whether `inst` reads the counter in a way that can be written again at a distance.
    mtd checkCounter(inst: *const Inst, at: u32)->bool
    {
        const MaxOffset = 1_s64 << 30

        if inst.dst == .counter
        {
            return false
        }

        // The branch at the end reads what its comparison does.
        if at == .body().blocks[.latch].end - 1
        {
            return true
        }

        var uses: UseList
        .body().collectUses(inst, ref uses)
        var count = 0_u32
        for i in uses.count
        {
            count += uses.items[i] == .counter ? 1 : 0
        }

        if not count
        {
            return true
        }

        if at > .growth
        {
            return false
        }

        // A test or a selection holds its comparison, seen on its own.
        let index = .addressIn(inst)
        if index != NoValue
        {
            let address = .body().addresses[index]
            if address.disp > MaxOffset or address.disp < -MaxOffset
            {
                return false
            }

            count -= address.index == .counter ? 1 : 0
            count -= address.kind == .Value and address.base == .counter ? 1 : 0
        }

        .isRead = .isRead or count != 0
        return true
    }

    // Finds the values that turn after turn become `s * a + c`, in the first block.
    mtd findSequences()
    {
        let body  = .body()
        let first = body.blocks[.head].first
        let end   = body.blocks[.head].end
        .sequences.clear()
        for i in first until end
        {
            let product = ref body.insts[i]
            if product.op != .Mul or
               product.flags != .ImmB or
               product.form != .None or
               (product.type != .I32 and product.type != .I64) or
               body.values[product.dst].uses != 1
            {
                continue
            }

            // The sum changes the value itself, or a copy does.
            var change = .findOnly(product.a)
            if change == NoCopy or change <= i or change >= end
            {
                continue
            }

            var sum = change
            if body.insts[change].op == .Copy
            {
                sum = .findOnly(body.insts[change].a)
                if sum == NoCopy or sum <= i or sum >= change
                {
                    continue
                }
            }

            let add = ref body.insts[sum]
            if add.op != .Add or
               add.flags != .ImmB or
               add.form != .None or
               add.type != product.type or
               .findOnly(product.dst) != i
            {
                continue
            }

            let item = Sequence{product.a, i, sum, change, product.imm, add.imm, product.imm, add.imm}
            if add.a != product.dst
            {
                .addPair(item, add.type)
            }
            else if .fitsCopies(item, add.type)
            {
                .sequences.add(item)
            }
        }
    }

    // One turn can take two successive numbers. Compute both from the same
    // starting value, advancing each by two steps on the following copies.
    mtd addPair(item: Sequence, type: IrType)
    {
        let body = .body()
        let at   = .findOnly(body.insts[item.sum].a)
        if at <= item.product or at >= item.sum
        {
            return
        }

        let product = ref body.insts[at]
        if product.op != .Mul or
           product.flags != .ImmB or
           product.form != .None or
           product.type != type or
           body.values[product.dst].uses != 1
        {
            return
        }

        let middle = .findOnly(product.a)
        if middle <= item.product or middle >= at
        {
            return
        }

        let add = ref body.insts[middle]
        if add.op != .Add or
           add.flags != .ImmB or
           add.form != .None or
           add.type != type or
           add.a != body.insts[item.product].dst
        {
            return
        }

        // For y = a*x + b and z = c*y + d, the next y is
        // a*c*y + a*d + b. The next z is a*c*z + c*b + d.
        var last = item
        last.product = at
        last.term    = add.imm
        advance(ref last, product.imm, item.term, type)
        last.stepFactor = last.factor
        last.stepTerm   = last.term

        var first = item
        first.sum        = middle
        first.change     = NoCopy
        first.term       = add.imm
        first.stepFactor = last.factor
        first.stepTerm   = cast #bit(u64, signExtend(type, item.factor * #wrap item.term + #wrap add.imm))
        if .fitsCopies(first, type) and .fitsCopies(last, type)
        {
            .sequences.add(first)
            .sequences.add(last)
        }
        else if fits32(cast #bit(s64, last.factor)) and fits32(cast #bit(s64, last.term))
        {
            // The higher powers need a register. Keep the state moving
            // from copy to copy but start both products of a copy together.
            last.change     = NoCopy
            last.stepFactor = 1
            last.stepTerm   = 0
            .sequences.add(last)
        }
    }

    // Returns the only instruction of the loop that writes `value`, or `NoCopy`.
    mtd findOnly(value: u32)->u32
    {
        let body  = .body()
        var found = NoCopy
        for i in body.blocks[.head].first until body.blocks[.latch].end where body.insts[i].dst == value and body.insts[i].op != .Nop
        {
            if found != NoCopy
            {
                return NoCopy
            }

            found = i
        }

        return found
    }

    // Tells whether the instructions can hold the constants of every copy.
    mtd fitsCopies(sequence: Sequence, type: IrType)->bool
    {
        if type == .I32
        {
            return true
        }

        var item = sequence
        for _ in .copies
        {
            if not fits32(cast #bit(s64, item.factor)) or not fits32(cast #bit(s64, item.term))
            {
                return false
            }

            advance(ref item, sequence.stepFactor, sequence.stepTerm, type)
        }

        return true
    }

    // Returns the address `inst` reads or writes, if any.
    mtd addressIn(inst: *const Inst)->u32
    {
        switch inst.op
        {
        case .Load, .Store, .SlotAddress: return inst.c
        case .Branch, .Select: return NoValue
        default: return inst.flags & (.MemA | .MemB) ? inst.c : NoValue
        }
    }

    // A guarded loop and its fast copy may share an initial counter and a common exit before the copy.
    // Accept the constant one block earlier only if the guard is the sole way in and the entry preserves it.
    mtd guardOf(entry: u32)->u32
    {
        if not entry or .findOnly(.counter) != .growth
        {
            return NoCopy
        }

        let body = .body()
        for i in body.blocks[entry].first until body.blocks[entry].end where body.insts[i].dst == .counter
        {
            return NoCopy
        }

        var guard = NoCopy
        for i in cast(u32, body.blocks.count)
        {
            let last = ref body.insts[body.blocks[i].end - 1]
            if last.op == .Jump and last.a == entry
            {
                return NoCopy
            }

            if last.op == .Branch and (last.a == entry or last.b == entry)
            {
                if guard != NoCopy
                {
                    return NoCopy
                }

                guard = i
            }
        }

        return guard
    }

    // Tells whether the counter starts from a constant each time, and how many times the loop turns.
    mtd checkEntry()->bool
    {
        const MinTurns = 4_u64     // Of the new loop

        let body  = .body()
        var entry = NoCopy
        for i in cast(u32, body.blocks.count) where i < .head or i > .latch
        {
            let last  = ref body.insts[body.blocks[i].end - 1]
            let toOne = (last.op == .Jump or last.op == .Branch) and last.a >= .head and last.a <= .latch
            let toTwo = last.op == .Branch and last.b >= .head and last.b <= .latch
            if not toOne and not toTwo
            {
                continue
            }

            // Nothing else than one block enters, by the start.
            if entry != NoCopy or (toOne and last.a != .head) or (toTwo and last.b != .head)
            {
                return false
            }

            entry = i
        }

        if entry != NoCopy and body.values[.counter].defs == 3
        {
            entry = .guardOf(entry)
        }

        if entry == NoCopy
        {
            return false
        }

        var i = body.blocks[entry].end
        while i > body.blocks[entry].first
        {
            i -= 1
            let inst = ref body.insts[i]
            if inst.dst != .counter
            {
                continue
            }

            if inst.op != .Const
            {
                return false
            }

            let test  = ref body.insts[.compare]
            let first = zeroExtend(inst.type, inst.imm)
            let end   = zeroExtend(test.type, test.imm)
            if end > cast(u64, Swag.S32.Max / 2) or
               first >= end or
               (test.op == .Ne and (end - first) % .step)
            {
                return false
            }

            let turns = (end - first + .step - 1) / .step
            if turns % .copies
            {
                .copies = 2
            }

            return turns % .copies == 0 and turns >= MinTurns * .copies
        }

        return false
    }
}

// The new code.
private impl Unroller
{
    mtd start()
    {
        let body = .body()
        .isStarted = true
        .insts.clear()
        .blocks.clear()
        .places.clear()
        .places.resize(body.blocks.count)
        .moved.clear()
        .moved.resize(body.insts.count)
        .names.clear()
        .names.resize(body.values.count)
        .renamed.clear()
        for i in cast(u32, body.values.count)
        {
            .names[i] = i
        }
    }

    // Copies a block outside of the loops to unroll.
    mtd copyBlock(index: u32)
    {
        .places[index] = cast(u32, .blocks.count)
        let source = .body().blocks[index]
        let base   = cast(u32, .insts.count)
        for i in source.first until source.end
        {
            .moved[i] = base + (i - source.first)
            .insts.add(.body().insts[i])
            .moveFused(source.first, base)
        }

        .addBlock(source, base)
    }

    mtd addBlock(source: Block, first: u32)
    {
        var block = source
        block.first = first
        block.end   = cast(u32, .insts.count)
        .blocks.add(block)
    }

    // Makes the last instruction, copied from one after `first` to one after `base`, find its comparison.
    mtd moveFused(first, base: u32)
    {
        let inst = ref .insts[.insts.count - 1]
        if (inst.op == .Branch or inst.op == .Select) and (inst.flags & .Fused)
        {
            inst.c = base + (inst.c - first)
        }
    }

    // Share one product across copies when the address scale alone cannot hold the size of an element.
    // The first block runs on every path. Only a full-width product can move past the addition of the distance.
    mtd findScale()
    {
        .scaled = NoValue

        // Saving a single product rarely pays for keeping it live across a larger body.
        if .copies == 2
        {
            return
        }

        let body = .body()
        let head = body.blocks[.head]
        for i in head.first until head.end
        {
            let inst = ref body.insts[i]
            if (inst.op != .Shl and inst.op != .Mul) or
               inst.a != .counter or
               inst.type != .I64 or
               inst.form != .None or
               inst.flags != .ImmB or
               inst.dst == NoValue or
               body.values[inst.dst].defs != 1 or
               body.values[inst.dst].isParam
            {
                continue
            }

            if not inst.imm or inst.imm > (inst.op == .Shl ? 12 : 4096)
            {
                continue
            }

            let uses  = body.values[inst.dst].uses
            var count = 0_u32
            for j in i + 1 until body.blocks[.latch].end
            {
                let read = ref body.insts[j]
                if read.op != .Load and read.op != .Store
                {
                    continue
                }

                let address = body.addresses[read.c]
                if address.disp < -(1_s64 << 30) or address.disp > 1_s64 << 30
                {
                    continue
                }

                count += address.index == inst.dst ? 1 : 0
                count += address.kind == .Value and address.base == inst.dst ? 1 : 0
            }

            if uses and uses == count
            {
                .scaled = inst.dst
                .stride = cast(s64, inst.op == .Shl ? 1_u64 << inst.imm : inst.imm)
                return
            }
        }
    }

    mtd writeLoop()
    {
        let body = .body()
        .findSequences()
        .findScale()
        for i in body.blocks[.head].first until body.blocks[.latch].end
        {
            .count(ref body.insts[i], isAdded: false)
        }

        let start = cast(u32, .blocks.count)
        for copy in .copies
        {
            let place = cast(u32, .blocks.count)
            let name  = .nameCounter(copy)
            for index in .head to .latch
            {
                let source = body.blocks[index]
                let isHead = index == .head
                var first  = cast(u32, .insts.count)
                let begin  = first
                if isHead and name != .counter
                {
                    let type = body.values[.counter].type
                    .insts.add(Inst{op: .Add, type: type, flags: .ImmB, dst: name, a: .counter, b: NoValue, c: NoValue, imm: .step * copy})
                    .countLast()
                    first += 1
                }

                .copyBody(source, first, copy, place)
                .addBlock(source, begin)
            }

            .names[.counter] = .counter
            if copy == 0
            {
                for index in .head to .latch
                {
                    .places[index] = place + (index - .head)
                }
            }
        }

        for ref item in .sequences
        {
            .names[item.value] = item.value
        }

        // The last copy goes back to the first one, or to what follows as its block says.
        .insts[.insts.count - 1].a = start | InLoop
    }

    // Chooses the value that is the counter in `copy`.
    mtd nameCounter(copy: u32)->u32
    {
        if not copy or not .isRead
        {
            return .counter
        }

        let name = .body().addTemporary(.body().values[.counter].type)
        .names.add(name)
        .names[.counter] = name
        return name
    }

    // Copies the instructions of block `source`, as a part of copy `copy` that starts at block `place`.
    mtd copyBody(source: Block, base, copy, place: u32)
    {
        let body   = .body()
        let isLast = copy == .copies - 1
        if not isLast
        {
            .renameLocals(source)
        }

        for i in source.first until source.end
        {
            var inst = body.insts[i]
            .moved[i] = base + (i - source.first)
            let isEnd = i == body.blocks[.latch].end - 1
            if copy and inst.dst != NoValue and inst.dst == .scaled
            {
                inst = Inst{op: .Nop, dst: NoValue}
            }
            else if i == .growth or i == .compare or isEnd
            {
                if not isLast
                {
                    inst = isEnd ? Inst{op: .Jump, dst: NoValue, a: (place + .latch - .head + 1) | InLoop} : Inst{op: .Nop, dst: NoValue}
                }
                else if i == .growth
                {
                    inst.imm = .step * .copies
                }
            }
            else
            {
                .rename(ref inst, copy)
                .followSequences(ref inst, i, isLast)
                if inst.op == .Jump or inst.op == .Branch
                {
                    inst.a = (place + inst.a - .head) | InLoop
                }

                if inst.op == .Branch
                {
                    inst.b = (place + inst.b - .head) | InLoop
                }
            }

            .insts.add(inst)
            .moveFused(source.first, base)
            .countLast()
        }

        for value in .renamed
        {
            .names[value] = value
        }

        .renamed.clear()
    }

    // Makes `inst`, copied from position `at`, compute its sequence from the start of the first copy.
    mtd followSequences(inst: *Inst, at: u32, isLast: bool)
    {
        let body = .body()
        for ref item in .sequences
        {
            if at == item.product
            {
                inst.a   = item.value
                inst.imm = item.factor
            }

            if at == item.sum
            {
                inst.imm = item.term
                advance(item, item.stepFactor, item.stepTerm, inst.type)
            }

            if at == item.change
            {
                // The next copy reads this value until its own change.
                inst.dst = isLast ? item.value : body.addTemporary(body.values[item.value].type)
                if not isLast
                {
                    .names.add(inst.dst)
                }

                .names[item.value] = inst.dst
            }
        }
    }

    // Gives a name of its own to each value that only the instructions of `source` after it read.
    mtd renameLocals(source: Block)
    {
        let body = .body()
        for i in source.first until source.end
        {
            let inst = ref body.insts[i]
            if inst.dst == NoValue or inst.dst == .counter or inst.dst == .scaled or inst.op == .Nop
            {
                continue
            }

            // The counts no longer hold the uses of the loop, so that the ones left are outside.
            let info = body.values[inst.dst]
            if info.defs or info.uses or info.isParam or .isReadOutside(inst.dst, source, i)
            {
                continue
            }

            let name = body.addTemporary(info.type)
            .names.add(name)
            .names[inst.dst] = name
            .renamed.add(inst.dst)
        }
    }

    // Tells whether the loop reads or writes `value`, that the instruction at `at` writes, elsewhere than
    // after it in block `source`.
    mtd isReadOutside(value: u32, source: Block, at: u32)->bool
    {
        let body = .body()
        for i in body.blocks[.head].first until body.blocks[.latch].end
        {
            let inst = ref body.insts[i]
            if i != at and inst.dst == value and inst.op != .Nop
            {
                return true
            }

            if i > at and i < source.end
            {
                continue
            }

            var uses: UseList
            body.collectUses(inst, ref uses)
            for k in uses.count
            {
                if uses.items[k] == value
                {
                    return true
                }
            }
        }

        return false
    }

    // Makes `inst` read and write the values of `copy`.
    mtd rename(inst: *Inst, copy: u32)
    {
        if inst.op == .Nop or inst.op == .Jump
        {
            return
        }

        inst.dst = .nameOf(inst.dst)
        if traits(inst.op) & .Address and inst.op != .SlotAddress
        {
            return
        }

        let index = .addressIn(inst)
        if index != NoValue
        {
            var address  = .body().addresses[index]
            let distance = cast(s64, .step * copy)
            if address.index == .counter
            {
                address.disp += distance << address.scale
            }
            else
            {
                address.index = .nameOf(address.index)
                if .scaled != NoValue and address.index == .scaled
                {
                    address.disp += (distance * .stride) << address.scale
                }
            }

            if address.kind == .Value
            {
                if address.base == .counter
                {
                    address.disp += distance
                }
                else
                {
                    address.base = .nameOf(address.base)
                    if .scaled != NoValue and address.base == .scaled
                    {
                        address.disp += distance * .stride
                    }
                }
            }

            inst.c = .body().addAddress(address)
        }
        else if not (inst.flags & .Fused) or (traits(inst.op) & .Compare)
        {
            inst.c = .nameOf(inst.c)
        }

        switch inst.op
        {
        case .Branch, .SlotAddress, .Load:
            break

        case .Store:
            inst.b = .nameOf(inst.b)

        default:
            inst.a = .nameOf(inst.a)
            inst.b = .nameOf(inst.b)
        }
    }

    mtd nameOf(value: u32)->u32 => value == NoValue ? value : .names[value]

    // Counts the last instruction, and notes where it is.
    mtd countLast()
    {
        let inst = ref .insts[.insts.count - 1]
        .count(inst, isAdded: true)
        if inst.dst != NoValue
        {
            // The positions of the other ones are the old ones until the end.
            .body().values[inst.dst].lastDef = cast(u32, .insts.count) | InLoop
        }
    }

    // Adds what `inst` reads and writes to the counts of the values, or takes it away.
    mtd count(inst: *const Inst, isAdded: bool)
    {
        let body = .body()
        let one  = isAdded ? 1_u32 : Swag.U32.Max
        if inst.dst != NoValue
        {
            body.values[inst.dst].defs += #wrap one
        }

        // A comparison in a test counts with it.
        if (inst.flags & .Fused) and inst.op != .Branch and inst.op != .Select
        {
            return
        }

        if inst.op == .Branch or inst.op == .Select
        {
            var part = deref inst
            part.flags &= ~.Fused
            if inst.flags & .Fused
            {
                part.c = NoValue
                var uses: UseList
                body.collectUses(isAdded ? ref .insts[inst.c] : ref body.insts[inst.c], ref uses)
                .addUses(uses, one)
            }

            var uses: UseList
            body.collectUses(ref part, ref uses)
            .addUses(uses, one)
            return
        }

        var uses: UseList
        body.collectUses(inst, ref uses)
        .addUses(uses, one)
    }

    mtd addUses(uses: UseList, one: u32)
    {
        for i in uses.count
        {
            .body().values[uses.items[i]].uses += #wrap one
        }
    }

    // Gives the new code to the body.
    mtd finish()
    {
        let body = .body()
        for block in .blocks
        {
            let last = ref .insts[block.end - 1]
            if last.op == .Jump or last.op == .Branch
            {
                last.a = .finalTarget(last.a)
            }

            if last.op == .Branch
            {
                last.b = .finalTarget(last.b)
            }
        }

        for ref info in body.values where info.lastDef != 0
        {
            if info.lastDef & InLoop
            {
                info.lastDef &= ~InLoop
            }
            else
            {
                // A value that nothing computes any more can still name an instruction that is gone.
                info.lastDef = info.lastDef <= .moved.count ? .moved[info.lastDef - 1] + 1 : 0
            }
        }

        let oldInsts  = #move body.insts
        let oldBlocks = #move body.blocks
        body.insts  = #move .insts
        body.blocks = #move .blocks
        .insts      = #move oldInsts
        .blocks     = #move oldBlocks
    }

    mtd finalTarget(target: u32)->u32 => (target & InLoop) ? target & ~InLoop : .places[target]
}

// Marks an index of the new code.
private const InLoop = 0x8000_0000_u32
