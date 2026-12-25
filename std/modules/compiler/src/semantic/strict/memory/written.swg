#global internal
#global namespace Semantic

using Core

// Finds where what the code writes in the result of a call ends up, for everything that it writes at once.
//
// What goes into a region goes into each place that this region can be, at the address of the place that is the same one, and from there
// further when the place is itself the result of a call. As for [[Compiler.Semantic.WayCover]], each address has one set, here of what is
// written, and nothing is tied before the sets are known.

// Stands for an address that is written, by its region and its offset.
private struct WrittenAt
{
    region:   u32
    first:    u64
    set:      u64      // What is written there, by number
    fresh:    u64      // What did not go further yet
    isQueued: bool
}

private struct WrittenSource
{
    region: u32
    shift:  u64     // Where in it
}

// Holds what goes to one word of a place.
private struct WrittenWord
{
    word:   u32
    place:  u32
    set:    u64
}

struct WayWritten
{
    internal
    {
        sets:     RegionSets
        sources:  Array!{WrittenSource}
        sourceOf: MarkTable
        places:   Array!{WrittenAt}
        placeOf:  MarkTable
        words:    Array!{WrittenWord}
        wordOf:   MarkTable
        queue:    Array!{u32}
        spare:    Array!{u32}
    }

    joined: MarkTable     // By word and by source: when they were tied
}

impl MemoryChecker
{
    // Ties what the code writes to each word where it can be.
    private mtd tieWritten()
    {
        let written = ref .written
        written.sources.clear()
        written.sourceOf.clear()
        written.places.clear()
        written.placeOf.clear()
        written.words.clear()
        written.wordOf.clear()
        written.queue.clear()
        for ref store in .stores where .isWrittenFurther(store)
        {
            .graph.steps += 1
            let source = .graph.find(store.source)
            let key    = mixed(source, store.first)
            if not written.sourceOf.contains(key)
            {
                written.sourceOf.set(key, written.sources.count)
                written.sources.add({source, store.first})
            }
        }

        if written.sources.isEmpty()
        {
            return
        }

        written.sets.start(written.sources.count)
        for ref store in .stores where .isWrittenFurther(store)
        {
            let place = .writtenAt(.graph.find(store.target.region), store.target.first)
            let item  = written.places[place]
            let bit   = cast(u32, written.sourceOf.find(mixed(.graph.find(store.source), store.first)))
            written.sets.put(item.set, bit)
            written.sets.put(item.fresh, bit)
            .queueWritten(place)
        }

        let fresh = written.sets.add()
        var next  = 0_u64
        while next < written.queue.count
        {
            let place = written.queue[next]
            next += 1
            let at = written.places[place]
            written.places[place].isQueued = false
            written.sets.take(at.fresh, fresh)
            .spreadWritten(at.region, at.first, fresh)
        }

        for i in written.words.count where not .graph.isOver()
        {
            .joinWritten(written.words[i])
        }
    }

    private mtd isWrittenFurther(store: *const MemoryStore)->bool
    {
        return .graph.regions[.graph.find(store.target.region)].isLoose and not .graph.isFixed(store.source)
    }

    private mtd writtenAt(region: u32, first: u64)->u32
    {
        let written = ref .written
        let key     = mixed(region, first)
        let known   = written.placeOf.find(key)
        if known != Swag.U64.Max
        {
            return cast(u32, known)
        }

        let result = cast(u32, written.places.count)
        let set    = written.sets.add()
        let fresh  = written.sets.add()
        written.places.add({region, first, set, fresh, false})
        written.placeOf.set(key, result)
        return result
    }

    private mtd queueWritten(place: u32)
    {
        if not .written.places[place].isQueued
        {
            .written.places[place].isQueued = true
            .written.queue.add(place)
        }
    }

    // Gives what is new at an address to the same address of each place that the region can be.
    private mtd spreadWritten(region: u32, first, fresh: u64)
    {
        let ways    = ref .ways
        let written = ref .written
        .listNear(region)
        for i in ways.nearFrom until ways.nearUntil
        {
            let link  = ways.nearLinks[i]
            let place = .graph.find(link.region)
            .graph.steps += 1
            if place == region
            {
                continue
            }

            let pair    = WayPair{region, place, link.first, link.size}
            let isExact = .isWhole(ref pair)
            .listWords(place, ref written.spare)
            for index in written.spare
            {
                let word = .graph.words[index]
                .graph.steps += 1
                if word.use == .Owned or not .isSameWord(ref pair, isExact, first, word.offset, .typeShown(index))
                {
                    continue
                }

                var known = written.wordOf.find(index)
                if known == Swag.U64.Max
                {
                    known = written.words.count
                    let set = written.sets.add()
                    written.words.add({index, place, set})
                    written.wordOf.set(index, known)
                }

                written.sets.join(fresh, written.words[known].set)
                if .graph.regions[place].isLoose
                {
                    let next = .writtenAt(place, word.offset)
                    if written.sets.give(fresh, written.places[next].set, written.places[next].fresh)
                    {
                        .queueWritten(next)
                    }
                }
            }
        }
    }

    // Ties a word to all that is written there.
    private mtd joinWritten(item: WrittenWord)
    {
        let ways    = ref .ways
        let written = ref .written
        let word    = .graph.words[item.word]
        for i in written.sets.width
        {
            var bits = written.sets.bits[item.set + i]
            while bits != 0
            {
                let source = written.sources[(i << 6) + Swag.trailingZeros(bits)]
                bits &= bits - #wrap 1
                .graph.steps += 1
                let target = .graph.find(word.target)
                let from   = .graph.find(source.region)
                let holder = .graph.find(item.place)
                if target == from
                {
                    continue
                }

                // The same two regions, as long as neither became something else.
                let key   = mixed(mixed(cast(u64, item.word) << 32 | from, source.shift), target)
                let known = written.joined.find(key)
                let last  = Math.max(.graph.regions[holder].changed, Math.max(.graph.regions[target].changed, .graph.regions[from].changed))
                if known != Swag.U64.Max and last <= known
                {
                    continue
                }

                written.joined.set(key, .graph.clock)
                let isNear = ways.isNear[target] or ways.isNear[from]
                let isRead = ways.isRead[target] and ways.isRead[from]
                let links  = .graph.links.count
                .joinWord(item.word, item.place, source.region, source.shift)
                let isNew = .graph.links.count != links or .graph.find(target) != target or .graph.find(from) != from
                if isNew or isNear and not ways.isNear[target]
                {
                    .joinMarks(word.target, isNear, isRead)
                }
            }
        }
    }
}
