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

    func opEquals(me, other: SummaryRegion)->bool
    {
        return .place() == other.place() and .index == other.index and .isOwned == other.isOwned
    }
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
    firstPlace: u32     // Index of what they can be, in the places of the summary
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

    func opEquals(me, other: SummaryEntry)->bool
    {
        return .place() == other.place() and
               .size == other.size and
               .firstPlace == other.firstPlace and
               .placeCount == other.placeCount and
               .isRange == other.isRange and
               .fix == other.fix and
               .isWeak == other.isWeak and
               .isOther == other.isOther
    }
}

// Tells what a function does with the addresses that its caller gives it.
//
// The regions and the places are numbered inside of the summary, so that it means the same in any other program.
struct CallSummary
{
    isKnown:     bool
    isFixed:     bool     // Its code does not tell it
    writes:      u64      // One bit for each parameter whose own bytes it can write, the last one for those after it too
    isLeaky:     bool     // It copies an address from a variable of the module to a place that lasts
    canTrap:     bool     // One of its checks can fail, or it looks at the memory of others
    resultCount: u32      // Places that it returns in a register, the first ones of `places`
    regions:     [..] const SummaryRegion = []
    entries:     [..] const SummaryEntry  = []
    places:      [..] const BorrowPlace   = []
    lost:        [..] const u32           = []     // Regions that something unknown can write
    ended:       [..] const u32           = []     // Regions that it can release or move, one path at least leading there
    trapped:     [..] const TrappedWord   = []     // Addresses that are in the memory of its caller when one of its checks fails
}

impl CallSummary
{
    func opEquals(me, other: CallSummary)->bool
    {
        return .isKnown == other.isKnown and
               .isFixed == other.isFixed and
               .isLeaky == other.isLeaky and
               .canTrap == other.canTrap and
               .writes == other.writes and
               .resultCount == other.resultCount and
               .regions == other.regions and
               .entries == other.entries and
               .places == other.places and
               .lost == other.lost and
               .ended == other.ended and
               .trapped == other.trapped
    }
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
//
// Several threads read them, while each one writes those of the functions that it analyzes.
struct BorrowSummaries
{
    records:  Array!{CallSummary}      // Those of the functions, then those of the hosts
    changers: Array!{bool}             // Whether each function is a method that can write its receiver
    droppers: Array!{u32}              // Function that ends a value of the type of this receiver, or `NoValue`
    viewers:  Array!{bool}             // Whether each function looks for a value of a type in one that is known at run time
    levels:   Array!{MergeLevel}       // How far each function had to put together the places it reaches
    watchers: Array!{u32}              // Functions of the runtime that only note the address they receive, for the checks of the program
    groupOf:  Array!{u32}              // Group of each function in [[CallGroups]]
    stated:   Array!{StatedFact}       // Those of one function follow each other
    statedAt: HashTable!{u32, u32}     // First one of each function that has some
    settled:  u32 = NoValue            // Function whose first argument shows itself, which its readers put right after a copy

    private
    {
        isDone:    Array!{Swag.AtomicValue!{u32}}     // Whether the functions of each group are analyzed, their summaries being written before
        isGiven:   Array!{bool}                       // Whether the summary of each function is known before the analysis
        giving:    SummaryWriter                      // Writes these
        varying:   Array!{u64}                        // One bit for each word of the data that belongs to a variable
        module:    maybe *const IrModule              // What is analyzed
        relocated: maybe *const Array!{u32}           // For each 8 bytes of its data, the relocation of the address that starts there plus one, or zero
    }
}

// Writes the summaries of the functions that one thread analyzes.
//
// The lists of a summary go in memory that never moves, and that the writer keeps.
struct SummaryWriter
{
    private
    {
        regions: Array!{SummaryRegion}
        entries: Array!{SummaryEntry}
        places:  Array!{BorrowPlace}
        lost:    Array!{u32}
        ended:   Array!{u32}
        trapped: Array!{TrappedWord}
        known:   Array!{u32}     // Region of the summary being written for each one of the function, or `NoValue`
        owner:   CallSummary     // This summary, without its lists
        pages:   Array!{Array!{u64}}
    }
}

// The words of a page of summaries.
private const PageWords = 8192_u64

impl SummaryWriter
{
    // Starts a summary that holds nothing.
    mtd open(summary: CallSummary)
    {
        .owner = summary
        .regions.clear()
        .entries.clear()
        .places.clear()
        .lost.clear()
        .ended.clear()
        .trapped.clear()
    }

    // Returns the summary with its lists, which stay where they are.
    mtd close()->CallSummary
    {
        var result: CallSummary = .owner
        result.regions = .hold(.regions.toSlice())
        result.entries = .hold(.entries.toSlice())
        result.places  = .hold(.places.toSlice())
        result.lost    = .hold(.lost.toSlice())
        result.ended   = .hold(.ended.toSlice())
        result.trapped = .hold(.trapped.toSlice())
        return result
    }

    // Returns a copy of a summary, whose lists the writer keeps.
    mtd copy(summary: *const CallSummary)->CallSummary
    {
        var result: CallSummary = deref summary
        result.regions = .hold(summary.regions)
        result.entries = .hold(summary.entries)
        result.places  = .hold(summary.places)
        result.lost    = .hold(summary.lost)
        result.ended   = .hold(summary.ended)
        result.trapped = .hold(summary.trapped)
        return result
    }

    private mtd hold!{T}(list: [..] const T)->[..] const T
    {
        if list.count == 0
        {
            return []
        }

        let size = (list.count * #sizeof(T) + 7) / 8
        if .pages.isEmpty() or .pages.backPtr().capacity - .pages.backPtr().count < size
        {
            .pages.add(Array!{u64}{})
            .pages.backPtr().reserve(Math.max(PageWords, size))
        }

        let page  = .pages.backPtr()
        let first = page.count
        page.resize(first + size)
        let target = cast([*] T, page.storage() + first)
        Memory.copy(target, list.buffer, list.count * #sizeof(T))
        return Swag.makeSlice(cast([*] const T, target), list.count)
    }
}

impl BorrowSummaries
{
    // Starts with nothing known of the functions of `module`.
    //
    // `relocated` has, for each 8 bytes of its data, the relocation of the address that starts there plus one, or zero.
    mtd start(module: *const IrModule, relocated: *const Array!{u32})
        where .module keeps module
        where .relocated keeps relocated
        where ends .isGiven
        where ends .levels
        where ends .records
    {
        .module    = module
        .relocated = relocated
        reset(ref .records, module.functions.count + module.hosts.count, CallSummary{})
        reset(ref .levels, module.functions.count, .Apart)
        reset(ref .isGiven, module.functions.count, false)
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
        where ends .varying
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
        where ends .giving.lost
        where ends .giving.regions
    {
        .giving.open({isKnown: true, isFixed: true, writes: Swag.U64.Max})
        for i in first until count
        {
            .giving.lost.add(.giving.addArgument(i))
        }

        .records[function] = .giving.close()
        .isGiven[function] = true
    }

    // Starts what a declaration states of the function without a body at `target`, which [[closeForeign]] ends.
    //
    // Its results come first, then its stores.
    mtd openForeign() { .giving.open({isKnown: true, isFixed: true, writes: Swag.U64.Max}) }

    mtd closeForeign(target: u32) { .records[target] = .giving.close() }

    // States that the function can return what it received as argument `param`, or the address it finds there.
    mtd returnForeign(param: u32, isIndirect: bool)
        where ends .giving.places
        where ends .giving.regions
    {
        .giving.addResult(param, isIndirect)
    }

    // States that the function can write such an address where argument `goal` points to, or in a place that lasts
    // when it is `NoValue`.
    mtd storeForeign(goal, param: u32, isIndirect: bool)
        where ends .giving.entries
        where ends .giving.places
        where ends .giving.regions
    {
        .giving.addStore(goal, param, isIndirect)
    }

    // States that the function can look at the memory of others.
    mtd watchForeign() { .giving.owner.canTrap = true }

    // Adds what a declaration states of a function that has code.
    mtd state(fact: StatedFact)
        where ends .stated
    {
        if not .statedAt.contains(fact.function)
        {
            .statedAt.add(fact.function, cast(u32, .stated.count))
        }

        .stated.add(fact)
    }

    // States that the function can write anything where argument `param` points to.
    mtd loseForeign(param: u32)
        where ends .giving.lost
        where ends .giving.regions
    {
        .giving.lost.add(.giving.addArgument(param))
    }

    // Forgets the analysis of a function.
    mtd forget(function: u32)
    {
        .records[function] = {}
        .levels[function]  = .Apart
    }

    // States that nothing is known of a function.
    mtd giveUp(function: u32)
    {
        if not .records[function].isFixed
        {
            .records[function] = {isFixed: true}
        }
    }

    // Returns whether a value is one that the caller gave, or a copy of one.
    mtd const isArgument(summary: *const CallSummary, entry: SummaryEntry)->bool
    {
        if entry.placeCount != 1
        {
            return false
        }

        let place = summary.places[entry.firstPlace]
        return place.stride == 0 and summary.regions[place.region].parent == NoValue
    }

    // Returns whether the receiver of `method` owns, field after field, the block that its summary names `region`.
    mtd const isOwnedBy(method, region, receiver: u32)->bool
    {
        let regions = .records[method].regions
        var item    = regions[region]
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

            item = regions[item.parent]
        }

        return item.index == receiver
    }

    // Returns whether the end of the receiver of `method` also ends the block that its summary names `region`. The summary
    // of the function that ends this receiver is known.
    //
    // The receiver owns such a block, whatever the type of the field that leads to it tells.
    mtd const isHeld(method, region, receiver: u32)->bool
    {
        let ends = ref .records[.droppers[method]]
        for ended in ends.ended
        {
            if isSamePath(.records[method].regions, region, receiver, ends.regions, ended)
            {
                return true
            }
        }

        return false
    }

    // Returns whether a value is in what a function returns and made, and only shows what the caller gave.
    mtd const isMade(summary: *const CallSummary, entry: SummaryEntry)->bool
    {
        let region = ref summary.regions[entry.region]
        if region.parent != NoValue or region.index != FreshEntry
        {
            return false
        }

        for i in entry.placeCount
        {
            if summary.regions[summary.places[entry.firstPlace + i].region].parent != NoValue
            {
                return false
            }
        }

        return entry.placeCount != 0
    }

    // Returns whether a value that is not always written is more likely a place to work, or a cache, than a view
    // that stays: it is deep in what the caller gave, and is not itself an address that the caller gave.
    mtd const isDoubtful(summary: *const CallSummary, entry: SummaryEntry)->bool
    {
        if entry.region == ContextEntry or summary.regions[entry.region].parent == NoValue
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
            let place = summary.places[entry.firstPlace + i]
            if place.stride != 0 or summary.regions[place.region].parent != NoValue
            {
                return true
            }
        }

        return false
    }

    mtd const isKnown(function: u32)->bool => .records[function].isKnown

    // Gives their groups to the functions, which are not analyzed yet.
    mtd startGroups(order: *const CallGroups)
        where ends .groupOf
        where ends .isDone
    {
        let count = order.starts.count - 1
        .isDone.resize(count)
        .groupOf.resize(.levels.count)
        for i in cast(u32, count)
        {
            for function in order.groupAt(i)
            {
                .groupOf[function] = i
            }
        }
    }

    // Tells the other threads that the summaries of a group are written.
    mtd endGroup(group: u32) { .isDone[group].storeRelease(1) }

    mtd const isEnded(group: u32)->bool => .isDone[group].loadAcquire() != 0

    // Returns what the analysis of function `reader` can use of another one.
    //
    // It does not depend on the threads: what a later group does is unknown, even when it is analyzed.
    mtd const stateFor(function, reader: u32)->SummaryState
    {
        let group = .groupOf[function]
        let own   = .groupOf[reader]
        if group != own and not .isGiven[function]
        {
            if group > own
            {
                return .Unknown
            }

            if not .isEnded(group)
            {
                return .ToCome
            }
        }

        return .records[function].isKnown ? .Known : .Unknown
    }

    // Returns whether an offset is in the word where the data ends.
    mtd const isAtEnd(offset: u64)->bool => offset / 8 == (unwrap .module).data.count / 8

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
}

// Returns whether two regions of two summaries are at the same place of a value, which is the parameter `receiver` of the
// first one, and the first parameter of the second one.
private func isSamePath(first: [..] const SummaryRegion, region, receiver: u32, second: [..] const SummaryRegion, other: u32)->bool
{
    var left  = first[region]
    var right = second[other]
    while left.parent != NoValue and right.parent != NoValue
    {
        if left.offset != right.offset or
           left.stride != right.stride or
           left.first != right.first or
           left.last != right.last
        {
            return false
        }

        left  = first[left.parent]
        right = second[right.parent]
    }

    return left.parent == right.parent and left.index == receiver and right.index == 0
}

impl SummaryWriter
{
    // Writes what the last function analyzed does for its caller. Returns whether it is not what was known.
    mtd keep(summaries: *BorrowSummaries, function: u32, analyzer: *BorrowAnalyzer)->bool
    {
        if analyzer.level > summaries.levels[function]
        {
            summaries.levels[function] = analyzer.level
        }

        if summaries.records[function].isFixed
        {
            return false
        }

        let table = ref analyzer.table
        reset(ref .known, table.regions.count, NoValue)
        .open({isKnown: true, writes: analyzer.writes, isLeaky: analyzer.isLeaky, canTrap: analyzer.canTrap})
        .findFresh(analyzer)
        .owner.resultCount = .keepPlaces(table, analyzer.returned)
        .stateResults(summaries, function)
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
            if function == summaries.settled and
               isParam and
               not entry.isRange and
               .showsItself(table, entry)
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
               .hasStored(first, count, entry.isRange, entry.size)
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

        .stateStores(summaries, function)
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

        // Once places are put together, what is written in one seems to be in the others too.
        if .entries.count > MaxEntries or analyzer.level != .Apart
        {
            summaries.giveUp(function)
            return true
        }

        if .isSame(ref summaries.records[function])
        {
            return false
        }

        summaries.records[function] = .close()
        return true
    }

    // Adds the arguments that a declaration says are returned.
    private mtd stateResults(known: *const BorrowSummaries, function: u32)
    {
        for ref fact in known.statedOf(function) where fact.goal == StatedResult
        {
            .addResult(fact.param, fact.isIndirect)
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
            }
            else
            {
                .addStore(fact.goal, fact.param, fact.isIndirect)
            }
        }
    }

    // Adds an argument that is returned, or the address found there.
    private mtd addResult(param: u32, isIndirect: bool)
    {
        .places.add(BorrowPlace{.addGiven(param, isIndirect), 0, 0})
        .owner.resultCount += 1
    }

    // Adds such an address to what argument `goal` points to, or to a place that lasts when it is `NoValue`.
    private mtd addStore(goal, param: u32, isIndirect: bool)
    {
        let first = cast(u32, .places.count)
        .places.add(BorrowPlace{.addGiven(param, isIndirect), 0, 0})
        .entries.add(SummaryEntry{
            region: goal == NoValue ? NoValue : .addArgument(goal),
            size: 8,
            firstPlace: first,
            placeCount: 1,
            isWeak: true})
    }

    // Adds what an argument points to.
    private mtd addArgument(param: u32)->u32
    {
        .regions.add(SummaryRegion{parent: NoValue, index: param})
        return cast(u32, .regions.count) - 1
    }

    // Adds what an argument points to, or what the address found there does.
    private mtd addGiven(param: u32, isIndirect: bool)->u32
    {
        let result = .addArgument(param)
        if not isIndirect
        {
            return result
        }

        .regions.add(SummaryRegion{parent: result})
        return result + 1
    }

    // Returns whether the summary being written already gives some addresses to a place that lasts.
    private mtd const hasStored(first, count: u32, isRange: bool, size: u64)->bool
    {
        for ref known in .entries
        {
            if known.region == NoValue and
               known.placeCount == count and
               known.isRange == isRange and
               known.size == size and
               Slice.equals(.placesAt(known.firstPlace, count), .placesAt(first, count))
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
                    deref fresh = cast(u32, .regions.count)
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
        let result = cast(u32, .regions.count)
        .regions.add(SummaryRegion{parent, item.index, item.stride, item.offset, item.first, item.last, item.isOwned})
        .known[region] = result
        return result
    }

    private mtd const placesAt(first, count: u32)->[..] const BorrowPlace => .places.toSlice()[first until first + count]

    // Returns whether a summary tells what the one being written does.
    private mtd const isSame(other: *const CallSummary)->bool
    {
        var written: CallSummary = .owner
        written.regions = .regions.toSlice()
        written.entries = .entries.toSlice()
        written.places  = .places.toSlice()
        written.lost    = .lost.toSlice()
        written.ended   = .ended.toSlice()
        written.trapped = .trapped.toSlice()
        return written == deref other
    }
}

// Orders the functions of a module, those that a function calls coming before it.
//
// The functions that call each other are one group.
struct CallGroups
{
    functions: Array!{u32}     // Every function that has code
    starts:    Array!{u32}     // First function of each group, then their number
    namers:    Array!{u32}     // Functions whose code names a variable of the program

    private
    {
        walk:     GroupWalk!{u32}         // Where the walk is among the calls of each function
        calls:    Array!{Array!{u32}}     // What the functions of each part call, one function after the other
        named:    Array!{Array!{u32}}     // As `namers`, for each part
        ends:     Array!{u32}             // End of the ones of each function there
        partSize: u32                     // Functions of each part but the last one
    }
}

// The methods of an interface that are looked for from the address of their table.
private const MaxMethods = 256_u32

// Parts of a large module whose calls are listed at once. Each one clears the marks of all the functions.
private const CallParts = 32_u32

impl CallGroups
{
    // Returns the functions of group number `index`.
    mtd const groupAt(index: u32)->[..] const u32 => .functions.toSlice()[.starts[index] until .starts[index + 1]]

    // Returns the functions that `function` calls or gives the address of, each one once.
    mtd const calleesOf(function: u32)->[..] const u32
    {
        let part  = function / .partSize
        let first = function % .partSize ? .ends[function - 1] : 0_u32
        return .calls[part].toSlice()[first until .ends[function]]
    }

    // Finds the groups, and the calls between the functions, with at most `workers` threads for these, or one per processor
    // when it is zero.
    mtd build(module: *const IrModule, summaries: *const BorrowSummaries, workers = 0_u32)
        where ends .starts
    {
        let count = module.functions.count
        .listCalls(module, summaries, workersFor(module, workers))
        .functions.clear()
        .starts.clear()
        .walk.start(count)
        for i in cast(u32, count) where not .walk.isMet(i)
        {
            .walk.enter(i, 0)
            while not .walk.isOver()
            {
                .advance()
            }
        }

        .starts.add(cast(u32, .functions.count))
    }

    // Gives back the memory of the calls.
    mtd freeCalls()
        where ends .calls
        where ends .ends
    {
        .calls.free()
        .ends.free()
    }

    // The walk goes from one function to any other: it reads short lists, and not the code of the whole module.
    private mtd listCalls(module: *const IrModule, summaries: *const BorrowSummaries, workers: u32)
        where ends .calls
        where ends .ends
    {
        let count = cast(u32, module.functions.count)
        let parts = workers == 1 ? 1_u32 : CallParts
        .partSize = Math.max((count + parts - 1) / parts, 1)
        .calls.clear()
        .calls.resize(parts)
        .named.clear()
        .named.resize(parts)
        .ends.resize(count)
        Driver.forEachIndex(parts, workers, func|me, module, summaries, count|(part: u64)
        {
            var lister = CallLister{summaries: summaries}
            lister.linked.resize(count)
            let first = Math.min(cast(u32, part) * me.partSize, count)
            for i in first until Math.min(first + me.partSize, count)
            {
                lister.read(ref module.functions[i].code, i)
                me.ends[i] = cast(u32, lister.calls.count)
            }

            me.calls[part] = #move lister.calls
            me.named[part] = #move lister.namers
        })
        .namers.clear()
        for ref part in .named
        {
            .namers.add(part.toSlice())
        }
    }

    // Follows the next call of the function being visited, or ends its visit.
    private mtd advance()
    {
        let visit   = .walk.current()
        let callees = .calleesOf(visit.item)
        if visit.step < callees.count
        {
            let callee = callees[visit.step]
            visit.step += 1
            if .walk.isMet(callee)
            {
                .walk.meet(callee)
            }
            else
            {
                .walk.enter(callee, 0)
            }

            return
        }

        let count = .walk.leave()
        if count != 0
        {
            .starts.add(cast(u32, .functions.count))
        }

        for count
        {
            .functions.add(.walk.takeMember())
        }
    }
}

// Lists the functions that the code of others calls or gives the address of.
private struct CallLister
{
    summaries: *const BorrowSummaries
    calls:     Array!{u32}     // Those of each function, one after the other
    linked:    Array!{u32}     // Last function that leads to each one plus one
    namers:    Array!{u32}     // As in [[CallGroups]]
}

private impl CallLister
{
    mtd read(code: *const Array!{IrInst}, source: u32)
    {
        var isNamer = false
        for ref inst in code
        {
            switch inst.op
            {
            case .GlobalAddress:
                isNamer = isNamer or .summaries.isVariable(inst.imm)

                // The description of the type comes before the methods.
                for i in 1 until MaxMethods
                {
                    let found = .summaries.functionAt(inst.imm + i * 8)
                    if found == NoValue
                    {
                        break
                    }

                    .add(source, found)
                }

            case .Call:
                .add(source, inst.a)
                let drop = .summaries.droppers[inst.a]
                if drop != NoValue
                {
                    .add(source, drop)
                }

            case .FuncAddress:
                .add(source, inst.a)

            default:
                break
            }
        }

        if isNamer
        {
            .namers.add(source)
        }
    }

    mtd add(source, callee: u32)
    {
        if .linked[callee] != source + 1
        {
            .linked[callee] = source + 1
            .calls.add(callee)
        }
    }
}
