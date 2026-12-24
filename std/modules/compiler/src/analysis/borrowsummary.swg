#global internal

using Core

// Holds a region that a function leads its caller to.
struct SummaryRegion
{
    parent:  u32     // Region before it in the summary, or `NoValue` for what a parameter points to
    index:   u32     // Number of the parameter
    stride:  u32
    offset:  u64
    first:   u32
    last:    u32
    isOwned: bool     // As in [[Compiler.BorrowRegion]]
}

impl SummaryRegion
{
    #[Swag.Inline]
    mtd const place()->BorrowPlace => {.parent, .stride, .offset, .first, .last}
}

// Place of the context of the thread, in a summary.
const ContextEntry = NoValue - 1

// Number of parameter that stands for what a function creates, and returns.
const FreshEntry = NoValue

// What a function writes for its caller, past which nothing is known of it.
private const MaxEntries = 64

// Holds some bytes that a function writes for its caller.
struct SummaryEntry
{
    region:     u32     // In the summary, or `NoValue` when the caller does not know the place
    stride:     u32
    offset:     u64
    first:      u32
    last:       u32
    size:       u64
    firstPlace: u32
    placeCount: u32
    isRange:    bool     // As in [[Compiler.BorrowEntry]]
    fix:        u8       // The same
    isWeak:     bool     // The function does not always write them
    isOther:    bool     // They are an address that the caller does not know
}

impl SummaryEntry
{
    #[Swag.Inline]
    mtd const place()->BorrowPlace => {.region, .stride, .offset, .first, .last}
}

// Tells what a function does with the addresses that its caller gives it.
struct CallSummary
{
    isKnown:                    bool
    isFixed:                    bool     // Its code does not tell it
    writes:                     u64      // One bit for each parameter whose own bytes it can write, the last one for those after it too
    isLeaky:                    bool     // It copies an address from a variable of the module to a place that lasts
    firstRegion, regionCount:   u32
    firstEntry, entryCount:     u32
    firstResult, resultCount:   u32      // What it returns in a register, as places
    firstLost, lostCount:       u32      // Regions that something unknown can write
    firstEnded, endedCount:     u32      // Regions that it can release or move, one path at least leading there
    firstTrapped, trappedCount: u32      // Addresses that are in the memory of its caller when one of its checks fails
    canTrap:                    bool     // One of its checks can fail, or it looks at the memory of others
}

// Tells that a declaration states more of a function than its code does: that the caller finds argument `param`, or
// the address it leads to, somewhere after the call.
struct StatedFact
{
    function:   u32
    goal:       u32     // Argument that leads to the place, [[Compiler.StatedResult]] or `NoValue` for a place that lasts
    param:      u32     // `NoValue` when it only looks at the memory of others
    isIndirect: bool
}

// What the function returns in a register, among the places of a [[Compiler.StatedFact]].
const StatedResult = NoValue - 1

// Tells what the analysis of a function can use of another one.
enum SummaryState: u8
{
    Known
    Unknown
    ToCome     // Its own analysis is not over, and comes first
}

// Holds the summaries of the functions of a module.
struct BorrowSummaries
{
    records:  Array!{CallSummary}     // Those of the functions, then those of the hosts
    regions:  Array!{SummaryRegion}
    entries:  Array!{SummaryEntry}
    places:   Array!{BorrowPlace}     // Their regions are those of the summary that holds them
    lost:     Array!{u32}
    ended:    Array!{u32}
    trapped:  Array!{TrappedWord}
    changers: Array!{bool}             // Whether each function is a method that can write its receiver
    droppers: Array!{u32}              // Function that ends a value of the type of this receiver, or `NoValue`
    viewers:  Array!{bool}             // Whether each function looks for a value of a type in one that is known at run time
    levels:   Array!{MergeLevel}       // How far each function had to put together the places it reaches
    watchers: Array!{u32}              // Functions of the runtime that only note the address they receive, for the checks of the program
    groupOf:  Array!{u32}              // Group of each function in [[CallGroups]], or nothing when they are analyzed in this order
    isDone:   Array!{bool}             // Whether the functions of each group are analyzed
    stated:   Array!{StatedFact}       // Those of one function follow each other
    statedAt: HashTable!{u32, u32}     // First one of each function that has some
    settled:  u32 = NoValue            // Function whose first argument shows itself, which its readers put right after a copy

    private
    {
        varying:   Array!{u64}                  // One bit for each word of the data that belongs to a variable
        module:    maybe *const IrModule        // What is analyzed
        relocated: maybe *const Array!{u32}     // For each 8 bytes of its data, the relocation of the address that starts there plus one, or zero
        known:     Array!{u32}                  // Region of the summary being written for each one of the function, or `NoValue`
        owner:     CallSummary                  // This summary
    }
}

impl BorrowSummaries
{
    // Starts with nothing known of the functions of `module`.
    //
    // `relocated` has, for each 8 bytes of its data, the relocation of the address that starts there plus one, or zero.
    mtd start(module: *const IrModule, relocated: *const Array!{u32})
    {
        .module    = module
        .relocated = relocated
        reset(ref .records, module.functions.count + module.hosts.count, CallSummary{})
        reset(ref .levels, module.functions.count, .Apart)
    }

    // Returns the address that starts at an offset of the data, or nothing.
    private mtd const addressAt(offset: u64)->maybe *const IrRelocation
    {
        let places = unwrap .relocated
        let index  = offset / 8 < places.count ? places[offset / 8] : 0_u32
        if index == 0
        {
            return null
        }

        let known = ref (unwrap .module).relocations[index - 1]
        return known.offset == offset ? known : null
    }

    // States that `size` bytes of the data at `offset` are a variable of the program.
    mtd markVariable(offset, size: u64)
    {
        let last = (offset + size + 7) / 8
        if .varying.count <= last / 64
        {
            .varying.resize(last / 64 + 1)
        }

        for word in offset / 8 until last
        {
            .varying[word / 64] |= 1_u64 << (word % 64)
        }
    }

    // Returns whether the program can change what is at a place of the data.
    mtd const isVariable(offset: u64)->bool
    {
        let word = offset / 8
        return word / 64 < .varying.count and .varying[word / 64] >> (word % 64) & 1 != 0
    }

    // States that a function keeps no address: what it does with a request for memory is not a view.
    //
    // It gives its own addresses in the parameters from `first` on.
    mtd keepNothing(function, first, count: u32)
    {
        let start = cast(u32, .lost.count)
        for i in first until count
        {
            .regions.add(SummaryRegion{parent: NoValue, index: i})
            .lost.add(i - first)
        }

        .records[function] = {isKnown: true, isFixed: true, writes: Swag.U64.Max, firstRegion: cast(u32, .regions.count) - (count - first), regionCount: count - first, firstLost: start, lostCount: cast(u32, .lost.count) - start}
    }

    // Starts what a declaration states of the function without a body at `target`, which does nothing until then.
    //
    // Its results come first, then its stores.
    mtd openForeign(target: u32)
    {
        .records[target] = {
            isKnown: true,
            isFixed: true,
            writes: Swag.U64.Max,
            firstRegion: cast(u32, .regions.count),
            firstEntry: cast(u32, .entries.count),
            firstResult: cast(u32, .places.count),
            firstLost: cast(u32, .lost.count)}
    }

    // States that the function can return what it received as argument `param`, or the address it finds there.
    mtd returnForeign(target, param: u32, isIndirect: bool)
    {
        .places.add(BorrowPlace{.foreignRegion(target, param, isIndirect), 0, 0})
        .records[target].resultCount += 1
    }

    // States that the function can write such an address where argument `goal` points to, or in a place that lasts
    // when it is `NoValue`.
    mtd storeForeign(target, goal, param: u32, isIndirect: bool)
    {
        let first = cast(u32, .places.count)
        .places.add(BorrowPlace{.foreignRegion(target, param, isIndirect), 0, 0})
        .entries.add(SummaryEntry{
            region: goal == NoValue ? NoValue : .foreignRegion(target, goal, false),
            size: 8,
            firstPlace: first,
            placeCount: 1,
            isWeak: true})
        .records[target].entryCount += 1
    }

    // States that the function can look at the memory of others.
    mtd watchForeign(target: u32)
    {
        .records[target].canTrap = true
    }

    // Adds what a declaration states of a function that has code.
    mtd state(fact: StatedFact)
    {
        if not .statedAt.contains(fact.function)
        {
            .statedAt.add(fact.function, cast(u32, .stated.count))
        }

        .stated.add(fact)
    }

    // States that the function can write anything where argument `param` points to.
    mtd loseForeign(target, param: u32)
    {
        .lost.add(.foreignRegion(target, param, false))
        .records[target].lostCount += 1
    }

    private mtd foreignRegion(target, param: u32, isIndirect: bool)->u32
    {
        let summary = ref .records[target]
        let parent  = isIndirect ? .foreignRegion(target, param, false) : NoValue
        .regions.add(SummaryRegion{parent: parent, index: isIndirect ? 0 : param})
        summary.regionCount += 1
        return summary.regionCount - 1
    }

    // States that nothing is known of a function.
    mtd giveUp(function: u32)
    {
        if not .records[function].isFixed
        {
            .records[function] = {isFixed: true}
        }
    }

    // Returns whether a value was found in memory, where the caller can only tell what may be, and not given.
    mtd const isRead(summary: CallSummary, entry: SummaryEntry)->bool
    {
        for i in entry.placeCount
        {
            if .regions[summary.firstRegion + .places[entry.firstPlace + i].region].parent != NoValue
            {
                return true
            }
        }

        return false
    }

    // Returns whether a value is one that the caller gave, or a copy of one.
    mtd const isArgument(summary: CallSummary, entry: SummaryEntry)->bool
    {
        if entry.placeCount != 1
        {
            return false
        }

        let place = .places[entry.firstPlace]
        return place.stride == 0 and .regions[summary.firstRegion + place.region].parent == NoValue
    }

    // Returns whether the receiver of `method` owns, field after field, the block that its summary names `region`.
    mtd const isOwnedBy(method, region, receiver: u32)->bool
    {
        let first = .records[method].firstRegion
        var item  = .regions[first + region]
        if item.parent == NoValue
        {
            return false
        }

        while item.parent != NoValue
        {
            if not item.isOwned
            {
                return false
            }

            item = .regions[first + item.parent]
        }

        return item.index == receiver
    }

    // Returns whether the end of the receiver of `method` also ends the block that its summary names `region`.
    //
    // The receiver owns such a block, whatever the type of the field that leads to it tells.
    mtd const isHeld(method, region, receiver: u32)->bool
    {
        let drop = .droppers[method]
        if drop == NoValue or not .records[drop].isKnown
        {
            return false
        }

        let ends = .records[drop]
        for i in ends.endedCount
        {
            if .isSamePath(.records[method].firstRegion, region, receiver, ends.firstRegion, .ended[ends.firstEnded + i])
            {
                return true
            }
        }

        return false
    }

    // Returns whether two regions of two summaries are at the same place of a value, which is the parameter `receiver`
    // of the first one, and the first parameter of the second one.
    private mtd const isSamePath(first, region, receiver, otherFirst, other: u32)->bool
    {
        var left  = .regions[first + region]
        var right = .regions[otherFirst + other]
        while left.parent != NoValue and right.parent != NoValue
        {
            if left.offset != right.offset or left.stride != right.stride or left.first != right.first or left.last != right.last
            {
                return false
            }

            left  = .regions[first + left.parent]
            right = .regions[otherFirst + right.parent]
        }

        return left.parent == right.parent and left.index == receiver and right.index == 0
    }

    // Returns whether a value is in what a function returns and made, and only shows what the caller gave.
    mtd const isMade(summary: CallSummary, entry: SummaryEntry)->bool
    {
        let region = .regions[summary.firstRegion + entry.region]
        if region.parent != NoValue or region.index != FreshEntry
        {
            return false
        }

        for i in entry.placeCount
        {
            if .regions[summary.firstRegion + .places[entry.firstPlace + i].region].parent != NoValue
            {
                return false
            }
        }

        return entry.placeCount != 0
    }

    // Returns whether a value that is not always written is more likely a place to work, or a cache, than a view
    // that stays: it is deep in what the caller gave, and is not itself an address that the caller gave.
    mtd const isDoubtful(summary: CallSummary, entry: SummaryEntry)->bool
    {
        if entry.region == ContextEntry or .regions[summary.firstRegion + entry.region].parent == NoValue
        {
            return false
        }

        // A slice and an interface have two words.
        if entry.isRange and entry.size > 16
        {
            return true
        }

        for i in entry.placeCount
        {
            let place = .places[entry.firstPlace + i]
            if place.stride != 0 or .regions[summary.firstRegion + place.region].parent != NoValue
            {
                return true
            }
        }

        return false
    }

    mtd const isKnown(function: u32)->bool => .records[function].isKnown

    // Returns what the analysis of function `reader` can use of another one.
    //
    // It does not depend on the number of threads: what a later group does is unknown, even when it is analyzed.
    mtd const stateFor(function, reader: u32)->SummaryState
    {
        let record = ref .records[function]
        if .groupOf.isEmpty() or .groupOf[function] == .groupOf[reader] or record.isKnown and record.isFixed
        {
            return record.isKnown ? .Known : .Unknown
        }

        if .groupOf[function] > .groupOf[reader]
        {
            return .Unknown
        }

        return not .isDone[.groupOf[function]] ? .ToCome : record.isKnown ? .Known : .Unknown
    }

    // Takes the summaries that a thread wrote, for the functions of `list`, and empties them.
    mtd take(part: *BorrowSummaries, list: [..] const u32)
    {
        let places = cast(u32, .places.count)
        for function, i in list
        {
            let record = ref part.records[i]
            .levels[function] = part.levels[i]
            if record.isFixed
            {
                // Either it was fixed before, or nothing is known of it.
                .giveUp(function)
                continue
            }

            record.firstRegion  += cast(u32, .regions.count)
            record.firstEntry   += cast(u32, .entries.count)
            record.firstResult  += cast(u32, .places.count)
            record.firstLost    += cast(u32, .lost.count)
            record.firstEnded   += cast(u32, .ended.count)
            record.firstTrapped += cast(u32, .trapped.count)
            .records[function]  = deref record
        }

        for ref entry in part.entries
        {
            entry.firstPlace += places
        }

        .regions.add(part.regions.toSlice())
        .entries.add(part.entries.toSlice())
        .places.add(part.places.toSlice())
        .lost.add(part.lost.toSlice())
        .ended.add(part.ended.toSlice())
        .trapped.add(part.trapped.toSlice())
        part.records.clear()
        part.levels.clear()
        part.regions.clear()
        part.entries.clear()
        part.places.clear()
        part.lost.clear()
        part.ended.clear()
        part.trapped.clear()
    }

    // Returns the function whose address is at an offset of the data, or `NoValue`.
    mtd const functionAt(offset: u64)->u32
    {
        let known = .addressAt(offset)
        return known != null and known.isFunction ? cast(u32, known.target) : NoValue
    }

    // Returns the offset of what the address at an offset of the data points to, or `Swag.U64.Max`.
    mtd const targetAt(offset: u64)->u64
    {
        let known = .addressAt(offset)
        return known == null or known.isFunction ? Swag.U64.Max : known.target
    }

    // Writes what the last function analyzed does for its caller, in the record `index`. Returns whether it is not
    // what was known.
    mtd keep(function: u32, analyzer: *BorrowAnalyzer, index: u32)->bool
    {
        if analyzer.level > .levels[index]
        {
            .levels[index] = analyzer.level
        }

        if .records[index].isFixed
        {
            return false
        }

        let table = ref analyzer.table
        reset(ref .known, table.regions.count, NoValue)
        .owner = {
            isKnown: true,
            writes: analyzer.writes,
            isLeaky: analyzer.isLeaky,
            canTrap: analyzer.canTrap,
            firstRegion: cast(u32, .regions.count),
            firstEntry: cast(u32, .entries.count),
            firstResult: cast(u32, .places.count),
            firstLost: cast(u32, .lost.count),
            firstEnded: cast(u32, .ended.count),
            firstTrapped: cast(u32, .trapped.count)}

        .findFresh(analyzer)
        .owner.resultCount = .keepPlaces(table, analyzer.returned)
        let known = unwrap analyzer.summaries
        .stateResults(known, function)
        for ref entry in analyzer.leaving.entries where entry.region != RegisterRegion
        {
            let root    = table.regions[table.regions[entry.region].root].kind
            let isFresh = .known[entry.region] != NoValue and table.isCreated(entry.region)
            if (root == .Slot or root == .Result) and not isFresh
            {
                continue
            }

            if table.isShared(entry.region, entry.stride)
            {
                continue
            }

            let isParam   = root == .Parameter or isFresh
            let isContext = root == .Context
            if function == .settled and isParam and not entry.isRange and .showsItself(table, entry)
            {
                continue
            }

            let first = cast(u32, .places.count)
            let count = .keepPlaces(table, entry.set)
            if isFresh and count == 0
            {
                continue
            }

            let isOther = isParam and not entry.isRange and count == 0 and entry.set > NullPlace
            if count == 0 and (not isParam and not isContext or entry.isWeak) and not isOther
            {
                continue
            }

            // One place that lasts is the same as another.
            if not isParam and
               not isContext and
               .hasStored(ref .entries, first, count, entry.isRange, entry.size)
            {
                .places.resize(first)
                continue
            }

            // A copy of what was already there says nothing.
            if isParam and entry.isWeak and count == 1 and .isSelf(table, entry)
            {
                .places.resize(first)
                continue
            }

            .entries.add(SummaryEntry{
                region: isParam ? .keepRegion(table, entry.region) : isContext ? ContextEntry : NoValue,
                stride: entry.stride,
                offset: entry.offset,
                first: entry.first,
                last: entry.last,
                size: entry.size,
                firstPlace: first,
                placeCount: count,
                isRange: entry.isRange,
                fix: entry.fix,
                isWeak: entry.isWeak or not isParam and not isContext,
                isOther: isOther})
        }

        .stateStores(known, function)
        for isLost, i in analyzer.lost where isLost
        {
            .lost.add(.keepRegion(table, cast(u32, i)))
        }

        for region in analyzer.changes.ended
        {
            .ended.add(.keepRegion(table, region))
        }

        for word in analyzer.trapped
        {
            var shown = word.shown
            shown.region = .keepRegion(table, shown.region)
            .trapped.add(TrappedWord{.keepRegion(table, word.region), word.offset, shown})
        }

        .owner.trappedCount = cast(u32, .trapped.count) - .owner.firstTrapped
        .owner.endedCount   = cast(u32, .ended.count) - .owner.firstEnded
        .owner.regionCount  = cast(u32, .regions.count) - .owner.firstRegion
        .owner.entryCount   = cast(u32, .entries.count) - .owner.firstEntry
        .owner.lostCount    = cast(u32, .lost.count) - .owner.firstLost

        // Once places are put together, what is written in one seems to be in the others too.
        let isLarge = .owner.entryCount > MaxEntries or analyzer.level != .Apart
        if isLarge or .isSame(ref .records[index], ref .owner)
        {
            .regions.resize(.owner.firstRegion)
            .entries.resize(.owner.firstEntry)
            .places.resize(.owner.firstResult)
            .lost.resize(.owner.firstLost)
            .ended.resize(.owner.firstEnded)
            .trapped.resize(.owner.firstTrapped)
            if isLarge
            {
                .giveUp(index)
            }

            return isLarge
        }

        .records[index] = .owner
        return true
    }

    // Adds the arguments that a declaration says are returned.
    private mtd stateResults(known: *const BorrowSummaries, function: u32)
    {
        for ref fact in known.statedOf(function) where fact.goal == StatedResult
        {
            .places.add(BorrowPlace{.stateRegion(fact.param, fact.isIndirect), 0, 0})
            .owner.resultCount += 1
        }
    }

    // Adds the arguments that a declaration says are kept, and whether the function looks at the memory of others.
    private mtd stateStores(known: *const BorrowSummaries, function: u32)
    {
        for ref fact in known.statedOf(function) where fact.goal != StatedResult
        {
            if fact.param == NoValue
            {
                .owner.canTrap = true
                continue
            }

            let first = cast(u32, .places.count)
            .places.add(BorrowPlace{.stateRegion(fact.param, fact.isIndirect), 0, 0})
            .entries.add(SummaryEntry{
                region: fact.goal == NoValue ? NoValue : .stateRegion(fact.goal, false),
                size: 8,
                firstPlace: first,
                placeCount: 1,
                isWeak: true})
        }
    }

    private mtd stateRegion(param: u32, isIndirect: bool)->u32
    {
        let parent = isIndirect ? .stateRegion(param, false) : NoValue
        .regions.add(SummaryRegion{parent: parent, index: isIndirect ? 0 : param})
        return cast(u32, .regions.count) - .owner.firstRegion - 1
    }

    // Returns what the declaration of a function states of it.
    private mtd const statedOf(function: u32)->[..] const StatedFact
    {
        let found = .stated.isEmpty() ? null : .statedAt.tryFind(function)
        if found == null
        {
            return .stated.toSlice()[0 until 0]
        }

        var last = found.value
        while last < .stated.count and .stated[last].function == function
        {
            last += 1
        }

        return .stated.toSlice()[found.value until last]
    }

    // Returns whether the summary being written already gives some addresses to a place that lasts.
    private mtd const hasStored(entries: *const Array!{SummaryEntry}, first, count: u32, isRange: bool, size: u64)->bool
    {
        for i in .owner.firstEntry until cast(u32, entries.count)
        {
            let known = ref entries[i]
            if known.region == NoValue and
               known.placeCount == count and
               known.isRange == isRange and
               known.size == size and
               .isSamePlaces(known.firstPlace, first, count)
            {
                return true
            }
        }

        return false
    }

    // Returns whether bytes only hold addresses of the value they are in.
    private mtd const showsItself(table: *BorrowTable, entry: *const BorrowEntry)->bool
    {
        for place in table.placesOf(entry.set) where place.region != entry.region
        {
            return false
        }

        return true
    }

    private mtd const isSelf(table: *BorrowTable, entry: *const BorrowEntry)->bool
    {
        let place = table.placesOf(entry.set)[0]
        if entry.isRange
        {
            return place == entry.place()
        }

        let region = ref table.regions[place.region]
        return region.kind == .Content and
               region.parent == entry.region and
               region.offset == entry.offset and
               region.stride == entry.stride and
               region.first == entry.first and
               region.last == entry.last and
               place.offset == 0
    }

    // Makes one region of the memory that a function creates and returns, in a register or in the place of its result,
    // when it leads to what the caller gave.
    private mtd findFresh(analyzer: *BorrowAnalyzer)
    {
        var fresh = NoValue
        .openFresh(analyzer, analyzer.returned, ref fresh)
        for ref entry in analyzer.leaving.entries where entry.region != RegisterRegion and not entry.isRange
        {
            if analyzer.isResult(entry.region)
            {
                .openFresh(analyzer, entry.set, ref fresh)
            }
        }
    }

    private mtd openFresh(analyzer: *BorrowAnalyzer, set: PlaceSet, fresh: *u32)
    {
        let table = ref analyzer.table
        for place in table.placesOf(set) where table.isCreated(place.region)
        {
            for ref entry in analyzer.leaving.entries where entry.region == place.region and .showsParameter(table, entry.set)
            {
                if deref fresh == NoValue
                {
                    deref fresh = cast(u32, .regions.count) - .owner.firstRegion
                    .regions.add(SummaryRegion{parent: NoValue, index: FreshEntry})
                }

                .known[place.region] = deref fresh
                break
            }
        }
    }

    private mtd const showsParameter(table: *BorrowTable, set: PlaceSet)->bool
    {
        for place in table.placesOf(set) where table.regions[table.regions[place.region].root].kind == .Parameter
        {
            return true
        }

        return false
    }

    // Writes the addresses of a set that the caller knows, and returns their number.
    private mtd keepPlaces(table: *BorrowTable, set: PlaceSet)->u32
    {
        var count = 0_u32
        for place in table.placesOf(set) where .known[place.region] != NoValue or table.regions[table.regions[place.region].root].kind == .Parameter
        {
            var kept: BorrowPlace = place
            kept.region = .keepRegion(table, place.region)
            .places.add(kept)
            count += 1
        }

        return count
    }

    private mtd keepRegion(table: *BorrowTable, region: u32)->u32
    {
        if .known[region] != NoValue
        {
            return .known[region]
        }

        let item   = table.regions[region]
        let parent = item.kind == .Content ? .keepRegion(table, item.parent) : NoValue
        let result = cast(u32, .regions.count) - .owner.firstRegion
        .regions.add(SummaryRegion{parent, item.index, item.stride, item.offset, item.first, item.last, item.isOwned})
        .known[region] = result
        return result
    }

    private mtd const isSame(a, b: *const CallSummary)->bool
    {
        if a.isKnown != b.isKnown or
           a.isLeaky != b.isLeaky or
           a.canTrap != b.canTrap or
           a.trappedCount != b.trappedCount or
           a.writes != b.writes or
           a.regionCount != b.regionCount or
           a.entryCount != b.entryCount or
           a.resultCount != b.resultCount or
           a.endedCount != b.endedCount or
           a.lostCount != b.lostCount
        {
            return false
        }

        for i in a.regionCount
        {
            let left  = ref .regions[a.firstRegion + i]
            let right = ref .regions[b.firstRegion + i]
            if left.parent != right.parent or
               left.index != right.index or
               left.stride != right.stride or
               left.offset != right.offset or
               left.first != right.first or
               left.last != right.last or
               left.isOwned != right.isOwned
            {
                return false
            }
        }

        for i in a.entryCount
        {
            let left  = ref .entries[a.firstEntry + i]
            let right = ref .entries[b.firstEntry + i]
            if left.region != right.region or
               left.stride != right.stride or
               left.offset != right.offset or
               left.first != right.first or
               left.last != right.last or
               left.size != right.size or
               left.isRange != right.isRange or
               left.isWeak != right.isWeak or
               left.isOther != right.isOther or
               left.fix != right.fix or
               left.placeCount != right.placeCount or
               not .isSamePlaces(left.firstPlace, right.firstPlace, left.placeCount)
            {
                return false
            }
        }

        for i in a.lostCount
        {
            if .lost[a.firstLost + i] != .lost[b.firstLost + i]
            {
                return false
            }
        }

        for i in a.trappedCount
        {
            if .trapped[a.firstTrapped + i] != .trapped[b.firstTrapped + i]
            {
                return false
            }
        }

        for i in a.endedCount
        {
            if .ended[a.firstEnded + i] != .ended[b.firstEnded + i]
            {
                return false
            }
        }

        return .isSamePlaces(a.firstResult, b.firstResult, a.resultCount)
    }

    private mtd const isSamePlaces(a, b, count: u32)->bool
    {
        for i in count
        {
            if .places[a + i] != .places[b + i]
            {
                return false
            }
        }

        return true
    }
}

// Orders the functions of a module, those that a function calls coming before it.
//
// The functions that call each other are one group.
struct CallGroups
{
    functions: Array!{u32}          // Every function that has code
    starts:    Array!{u32}          // First function of each group, then their number
    links:     Array!{CallLink}     // The calls between functions, when they are asked for; one can be there several times

    private
    {
        number:  Array!{u32}     // Order of the visit, from one
        lowest:  Array!{u32}     // Lowest number that a function leads to
        isOpen:  Array!{bool}
        pending: Array!{u32}
        path:    Array!{CallStep}
        linked:  Array!{u32}     // Last caller of each function that has a link plus one
        isAsked: bool
    }
}

// Tells that a function calls another one, or gives its address.
struct CallLink
{
    caller, callee: u32
}

private struct CallStep
{
    function: u32
    next:     u32     // Next instruction to look at
    drop:     u32     // Function that ends the receiver of the last method called, or `NoValue`
    table:    u32     // Next method of the table that it names
}

// The methods of an interface that are looked for from the address of their table.
private const MaxMethods = 256_u32

impl CallGroups
{
    // Returns the functions of group number `index`.
    mtd const groupAt(index: u32)->[..] const u32 => .functions.toSlice()[.starts[index] until .starts[index + 1]]

    // Finds the groups. With `asksLinks`, [[links]] receives the calls between the functions.
    mtd build(module: *const IrModule, summaries: *const BorrowSummaries, asksLinks = false)
    {
        let count = module.functions.count
        .isAsked = asksLinks
        .links.clear()
        reset(ref .linked, asksLinks ? count : 0, 0_u32)
        .functions.clear()
        .starts.clear()
        .pending.clear()
        reset(ref .number, count, 0_u32)
        reset(ref .lowest, count, 0_u32)
        reset(ref .isOpen, count, false)
        var last = 0_u32
        for i in cast(u32, count)
        {
            if .number[i] == 0
            {
                last = .visit(module, summaries, i, last)
            }
        }

        .starts.add(cast(u32, .functions.count))
    }

    private mtd visit(module: *const IrModule, summaries: *const BorrowSummaries, first, last: u32)->u32
    {
        var count = last + 1
        .open(first, count)
        while not .path.isEmpty()
        {
            let step   = .path.backPtr()
            let source = step.function
            let callee = nextCallee(module, summaries, step)
            if callee != NoValue
            {
                if .isAsked and .linked[callee] != source + 1
                {
                    .linked[callee] = source + 1
                    .links.add(CallLink{source, callee})
                }

                if .number[callee] == 0
                {
                    count += 1
                    .open(callee, count)
                }
                else if .isOpen[callee]
                {
                    .lowest[source] = Math.min(.lowest[source], .number[callee])
                }

                continue
            }

            .path.removeBack()
            if not .path.isEmpty()
            {
                let caller = .path.back().function
                .lowest[caller] = Math.min(.lowest[caller], .lowest[source])
            }

            if .lowest[source] == .number[source]
            {
                .starts.add(cast(u32, .functions.count))
                var item = NoValue
                while item != source
                {
                    item = .pending.popBack()
                    .isOpen[item] = false
                    .functions.add(item)
                }
            }
        }

        return count
    }

    private mtd open(function, number: u32)
    {
        .number[function] = number
        .lowest[function] = number
        .isOpen[function] = true
        .pending.add(function)
        .path.add(CallStep{function, 0, NoValue, 0})
    }
}

// Returns the next function that a function calls or gives the address of, or `NoValue`.
private func nextCallee(module: *const IrModule, summaries: *const BorrowSummaries, step: *CallStep)->u32
{
    let code = ref module.functions[step.function].code
    if step.drop != NoValue
    {
        let drop = step.drop
        step.drop = NoValue
        return drop
    }

    while step.next < code.count
    {
        let inst = ref code[step.next]
        if inst.op == .GlobalAddress
        {
            // The description of the type comes before the methods.
            step.table += 1
            let found = step.table < MaxMethods ? summaries.functionAt(inst.imm + step.table * 8) : NoValue
            if found != NoValue
            {
                return found
            }

            step.table = 0
        }

        step.next += 1
        if inst.op == .Call or inst.op == .FuncAddress
        {
            step.drop = inst.op == .Call ? summaries.droppers[inst.a] : NoValue
            return inst.a
        }
    }

    return NoValue
}
