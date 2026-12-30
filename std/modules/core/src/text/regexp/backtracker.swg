#global #[Swag.StrictSafety]
#global namespace Parser.Regex
#global internal

// One capture slot as it was before a branch changed it.
//
// A branch that fails has to leave the slots the way it found them. Writing them down as they
// change, rather than restoring them on the way out of a call, is what lets the search follow a
// pattern without branches — most of them — without recursing at all.
struct TrailEntry
{
    slot:  u32     // The slot that was written.
    value: u64     // What it held before.
}

// One branch of the pattern that has not been tried yet.
struct ChoicePoint
{
    pc:   u32     // Where that branch starts.
    pos:  u64     // The offset it starts at.
    mark: u64     // How much of the trail to undo before taking it.
}

// The engine for the one construct an automaton cannot express: a backreference.
//
// A backreference makes the language non-regular — what it matches depends on what a group
// matched earlier — so no automaton can decide it, and this engine explores the branches one
// after another instead of all at once. It is used for nothing else, and a step budget keeps
// a pathological pattern from running away with the process.
struct Backtracker
{
    trail:         Array!{TrailEntry}      // Slots to put back when a branch fails.
    trailTop:      u64                     // How much of it is in use.
    choices:       Array!{ChoicePoint}     // Branches left to try.
    choicesTop:    u64                     // How many of them there are.
    slots:         Array!{u64}             // Capture slots, then loop slots, of the branch being explored, then of the match.
    budget:        u64                     // Steps left before the search gives up.
    stackEntries:  u64                     // Most live entries allowed in each work stack.
    untilCheck:    u64                     // Work units before the next task cancellation check.
    limit:         u64                     // Offset the search may not read past.
    ignoreCase:    bool                    // Whether a backreference compares without case.
    exhausted:     bool                    // Whether the budget ran out, so a refusal is not an answer.
    interruptible: bool                    // Whether to check task cancellation and count auxiliary work.
    cancelled:     bool                    // Whether the current search observed cancellation.
    wholeSubject:  bool                    // Whether only a match ending at 'limit' counts.
}

// How many instruction steps one search may take. A backreference pattern can be exponential
// in the length of the subject, and an interactive caller must still get an answer.
const BacktrackBudget = 20_000_000_u64

impl Backtracker
{
    // Runs the pattern from one offset, or from every offset when the search is unanchored.
    //
    // The budget bounds how far the branches are explored. A caller that has another engine to
    // fall back on passes a small one and treats a refusal as "ask the other engine"; the
    // default is large enough that only a genuinely pathological pattern reaches it.
    mtd run(program: *const Program,
            hay:          [..] const u8,
            start:        u64,
            limit:        u64,
            anchored:     bool,
            wholeSubject: bool,
            budget        = BacktrackBudget,
            stackEntries  = Swag.U64.Max,
            interruptible = false)->bool
        where ends .slots
        where ends .choices
        where ends .trail
    {
        let slotCount = program.slotCount + program.loopSlotCount
        .slots.resize(slotCount)
        .budget        = budget
        .stackEntries  = stackEntries
        .untilCheck    = 0
        .exhausted     = false
        .interruptible = interruptible
        .cancelled     = false
        .limit         = limit
        .ignoreCase    = program.ignoreCase
        .wholeSubject  = wholeSubject

        var pos = start
        for
        {
            if .interruptible and not .spendSteps(slotCount)
            {
                return false
            }

            .slots.fill(NoSlot)
            .trailTop   = 0
            .choicesTop = 0
            if .step(program, hay, program.start, pos)
            {
                return true
            }

            if .exhausted or .cancelled or anchored or pos >= limit
            {
                return false
            }

            // The next attempt starts at the next scalar value: a match never starts inside
            // the encoding of one.
            pos += 1
            while pos < limit and (hay[pos] & 0xC0) == 0x80
            {
                if .interruptible and not .spendSteps()
                {
                    return false
                }

                pos += 1
            }
        }

        return false
    }

    // Explores the branches of the pattern, in the order it prefers them.
    //
    // Nothing recurses and nothing is pushed through a container. A branch writes the side that
    // is not taken into its stack, with the offset and the point of the trail it has to come
    // back to; a step that fails takes the last one back. That matters because a repetition is
    // a branch per byte: both the call and the container access would be paid once per byte a
    // greedy repetition consumes.
    mtd step(program: *const Program, hay: [..] const u8, startPc: u32, startPos: u64)->bool
        where ends .choices
        where ends .trail
    {
        // The program and the capture slots are read once per instruction, so they are read
        // through slices: an indexed container access is a call, and this loop turns once per
        // instruction of the pattern for every byte of the span.
        let instructions = program.insts.toSlice()
        let byteSets     = program.byteSets.toSlice()
        let slots        = .slots.toSlice()
        let slotCount    = slots.count

        var pc  = startPc
        var pos = startPos

        for
        {
            if not .spendSteps()
            {
                return false
            }

            let instruction = ref instructions[pc]
            var failed      = false
            switch instruction.kind
            {
            case .ByteRange:
                if pos >= .limit or hay[pos] < instruction.lo or hay[pos] > instruction.hi
                {
                    failed = true
                }
                else
                {
                    pc  = instruction.next
                    pos += 1
                }

            case .ByteSet:
                if pos >= .limit or not byteSets[instruction.slot].contains(hay[pos])
                {
                    failed = true
                }
                else
                {
                    pc  = instruction.next
                    pos += 1
                }

            case .Save:
                if not .saveSlot(instruction.slot, pos)
                {
                    return false
                }

                pc = instruction.next

            case .Assert:
                if not assertionHolds(instruction.assertion, hay, pos)
                {
                    failed = true
                }
                else
                {
                    pc = instruction.next
                }

            case .Split:
                if instruction.slot != 0
                {
                    // A turn that matched nothing is the last one: another would do the same.
                    if slots[instruction.slot] == pos
                    {
                        pc = instruction.lo != 0 ? instruction.next : instruction.alt
                        break
                    }

                    if not .saveSlot(instruction.slot, pos)
                    {
                        return false
                    }
                }

                if .choicesTop >= .stackEntries
                {
                    .exhausted = true
                    return false
                }

                if .choicesTop >= .choices.count
                {
                    me.growChoices()
                }

                let choice = ref .choices[.choicesTop]
                choice.pc   = instruction.alt
                choice.pos  = pos
                choice.mark = .trailTop
                .choicesTop += 1
                pc          = instruction.next

            case .Backref:
                let opening = 2 * cast(u64, instruction.slot)
                let closing = opening + 1
                if closing >= slotCount
                {
                    failed = true
                }
                else if slots[opening] == NoSlot or slots[closing] == NoSlot
                {
                    // A group that did not take part in the match stands for the empty string,
                    // so a reference to a group behind a `{0}` or an unused branch still matches.
                    pc = instruction.next
                }
                else
                {
                    let referenced   = hay[slots[opening] until slots[closing]]
                    let matchedBytes = .matchReference(hay, referenced, pos)
                    if matchedBytes == NoSlot
                    {
                        failed = true
                    }
                    else
                    {
                        pos += matchedBytes
                        pc  = instruction.next
                    }
                }

            case .Match:
                if not .wholeSubject or pos == .limit
                {
                    return true
                }

                failed = true
            }

            if failed
            {
                if .choicesTop == 0
                {
                    return false
                }

                .choicesTop -= 1
                let choice = ref .choices[.choicesTop]
                if not .unwind(choice.mark)
                {
                    return false
                }

                pc  = choice.pc
                pos = choice.pos
            }
        }

        return false
    }

    #[Swag.Inline]
    mtd spendSteps(count = 1_u64)->bool
    {
        if .interruptible
        {
            if count >= .untilCheck
            {
                if Swag.isCancelled()
                {
                    .cancelled = true
                    return false
                }

                .untilCheck = 1024
            }

            .untilCheck -= Math.min(count, .untilCheck)
        }

        if .budget < count
        {
            .exhausted = true
            return false
        }

        .budget -= count
        return true
    }

    // Writes one slot, and notes what it held for a branch that fails.
    #[Swag.Inline]
    mtd saveSlot(slot: u32, value: u64)->bool
        where ends .trail
    {
        if .trailTop >= .stackEntries
        {
            .exhausted = true
            return false
        }

        if .trailTop >= .trail.count
        {
            me.growTrail()
        }

        let entry = ref .trail[.trailTop]
        entry.slot   = slot
        entry.value  = .slots[slot]
        .trailTop    += 1
        .slots[slot] = value
        return true
    }

    // Both stacks grow by doubling, and only when a pattern actually needs the room.
    mtd growTrail()
        where ends .trail
    {
        let capacity = .trail.count == 0 ? 64 : .trail.count * 2
        .trail.resize(Math.min(capacity, .stackEntries))
    }

    mtd growChoices()
        where ends .choices
    {
        let capacity = .choices.count == 0 ? 64 : .choices.count * 2
        .choices.resize(Math.min(capacity, .stackEntries))
    }

    // Puts the capture slots back the way they were before a branch was tried.
    mtd unwind(mark: u64)->bool
    {
        while .trailTop > mark
        {
            if .interruptible and not .spendSteps()
            {
                return false
            }

            .trailTop -= 1
            let entry = ref .trail[.trailTop]
            .slots[entry.slot] = entry.value
        }

        return true
    }

    // Returns how many bytes of the subject at 'pos' repeat 'referenced', or 'NoSlot' when
    // it does not appear there.
    mtd matchReference(hay: [..] const u8, referenced: [..] const u8, pos: u64)->u64
    {
        let referenceBytes = referenced.count
        if referenceBytes == 0
        {
            return 0
        }

        if not .ignoreCase
        {
            if pos + referenceBytes > .limit
            {
                return NoSlot
            }

            for i in referenceBytes
            {
                if .interruptible and not .spendSteps()
                {
                    return NoSlot
                }

                if hay[pos + i] != referenced[i]
                {
                    return NoSlot
                }
            }

            return referenceBytes
        }

        // Case-insensitively, the repeat may take a different number of bytes than the
        // capture did, because two spellings of one letter can have different encodings.
        var subjectOffset   = pos
        var referenceOffset = 0_u64
        while referenceOffset < referenceBytes
        {
            if .interruptible and not .spendSteps()
            {
                return NoSlot
            }

            if subjectOffset >= .limit
            {
                return NoSlot
            }

            let subjectRune   = Utf8.decodeRune(hay[subjectOffset until .limit])
            let referenceRune = Utf8.decodeRune(referenced[referenceOffset to])
            if Unicode.toUpper(subjectRune.c) != Unicode.toUpper(referenceRune.c)
            {
                return NoSlot
            }

            subjectOffset   += subjectRune.eat
            referenceOffset += referenceRune.eat
        }

        return subjectOffset - pos
    }
}
