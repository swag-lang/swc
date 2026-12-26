#global internal
#global namespace Semantic

using Core

// Finds where what the code writes in the result of a call ends up, for everything that it writes at once.
//
// What goes into a region goes into each place that this region can be, at the address of the place that is the same one, and from there
// further when the place is itself the result of a call. Which addresses are the same is a question of kind: those of one type, or those
// of one offset when the region and the place are the same object. As for [[Compiler.Semantic.WayCover]], each kind of address of a region
// has one set, here of what is written, and nothing is tied before the sets are known.

private enum WrittenKind: u8
{
    Free      // Any address
    Typed     // Those that show a given type
    At        // The one at a given offset
}

// Stands for the addresses of one kind of a region.
private struct WrittenAt
{
    region:   u32
    kind:     WrittenKind
    what:     u64     // The type or the offset
    set:      u64     // What is written there, by number
    fresh:    u64     // What did not go further yet
    given:    u64     // What came from another region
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
    word:  u32
    place: u32
    set:   u64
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
        shown:    Array!{TypeId}     // What the addresses of each type show, each one once
        shownOf:  MarkTable          // By type: its own ones in `shown`
        hasShown: MarkTable          // By type, and by what one of its addresses shows
    }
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
        for i in .stores.count + .innerStores.count where .isWrittenFurther(.storeOf(i))
        {
            let store = .storeOf(i)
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
        for i in .stores.count + .innerStores.count where .isWrittenFurther(.storeOf(i))
        {
            let store  = .storeOf(i)
            let isFree = store.target.first == AnyOffset
            let place  = .writtenAt(.graph.find(store.target.region), isFree ? .Free : .At, isFree ? 0_u64 : store.target.first)
            let item   = written.places[place]
            let bit    = cast(u32, written.sourceOf.find(mixed(.graph.find(store.source), store.first)))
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
            .spreadWritten(at.region, at.kind, at.what, fresh)
        }

        for i in written.places.count
        {
            let at = written.places[i]
            .listWritten(at.region, at.kind, at.what, at.given)
        }

        for i in written.words.count where not .graph.isOver()
        {
            .joinWritten(written.words[i])
        }
    }

    // Returns a store in a place, or, after them all, one in an object that a place shows.
    private mtd const storeOf(index: u64)->*const MemoryStore
        where result from .stores or .innerStores
    {
        return index < .stores.count ? ref .stores[index] : ref .innerStores[index - .stores.count]
    }

    private mtd isWrittenFurther(store: *const MemoryStore)->bool
    {
        return .graph.regions[.graph.find(store.target.region)].isLoose and not .graph.isFixed(store.source)
    }

    private mtd writtenAt(region: u32, kind: WrittenKind, what: u64)->u32
    {
        let written = ref .written
        let key     = mixed(mixed(region, cast(u64, kind)), what)
        let known   = written.placeOf.find(key)
        if known != Swag.U64.Max
        {
            return cast(u32, known)
        }

        let result = cast(u32, written.places.count)
        let set    = written.sets.add()
        let fresh  = written.sets.add()
        let given  = written.sets.add()
        written.places.add({region, kind, what, set, fresh, given, false})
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

    // Lists what the addresses of a type show, but for those that own it. Returns where they start in `shown`, in the high half, and how
    // many there are.
    private mtd shownByType(type: TypeId)->u64
    {
        let written = ref .written
        let known   = written.shownOf.find(type)
        if known != Swag.U64.Max
        {
            return known
        }

        let first = written.shown.count
        let words = .types.placeWords(type)
        for i in words >> 32 until (words >> 32) + (words & 0xFFFFFFFF)
        {
            let word = .types.wordOf(i)
            if word.use != .Owned and written.hasShown.add(cast(u64, type) << 32 | word.target, 1)
            {
                written.shown.add(word.target)
            }
        }

        let result = first << 32 | (written.shown.count - first)
        written.shownOf.set(type, result)
        return result
    }

    // Tells whether the type of a place does not say what all its addresses are.
    private mtd isUntyped(place: u32)->bool
    {
        let type = .graph.regions[place].type
        return .types.isOpaque(type) or .graph.wordOf(place, AnyOffset) != NoValue
    }

    // Gives what is new at the addresses of one kind to the same addresses of each place that the region can be.
    private mtd spreadWritten(region: u32, kind: WrittenKind, what, fresh: u64)
    {
        let ways    = ref .ways
        let written = ref .written
        let type    = .graph.regions[region].type
        let shown   = kind == .Typed ? cast(TypeId, what) : kind == .At and type != Native.Invalid ? .types.wordAt(type, what).target : Native.Invalid
        let isFree  = kind == .Free or type == Native.Invalid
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
            let held    = .graph.regions[place].type
            if .isUntyped(place)
            {
                .writeUntyped(ref pair, kind, what, fresh)
            }

            if .types.isOpaque(held)
            {
                if .graph.regions[place].isLoose
                {
                    .giveWritten(place, .Free, 0, fresh)
                }

                continue
            }

            if isExact and not isFree
            {
                .giveWritten(place, kind, what, fresh)
                continue
            }

            let isWhole = isExact or link.first == AnyOffset or link.first == 0 and link.size >= .program!.types.sizeOf(held)
            if isWhole and not isFree
            {
                discard .shownByType(held)
                .graph.steps += 1
                if written.hasShown.contains(cast(u64, held) << 32 | shown)
                {
                    .giveWritten(place, .Typed, shown, fresh)
                }

                continue
            }

            if isWhole
            {
                let types = .shownByType(held)
                for k in types >> 32 until (types >> 32) + (types & 0xFFFFFFFF)
                {
                    .giveWritten(place, .Typed, written.shown[k], fresh)
                }

                continue
            }

            let words = .types.placeWords(held)
            for k in words >> 32 until (words >> 32) + (words & 0xFFFFFFFF)
            {
                let word = .types.wordOf(k)
                .graph.steps += 1
                if word.use != .Owned and
                   (isFree or word.target == shown) and
                   meets(word.offset, 8, link.first, link.size)
                {
                    let isAny = word.offset == AnyOffset
                    .giveWritten(place, isAny ? .Free : .At, isAny ? 0_u64 : word.offset, fresh)
                }
            }
        }
    }

    private mtd giveWritten(region: u32, kind: WrittenKind, what, fresh: u64)
    {
        let written = ref .written
        .graph.steps += 1
        if not .graph.regions[region].isLoose and
           kind == .At and
           .graph.wordOf(region, what) == NoValue
        {
            return
        }

        let place = .writtenAt(region, kind, what)
        let item  = written.places[place]
        written.sets.join(fresh, item.given)
        if written.sets.give(fresh, item.set, item.fresh) and .graph.regions[region].isLoose
        {
            .queueWritten(place)
        }
    }

    // Writes to the words of a place whose type does not tell what each one is.
    private mtd writeUntyped(pair: *const WayPair, kind: WrittenKind, what, fresh: u64)
    {
        let type    = .graph.regions[pair.region].type
        let isExact = .isWhole(pair)
        .listWords(pair.place, ref .written.spare)
        for index in .written.spare
        {
            let word = .graph.words[index]
            .graph.steps += 1
            if word.use == .Owned
            {
                continue
            }

            var isSame = false
            if kind == .Typed and type != Native.Invalid
            {
                let held   = .graph.regions[pair.place].type
                let isMet  = isExact or meets(word.offset, 8, pair.first, pair.size)
                let isKind = held == Native.Invalid or
                             word.offset == AnyOffset or
                             .types.wordAt(held, word.offset).target == what
                isSame = isMet and isKind
            }
            else
            {
                isSame = .isSameWord(pair, isExact, kind == .At ? what : AnyOffset, word.offset, .typeShown(index))
            }

            if isSame
            {
                .addWritten(index, pair.place, fresh)
            }
        }
    }

    // Lists the words of a place that are of a kind, with what is written there.
    private mtd listWritten(place: u32, kind: WrittenKind, what, set: u64)
    {
        // Those of the others were read on the way.
        if .written.sets.isEmpty(set) or .isUntyped(place)
        {
            return
        }

        if kind == .At
        {
            let index = .graph.wordOf(place, what)
            if index != NoValue and
               .graph.words[index].use != .Owned and
               .graph.words[index].use != .None
            {
                .addWritten(index, place, set)
            }

            return
        }

        let held = .graph.regions[place].type
        .listWords(place, ref .written.spare)
        for index in .written.spare
        {
            let word = .graph.words[index]
            .graph.steps += 1
            if word.use != .Owned and (kind == .Free or .types.wordAt(held, word.offset).target == what)
            {
                .addWritten(index, place, set)
            }
        }
    }

    private mtd addWritten(word, place: u32, set: u64)
    {
        let written = ref .written
        var known   = written.wordOf.find(word)
        if known == Swag.U64.Max
        {
            known = written.words.count
            let words = written.sets.add()
            written.words.add({word, place, words})
            written.wordOf.set(word, known)
        }

        written.sets.join(set, written.words[known].set)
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
                bits         &= bits - #wrap 1
                .graph.steps += 1
                let target = .graph.find(word.target)
                let from   = .graph.find(source.region)
                if target == from
                {
                    continue
                }

                let isNear = ways.isNear[target] or ways.isNear[from]
                let isRead = ways.isRead[target] and ways.isRead[from]
                let links  = .graph.links.count
                .joinWord(item.word, item.place, source.region, source.shift)
                let isNew = .graph.links.count != links or
                            .graph.find(target) != target or
                            .graph.find(from) != from
                if isNew or isNear and not ways.isNear[target]
                {
                    .joinMarks(word.target, isNear, isRead, .ways.isGiven[.graph.find(word.target)])
                }
            }
        }
    }
}
