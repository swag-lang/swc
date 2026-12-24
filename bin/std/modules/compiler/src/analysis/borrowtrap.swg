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
    // back does not run then, and what handles the failure can still read it.
    //
    // Only an address that the caller gave matters: one of the variables of the function is judged at its ends.
    mtd meetTrap()
    {
        .canTrap = true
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

    // Remembers that an address of a parameter is written in the memory of the caller.
    mtd noteLent(region: u32, set: PlaceSet)
    {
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
