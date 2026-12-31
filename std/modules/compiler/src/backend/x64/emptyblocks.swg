#global #[Swag.StrictSafety]
#global internal
#global namespace X64

// Leaves out the blocks that only jump to another one.
//
// Many blocks only hold copies between values that have the same place once the registers are known. A branch then
// goes straight to where such a block leads, and falls into what follows it. That can be another function: the one whose
// result this function gives, when its arguments are ready.
impl Emitter
{
    // Gives their last target to the branches of the function that was prepared.
    mtd skipEmptyBlocks()
        where ends .isSkipped
        where ends .regionSlots
    {
        const MaxSteps = 8

        .isSkipped.clear()
        let blocks  = ref .body.blocks
        var hasSome = false
        .enterRegion(NoValue)
        for i in 1 until blocks.count where .isEmptyBlock(cast(u32, i)) and not .movesAt(cast(u32, i))
        {
            if not hasSome
            {
                hasSome = true
                .isSkipped.resize(blocks.count)
            }

            .isSkipped[i] = true
        }

        .enterRegion(NoValue)

        if not hasSome
        {
            return
        }

        // A loop of such blocks is a program that waits for ever: one of them stays.
        for i in 1 until blocks.count where .isSkipped[i]
        {
            var target = cast(u32, i)
            for _ in MaxSteps where .isSkipped[target]
            {
                target = .body.insts[blocks[target].end - 1].a
            }

            .isSkipped[i] = not .isSkipped[target]
        }

        for ref block in blocks
        {
            let last = ref .body.insts[block.end - 1]
            if last.op == .Branch
            {
                last.a = .wayOf(last.a)
                last.b = .wayOf(last.b)
            }
            else if last.op == .Jump
            {
                // One through a table leads there for the other values.
                last.a = .wayOf(last.a)
            }
        }

        for ref entry in .body.tableEntries
        {
            deref entry = .wayOf(deref entry)
        }
    }

    // Finds the blocks that only jump to another function, once the frame is known.
    mtd findEndings()
        where ends .endings
    {
        .endings.clear()
        if .saved != 0 or
           .moved or
           not .allocator.regions.isEmpty() or
           not .allocator.leavings.isEmpty() or
           not .allocator.transfers.isEmpty() or
           not .allocator.moves.isEmpty()
        {
            return
        }

        for i in 1 until .body.blocks.count
        {
            let target = .endingAt(cast(u32, i))
            if target == NoValue
            {
                continue
            }

            if .endings.isEmpty()
            {
                reset(ref .endings, .body.blocks.count, NoValue)
            }

            .endings[i] = target
        }

        // A table holds places of this function.
        for block in .body.tableEntries where not .endings.isEmpty()
        {
            .endings[block] = NoValue
        }
    }

    // Returns the function that a jump to `block` can go to instead, or [[Compiler.NoValue]].
    mtd const endingOf(block: u32)->u32 => .endings.isEmpty() ? NoValue : .endings[block]

    // Returns how many blocks of the function that was prepared are left out.
    mtd const skippedCount()->u32
    {
        var count = 0_u32
        for isSkipped in .isSkipped where isSkipped
        {
            count += 1
        }

        return count
    }

    // Tells whether values of the function that was prepared have another place in a loop.
    mtd const hasRegions()->bool => not .allocator.regions.isEmpty()

    // Returns the block that is written after the current one.
    mtd const following()->u32
    {
        if .fallsInto != NoValue
        {
            return .fallsInto
        }

        let isLate = .isWrittenLate(.block)
        var next   = .block + 1
        while next < .labels.count and (.isLeftOut(next) or .isWrittenLate(next) != isLate)
        {
            next += 1
        }

        return next
    }

    // Tells whether the code goes on without block `index`: it only leads to another one, or to the epilogue.
    mtd const isLeftOut(index: u32)->bool
    {
        return .epilogue != NoLabel and .labels[index] == .epilogue or not .isSkipped.isEmpty() and .isSkipped[index] or .endingOf(index) != NoValue
    }

    // Makes what goes to the blocks that only return, and that are not written yet, go to the epilogue just written.
    mtd leaveFromReturns()
    {
        if not .allocator.regions.isEmpty() or
           not .allocator.leavings.isEmpty() or
           not .allocator.transfers.isEmpty()
        {
            return
        }

        for i in .block + #wrap 1 until cast(u32, .labels.count) where .isBareReturn(i)
        {
            .labels[i] = .epilogue
        }
    }

    // Tells whether a block writes no code before the epilogue.
    private mtd const isBareReturn(index: u32)->bool
    {
        let block = .body.blocks[index]
        let last  = ref .body.insts[block.end - 1]
        if last.op != .Return or
           .module.functions[.function].words[0] != .Void or
           .body.hasWide and
           .body.wideBlocks[index]
        {
            return false
        }

        if last.a != NoValue
        {
            let result = isFloat(.typeOf(last.a)) ? Xmm0 : Rax
            if .body.values[last.a].remat or .allocator.places[last.a] != result
            {
                return false
            }
        }

        return .writesNothing(ref block)
    }

    // Returns the function that block `index` jumps to when it does nothing else.
    private mtd const endingAt(index: u32)->u32
    {
        let block = .body.blocks[index]
        let last  = ref .body.insts[block.end - 1]
        if last.op != .Return or
           last.form != .Last or
           .body.hasWide and
           .body.wideBlocks[index]
        {
            return NoValue
        }

        var at = block.end - 2
        while .body.insts[at].op == .Nop
        {
            at -= 1
        }

        let call = ref .body.insts[at]
        var cursor: ArgumentCursor
        cursor.start(ref .module.functions[call.a])
        for i in cast(u32, call.imm)
        {
            let value = .body.arguments[call.b + i]
            let reg   = cursor.next(ref .abi, .typeOf(value))
            if .body.values[value].remat or .allocator.places[value] != reg
            {
                return NoValue
            }
        }

        // What comes before the call writes nothing either.
        let before = Block{first: block.first, end: at + 1}
        return .writesNothing(ref before) ? call.a : NoValue
    }

    private mtd const wayOf(block: u32)->u32
    {
        var target = block
        while .isSkipped[target]
        {
            target = .body.insts[.body.blocks[target].end - 1].a
        }

        return target
    }

    // Tells whether a block writes no code before its jump.
    private mtd isEmptyBlock(index: u32)->bool
    {
        let block = .body.blocks[index]
        let last  = ref .body.insts[block.end - 1]
        if last.op != .Jump or last.form == .Table or last.a == index
        {
            return false
        }

        // A value can have another place in a loop.
        .enterRegion(index)
        return .writesNothing(ref block)
    }

    // Tells whether a value moves between two places at the start or at the end of block `index`, or on the way to it.
    private mtd const movesAt(index: u32)->bool
    {
        if not .allocator.transfers.isEmpty() and .allocator.transferOf[index] != NoValue
        {
            return true
        }

        if .allocator.leavings.isEmpty()
        {
            return false
        }

        if .allocator.leavingOf[index] != NoValue
        {
            return true
        }

        for ref leaving in .allocator.leavings where leaving.target == index
        {
            return true
        }

        return false
    }

    // Tells whether the instructions of a block before its last one write no code.
    private mtd const writesNothing(block: *const Block)->bool
    {
        for i in block.first until block.end - 1
        {
            let inst = ref .body.insts[i]
            if inst.dst != NoValue and .body.values[inst.dst].remat
            {
                // It is written where it is read.
                continue
            }

            if inst.op == .Nop ? inst.flags & .Vector != .Zero
               : inst.op != .Copy or
                 .body.values[inst.a].remat or
                 .allocator.places[inst.dst] != .allocator.places[inst.a]
            {
                return false
            }
        }

        return true
    }
}
