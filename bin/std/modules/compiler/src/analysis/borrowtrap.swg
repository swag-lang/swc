#global internal

using Core

// Holds an address that a parameter gives, and that is in the memory of the caller when a check of the function fails.
struct TrappedWord
{
    region: u32             // Region that holds it, in the function or in its summary
    offset: u64             // Where it is there
    shown:  BorrowPlace     // The address, whose region is of the same table
}

impl TrappedWord
{
    func opEquals(me, other: TrappedWord)->bool => .region == other.region and .offset == other.offset and .shown == other.shown
}

impl BorrowAnalyzer
{
    // Keeps what the memory of the caller shows when a check can fail here. What is written later to take an address
    // back does not run then, and what handles the failure can still read it. What looks at the memory of others, and
    // keeps an address that it finds there, can read it too.
    //
    // An address that the caller gave goes in the summary. One of the variables of the function is a mistake here.
    mtd meetTrap()
    {
        .canTrap = true
        if .hasOwn
        {
            .judgeTrapped()
        }

        if not .hasLent
        {
            return
        }

        for i in .now.entries.count
        {
            let entry = .now.entries[i]
            if entry.region == RegisterRegion
            {
                break
            }

            if entry.isRange or
               entry.stride != 0 or
               entry.set <= NullPlace or
               not .isBelow(entry.region)
            {
                continue
            }

            for place in .table.placesOf(entry.set) where .isLentTo(place, entry.region)
            {
                .addTrapped({entry.region, entry.offset, place})
            }
        }
    }

    // Judges the addresses of the variables of the function that others can read when a check fails here.
    private mtd judgeTrapped()
    {
        for i in .now.entries.count
        {
            let entry = .now.entries[i]
            if entry.region == RegisterRegion
            {
                break
            }

            // Whoever handles the failure has a context of its own. What a hook puts right belongs to its value.
            if entry.isRange or
               entry.fix != NotFixed or
               .isArriving(entry.place()) or
               entry.isUnsure or
               entry.set <= NullPlace or
               entry.region == ContextRegion or
               entry.isCall and
               .table.isShared(entry.region, entry.stride) or
               not .isLasting(entry.region)
            {
                continue
            }

            for place in .table.placesOf(entry.set)
            {
                let source = .sourceOf(place.region)
                if source != NoValue and
                   .table.regions[place.region].kind != .Content and
                   not (entry.isCall and (unwrap .marks).places[source].isDropped)
                {
                    let what = entry.isCall ? "a stored call argument" : "an assignment"
                    .report(.messageOf(source, .SanityErrBorrowEscape), entry.position, source, NoValue, what)
                }
            }
        }
    }

    // Returns whether a hook still has to put right the value whose bytes are at a place.
    private mtd isArriving(place: BorrowPlace)->bool
    {
        // The hooks and their addresses come before the mark.
        const MaxDistance = 6
        let takes = ref (unwrap .marks).takes
        for i in .nextTake until takes.count
        {
            let mark = ref takes[i]
            if mark.at > .at + MaxDistance
            {
                return false
            }

            for target in .table.placesOf(.table.moved(.factOf(mark.target), mark.targetOffset))
            {
                if target.region == place.region and place.offset - #wrap target.offset < mark.size
                {
                    return true
                }
            }
        }

        return false
    }

    // Does the same for a call to a function that can fail a check, from what it was given.
    mtd callTrap(summary: *const CallSummary)
    {
        let all = unwrap .summaries
        for i in summary.trappedCount
        {
            let word   = all.trapped[summary.firstTrapped + i]
            let shown  = .table.moved(.mapped[word.shown.region], word.shown.offset, word.shown.stride)
            let target = .table.moved(.mapped[word.region], word.offset)
            if .table.placesOf(target).count != 1 or .table.placesOf(target)[0].stride != 0
            {
                continue
            }

            let holder = .table.placesOf(target)[0]
            if .table.isShared(holder.region, 0) or
               not .isOutside(holder.region) or
               .isResult(holder.region) or
               .isError(holder.region)
            {
                continue
            }

            for j in .table.placesOf(shown).count
            {
                let place  = .table.placesOf(shown)[j]
                let source = .sourceOf(place.region)
                if .isBelow(holder.region) and .isLentTo(place, holder.region)
                {
                    .addTrapped({holder.region, holder.offset, place})
                }
                else if source != NoValue and
                        .table.regions[place.region].kind != .Content and
                        not (unwrap .marks).places[source].isDropped
                {
                    let position = (unwrap .function).code[.at].position
                    .report(.messageOf(source, .SanityErrBorrowEscape), position, source, NoValue, "a stored call argument")
                }
            }
        }

        if summary.canTrap
        {
            .meetTrap()
        }
    }

    // Remembers that an address of a parameter is written in the memory of the caller, or one of a variable of the
    // function in memory that stays after it.
    mtd noteLent(region: u32, set: PlaceSet)
    {
        if not .hasOwn and .isLasting(region)
        {
            for place in .table.placesOf(set) where .sourceOf(place.region) != NoValue
            {
                .hasOwn = true
                break
            }
        }

        if .hasLent or .table.regions[.table.regions[region].root].kind != .Parameter
        {
            return
        }

        for place in .table.placesOf(set) where .isLentTo(place, region)
        {
            .hasLent = true
            break
        }
    }

    private mtd addTrapped(word: TrappedWord)
    {
        const MaxTrapped = 16
        if .trapped.count < MaxTrapped and not .trapped.contains(word)
        {
            .trapped.add(word)
        }
    }

    // Returns whether others can read a region after the function, besides what it returns or raises.
    private mtd const isLasting(region: u32)->bool => .isOutside(region) and not .isResult(region) and not .isError(region)

    // Returns whether a region is memory of the caller that a parameter leads to.
    private mtd const isBelow(region: u32)->bool
    {
        return .table.regions[.table.regions[region].root].kind == .Parameter and
               .isOutside(region) and
               not .isResult(region) and
               not .isError(region)
    }

    // Returns whether an address is one that a parameter gives, other than the one that leads to a region.
    mtd const isLentTo(place: BorrowPlace, region: u32)->bool
    {
        return .table.regions[place.region].kind == .Parameter and
               .isOutside(place.region) and
               .table.regions[region].root != place.region
    }
}
