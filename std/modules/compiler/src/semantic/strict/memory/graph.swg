#global internal
#global namespace Semantic

using Core

// The places that one function handles, and how they lead to each other.
//
// A region stands for storage: a variable, what a parameter shows, or what an address leads to. Two regions that a variable
// can show in turn become one, so that each address has one region only.

// Tells what a region is.
#[Swag.EnumFlags]
enum RegionFlags: u8
{
    Zero   = 0x00
    Local  = 0x01     // A variable of the function
    Param  = 0x02     // What a parameter shows, or its value
    Global = 0x04     // A variable of the module
    Fixed  = 0x08     // A constant, which never ends
    Given  = 0x10     // A parameter that belongs to the function
    Result = 0x20     // Where the caller, or the handler of an error, reads what the function gives
}

// Names how a region is related to a part of another one.
enum LinkKind: u8
{
    Inside     // It is this part, or something that it owns
    Shown      // It is something that this part shows
    Keeps      // This part shows it
    Shares     // This part shows what the other one does, and owns something else
    Same       // It is the other one, as each region of this type that keeps its words there
    Read       // It can be the other one, for what a call reads
}

// Stands in a link for a part that a store of the function gave, and not a call.
const StoredPart = 1_u64

// Relates a region to a part of another one. For `Keeps` and `Shares`, the part is the one of the region itself.
struct RegionLink
{
    kind:   LinkKind
    region: u32     // The other one
    first:  u64     // Part of the region that the link starts from, or of the other one
    size:   u64
    from:   u64     // For `Shares`, start of the part of the other one. For `Inside`, `StoredPart` when an address of the function was stored
    next:   u32
    told:   u32     // A function of the module made the view: place given to it in [[MemoryChecker.tolds]] plus one, or zero
}

// Tells that a region that only a call reads can be another one.
struct ReadTie
{
    region: u32
    place:  u32
}

// Holds an address that is in a region.
struct RegionWord
{
    offset: u64     // Or [[Compiler.Semantic.AnyOffset]]
    target: u32     // Region that it shows
    shift:  u64     // Where in this region
    size:   u64     // With the count or the type that follows it
    use:    AddressUse
    next:   u32
    isItem: bool     // A list that owns its objects has it
}

struct Region
{
    type:       TypeId     // Type of what is at its start, or `Invalid`
    flags:      RegionFlags
    root:       u32     // Slot, parameter or symbol of the global
    firstWord:  u32
    wordCount:  u32
    outline:    u32     // Region whose words come after its own, as long as the code reads none of them, or `NoValue`
    firstLink:  u32
    isShowing:  bool     // It owns nothing that its addresses show
    isLoose:    bool     // It can be any part of what it is inside
    isEmpty:    bool     // What a variable of the function shows before anything is known of it
    isMixed:    bool     // It is perhaps not the variable that it stands for, but something without a name
    isLost:     bool     // It is perhaps something that no link tells the place of
    isAdrift:   bool     // It is perhaps something that no link leads to at all, not even a view
    isOwner:    bool     // It is the storage of a list that owns the objects of its pointers
    isVaried:   bool     // It stands for objects of several types: `type` is `Invalid`, whatever joins it
    firstType:  u32      // These types, as in [[Compiler.Semantic.RegionType]], or `NoValue` when they are too many
    isOutline:  bool     // It only has the words of several others, which are each one a place
    firstAlias: u32      // Other variables and parameters that it stands for, as in [[Compiler.Semantic.RegionAlias]]
    firstCode:  u32      // Functions that it is the code of, as in [[Compiler.Semantic.RegionCode]]
    changed:    u32      // Last time that it became another region, or that it stopped being a constant
    isMade:     bool     // A call of the function gave it, and it can show what the function puts there
    isTold:     bool     // A callee gives or keeps the bytes of the numbers that it has
    isCarved:   bool     // Trusted code made it from what it is inside, which has no such type
    isChoice:   bool     // It is what a value shows that can show each of the places it is inside
    isSealed:   bool     // It is behind an interface marked `Swag.SelfContained`: it is none of the things that its holder owns
}

// Holds one of the types of the objects that a region stands for, or `Invalid` for an object that no address with a type shows.
struct RegionType
{
    type: TypeId
    next: u32
}

// Holds a variable or a parameter that a region stands for beside its first one.
struct RegionAlias
{
    flags: RegionFlags
    root:  u32
    next:  u32
}

// Holds a function that a closure can run.
struct RegionCode
{
    function: u32     // In the program
    next:     u32
}

private struct RegionPair
{
    first, second: u32
}

// Holds the regions of a function.
struct RegionGraph
{
    regions:     Array!{Region}
    ups:         Array!{u32}     // By region: the one that it became, or itself. Apart from them, since everything asks for it
    words:       Array!{RegionWord}
    links:       Array!{RegionLink}
    aliases:     Array!{RegionAlias}
    regionTypes: Array!{RegionType}
    codes:       Array!{RegionCode}
    readTies:    Array!{ReadTie}
    steps:       u64     // Work done for the function, which has a limit
    unions:      u64     // Times that two regions became one
    clock:       u32     // Counts what changes in the regions
    limit:       u64

    private outlines:  MarkTable     // By type: the region with the words of those that the code does not name
    private isMerging: bool          // The regions are not the same object: they are put together to have fewer of them
    private pending:   Array!{RegionPair}
    private known:     MarkTable     // By what a link says: the region that has it, and its number
    private wordsAt:   MarkTable     // By region and offset: the word, for the regions that have more than [[Compiler.Semantic.FewWords]]
}

// Lists numbers of words or of links, each one having the next.
//
// A walk reads what comes after an item before it gives this item, and what the code between two items adds at the start of the
// list is not seen.
struct GraphChain!{T}
{
    items: *const Array!{T}
    first: u32     // Or `NoValue`
}

impl GraphChain
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: u32))
        when not ptr
    {
        scope(Up)
        {
            var at = .first
            while at != NoValue
            {
                let current = at
                at = .items[current].next
                scope(Down)
                {
                    #inject(stmt, item = current, break = break to Up, continue = break to Down)
                }
            }
        }
    }
}

// Remembers for which types a search reached each region, each one being a bit.
struct RegionGoals
{
    private goals:  Array!{u64}
    private visits: RegionVisits
}

impl RegionGoals
{
    // Starts a new search among `count` regions.
    mtd start(count: u64)
    {
        .visits.start(count)
    }

    // Remembers a region for some types. Returns those that did not have it.
    mtd add(region: u32, goals: u64)->u64
    {
        if region >= .goals.count
        {
            .goals.resize(Math.max(region + 1_u64, 2 * .goals.count))
        }

        let known = .visits.add(region) ? 0_u64 : .goals[region]
        .goals[region] = known | goals
        return goals & ~known
    }
}

// Tells which regions a search already met, and forgets them all at once.
struct RegionVisits
{
    private stamps: Array!{u32}
    private stamp:  u32
}

impl RegionVisits
{
    // Starts a new search among `count` regions.
    mtd start(count: u64)
    {
        if .stamp == Swag.U32.Max
        {
            .stamps.clear()
            .stamp = 0
        }

        .grow(count)
        .stamp += 1
    }

    private mtd grow(count: u64)
    {
        if count > .stamps.count
        {
            .stamps.resize(Math.max(count, 2 * .stamps.count))
        }
    }

    mtd const contains(region: u32)->bool => region < .stamps.count and .stamps[region] == .stamp

    // Remembers a region, which can be newer than the search. Returns false when it was there.
    mtd add(region: u32)->bool
    {
        if region >= .stamps.count
        {
            .grow(region + 1)
        }

        let slot = ref .stamps[region]
        if deref slot == .stamp
        {
            return false
        }

        deref slot = .stamp
        return true
    }
}

const WholeSize = Swag.U64.Max

// Words of a region above which they are no longer told apart.
const MaxWords = 1024_u32

// Words of a region that a search reads one after the other.
private const FewWords = 12_u32

// Stands for the offset of the word at the start of an outline, which shows nothing: the words of each region that has this
// outline end with it.
const HeadOffset = AnyOffset - 1

// Adds a number to a key. The key is spread before, so that a small number does not undo a small key.
#[Swag.Inline]
func mixed(key, part: u64)->u64
{
    let result = ((key * #wrap 0xFF51AFD7ED558CCD) ^ part) * #wrap 0x9E3779B97F4A7C15
    return result ^ result >> 32
}

// Returns a number that two links with the same content have, and that others can have too.
private func linkKey(start, goal: u32, link: *const RegionLink)->u64
{
    var result = cast(u64, start) << 32 | goal
    for part in [link.first, link.size, link.from, cast(u64, cast(u8, link.kind))]
    {
        result = mixed(result, part)
    }

    return link.told ? mixed(result, link.told) : result
}

// Returns the sum of two offsets, one of which can be unknown.
#[Swag.Inline]
func shifted(first, second: u64)->u64
    where never writes => first == AnyOffset or second == AnyOffset ? AnyOffset : first + #wrap second

// Returns whether two parts of a region have a byte in common.
func meets(first, firstSize, second, secondSize: u64)->bool
{
    if first == AnyOffset or second == AnyOffset
    {
        return true
    }

    let isBefore = firstSize != WholeSize and first + #wrap firstSize <= second and first <= second
    let isAfter  = secondSize != WholeSize and second + #wrap secondSize <= first and second <= first
    return not isBefore and not isAfter
}

impl RegionGraph
{
    mtd clear()
    {
        .regions.clear()
        .ups.clear()
        .words.clear()
        .links.clear()
        .aliases.clear()
        .regionTypes.clear()
        .codes.clear()
        .readTies.clear()
        .known.clear()
        .wordsAt.clear()
        .outlines.clear()
        .steps = 0
        .clock = 0
    }

    // Returns whether the function needs more work than its size allows. What is known of it is then not whole.
    #[Swag.Inline]
    mtd const isOver()->bool => .steps > .limit

    mtd add(flags: RegionFlags, root: u32, type: TypeId)->u32
        where ends .regions
    {
        let index = cast(u32, .regions.count)
        .steps += 1
        .ups.add(index)
        .regions.add(Region{type, flags, root, NoValue, 0, NoValue, NoValue, false, false, false, false, false, false, false, false, NoValue, false, NoValue, NoValue, 0, 0})
        return index
    }

    #[Swag.Inline]
    mtd find(region: u32)->u32
    {
        let up = .ups[region]
        return up == region ? region : .findUp(region)
    }

    // Does the same for a region that became another one, and makes the way there shorter.
    private mtd findUp(region: u32)->u32
    {
        let ups = .ups.toSlice()
        var at  = region
        var up  = ups[at]
        while up != at
        {
            let next = ups[up]
            ups[at] = next
            at      = next
            up      = ups[at]
        }

        return at
    }

    // Returns whether a region has constants only, which never end.
    mtd isFixed(region: u32)->bool
    {
        let item = ref .regions[.find(region)]
        return item.flags == .Fixed and
               item.firstLink == NoValue and
               item.firstAlias == NoValue and
               not item.isMixed and
               not item.isLost
    }

    // Returns whether a region is one variable or one parameter, and nothing else.
    mtd const isOne(region: u32)->bool
    {
        let item = ref .regions[region]
        return item.flags != .Zero and item.firstAlias == NoValue and not item.isLoose and not item.isMixed
    }

    // Adds the code of a function.
    mtd addCode(function: u32)->u32
    {
        let region = .add(.Fixed, 0, Native.Invalid)
        .codes.add({function, NoValue})
        .regions[region].firstCode = cast(u32, .codes.count) - 1
        return region
    }

    // Returns whether a region has the code of functions that are all known.
    mtd const isKnownCode(region: u32)->bool
    {
        let item = ref .regions[region]
        return item.firstCode != NoValue and
               item.flags == .Fixed and
               not item.isMixed and
               not item.isLost and
               not .hasPlace(region)
    }

    // Returns whether a link tells where a region is, or what shows it with `isShown`.
    mtd const hasPlace(region: u32, isShown = false)->bool
    {
        var at = .regions[region].firstLink
        while at != NoValue
        {
            if .links[at].kind == .Inside or .links[at].kind == .Same or isShown and .links[at].kind == .Shown
            {
                return true
            }

            at = .links[at].next
        }

        return false
    }

    // Adds a place where a region can be, beside those that are known.
    mtd putInside(region: u32, link: RegionLink)
        where ends .links
    {
        let start  = .find(region)
        let item   = ref .regions[start]
        let isLate = not item.isEmpty and item.flags == .Zero
        item.isLost   = item.isLost or isLate and not .hasPlace(start)
        item.isAdrift = item.isAdrift or isLate and not .hasPlace(start, isShown: true)
        item.isEmpty  = false
        .link(start, link)
    }

    // Remembers that a region is perhaps something without a name, as what its addresses show then.
    private mtd mix(region: u32)
    {
        let start = .find(region)
        if .regions[start].isMixed
        {
            return
        }

        .regions[start].isMixed = true
        .touch(start)
        var at = .regions[start].firstWord
        while at != NoValue
        {
            if .words[at].offset == HeadOffset
            {
                at = .words[at].next
                continue
            }

            let shown = .find(.words[at].target)
            if .regions[shown].isEmpty
            {
                .regions[shown].isEmpty = false
            }
            else
            {
                .mix(shown)
            }

            at = .words[at].next
        }
    }

    // Tells the type of what is at the start of a region. Bytes say nothing of a region whose types are known.
    mtd hint(region: u32, type: TypeId)
    {
        let known = ref .regions[.find(region)]
        known.type = known.type == Native.Invalid and
                     not (known.isVaried and isByte(type)) and
                     type != Native.Void ? type : known.type
    }

    mtd link(region: u32, link: RegionLink)
        where ends .links
    {
        let start = .find(region)
        let goal  = .find(link.region)
        let key   = linkKey(start, goal, ref link)
        let entry = .known.find(key)
        .steps += 1
        if entry != Swag.U64.Max and entry >> 32 == start
        {
            let known = ref .links[entry & 0xFFFFFFFF]
            if known.kind == link.kind and
               .find(known.region) == goal and
               known.first == link.first and
               known.size == link.size and
               known.from == link.from and
               known.told == link.told
            {
                return
            }
        }

        .known.set(key, cast(u64, start) << 32 | .links.count)
        var added = link
        added.next = .regions[start].firstLink
        .regions[start].firstLink = cast(u32, .links.count)
        .links.add(added)
        .clock += 1
        if .regions[start].flags == .Fixed
        {
            .regions[start].changed = .clock
        }
    }

    // Remembers that a region is not what it was.
    mtd touch(region: u32)
    {
        .clock += 1
        .regions[region].changed = .clock
    }

    // Leaves one link of those that say the same, now that no region joins another one.
    mtd trim()
    {
        .known.clear()
        .steps += .links.count
        for ref region, i in .regions where .ups[i] == i
        {
            var last = NoValue
            var at   = region.firstLink
            while at != NoValue
            {
                let link = ref .links[at]
                let next = link.next
                link.region = .find(link.region)
                let key = linkKey(cast(u32, i), link.region, link)
                if last != NoValue and .known.contains(key)
                {
                    .links[last].next = next
                }
                else
                {
                    .known.set(key, 1)
                    last = at
                }

                at = next
            }
        }
    }

    // Returns whether a region has an address, by itself or in its outline.
    mtd const hasWords(start: u32)->bool
    {
        let at = .regions[start].firstWord
        return at != NoValue and (.words[at].offset != HeadOffset or .words[at].next != NoValue)
    }

    // Returns the first address of a region, which an outline has after its head.
    private mtd const firstOwn(start: u32)->u32
    {
        let item = ref .regions[start]
        return item.isOutline ? .words[item.firstWord].next : item.firstWord
    }

    // Returns the region that has the words of a new one, whose type leads to many others. Most of these regions are never read, and
    // each one of a type has the same words, but for the addresses without a type, which each region keeps.
    //
    // Returns the region itself when it already is something else.
    mtd outlineOf(region: u32, type: TypeId)->u32
        where ends .links
        where ends .regions
    {
        let start = .find(region)
        let item  = ref .regions[start]
        if item.outline != NoValue
        {
            return item.outline
        }

        if item.firstWord != NoValue or
           item.flags != .Zero or
           item.isShowing or
           item.isOwner or
           item.isOutline or
           item.type != type
        {
            return start
        }

        let known  = .outlines.find(type)
        let result = known != Swag.U64.Max ? cast(u32, known) : .add(.Zero, 0, type)
        if known == Swag.U64.Max
        {
            .outlines.set(type, result)
            .regions[result].isOutline = true
            .regions[result].firstWord = cast(u32, .words.count)
            .words.add(RegionWord{HeadOffset, result, 0, 0, .None, NoValue})
        }

        .regions[start].outline   = result
        .regions[start].firstWord = .regions[result].firstWord
        .link(result, {kind: .Same, region: start, size: WholeSize})
        return result
    }

    // Tells that the words of an outline are the ones of another region too: what they show is one of several things.
    mtd shareOutline(region: u32)
    {
        var at = .firstOwn(region)
        while at != NoValue
        {
            let word   = .words[at]
            let target = .find(word.target)
            let item   = ref .regions[target]
            if item.flags == .Zero
            {
                item.isLost   = item.isLost or not .hasPlace(target) or word.use != .Owned and word.use != .Unknown
                item.isAdrift = true
                item.isMixed  = false
                .mix(target)
            }

            at = word.next
        }
    }

    // Gives a region the words of its outline, since something names one of them or joins it with another one.
    private mtd open(start: u32)
        where ends .links
        where ends .words
    {
        let outline = .regions[start].outline
        if outline == NoValue
        {
            return
        }

        .regions[start].outline = NoValue
        let head = .regions[outline].firstWord
        if .regions[start].firstWord == head
        {
            .regions[start].firstWord = NoValue
        }
        else
        {
            var last = .regions[start].firstWord
            while .words[last].next != head
            {
                last = .words[last].next
            }

            .words[last].next = NoValue
        }

        var added: Array!{u32}
        var at = .words[head].next
        while at != NoValue
        {
            added.add(at)
            at = .words[at].next
        }

        for index in reversed(added.count)
        {
            var word = .words[added[index]]
            let fact = AddressWord{offset: word.offset, size: word.size, use: word.use}
            word.next = .regions[start].firstWord
            .regions[start].firstWord = cast(u32, .words.count)
            .words.add(word)
            .countWord(start, .regions[start].firstWord)
            .linkWord(start, .find(word.target), word.offset, fact)
        }
    }

    // Returns the numbers of the words of a region, and of the links to it.
    mtd const wordsOf(region: u32)->GraphChain!{RegionWord} => .wordsFrom(.regions[region].firstWord)
    mtd const linksOf(region: u32)->GraphChain!{RegionLink} => .linksFrom(.regions[region].firstLink)

    mtd const wordsFrom(first: u32)->GraphChain!{RegionWord} => {ref .words, first}
    mtd const linksFrom(first: u32)->GraphChain!{RegionLink} => {ref .links, first}

    // Returns the word at an offset of a region, or `NoValue`.
    mtd const wordOf(start: u32, offset: u64)->u32
    {
        if .regions[start].wordCount > FewWords
        {
            let exact = .wordsAt.find(mixed(start, offset))
            let known = exact != Swag.U64.Max ? exact : .wordsAt.find(mixed(start, AnyOffset))
            if known != Swag.U64.Max
            {
                return cast(u32, known)
            }

            let outline = .regions[start].outline
            return outline != NoValue ? .wordOf(outline, offset) : NoValue
        }

        var at = .regions[start].firstWord
        while at != NoValue
        {
            let word = ref .words[at]
            if word.offset == offset or word.offset == AnyOffset
            {
                return at
            }

            if word.offset == HeadOffset
            {
                let outline = .regions[start].outline
                if outline != NoValue and .regions[outline].wordCount > FewWords
                {
                    return .wordOf(outline, offset)
                }
            }

            at = word.next
        }

        return NoValue
    }

    // Counts a word that a region just received, and names its place when there are too many to read them all.
    private mtd countWord(start, index: u32)
    {
        .regions[start].wordCount += 1
        let count = .regions[start].wordCount
        if count == FewWords + 1
        {
            let end = .regions[start].outline != NoValue ? .regions[.regions[start].outline].firstWord : NoValue
            var at  = .firstOwn(start)
            while at != end
            {
                .wordsAt.set(mixed(start, .words[at].offset), at)
                at = .words[at].next
            }
        }
        else if count > FewWords
        {
            .wordsAt.set(mixed(start, .words[index].offset), index)
        }
    }

    // Returns the word at an offset of a region, which leads to a region of its own when nothing was there.
    //
    // The elements that follow each other in a region are not told apart.
    mtd wordAt(region: u32, place: u64, types: *MemoryTypes)->u32
        where ends .aliases
        where ends .links
        where ends .pending
        where ends .regions
        where ends .words
    {
        let start = .find(region)
        .open(start)
        let width  = types.sizeOf(.regions[start].type)
        let rest   = place != AnyOffset and width != 0 ? place % width : place
        var offset = rest
        var known  = .wordOf(start, offset)
        if known == NoValue
        {
            // The words that a region has are at the place that the elements of an array share.
            offset = types.sharedPlace(.regions[start].type, rest).first
            known  = offset != rest ? .wordOf(start, offset) : NoValue
        }

        if known != NoValue and (offset != AnyOffset or .words[known].offset == AnyOffset)
        {
            if .words[known].offset == AnyOffset
            {
                .widen(start, known, offset, .factAt(start, offset, types), types)
            }

            return known
        }

        let fact = .factAt(start, offset, types)
        if .hasWords(start) and (offset == AnyOffset or .regions[start].wordCount >= MaxWords)
        {
            .fold(start)
            .settle()
            let next  = .find(start)
            let whole = .firstOwn(next)
            .widen(next, whole, offset, fact, types)
            return whole
        }

        let index = .addWord(start, offset, fact)
        if types.isSealed(fact.type)
        {
            .regions[.words[index].target].isSealed = true
        }

        if offset == AnyOffset and fact.target == Native.Invalid
        {
            .addTargets(.words[index].target, .regions[start].type, types)
        }

        return index
    }

    // Returns what the type of a region says of the address at an offset.
    private mtd factAt(start: u32, offset: u64, types: *MemoryTypes)->AddressWord
    {
        var fact = offset == AnyOffset ? types.anyWord(.regions[start].type) : types.wordAt(.regions[start].type, offset)
        fact.use = .regions[start].isShowing and fact.use != .None ? AddressUse.View : fact.use
        if .regions[start].isOwner and fact.use == .View
        {
            fact.use    = .Owned
            fact.isItem = true
        }

        return fact
    }

    // Adds what the type says of one more address to the word that stands for all those of a region.
    private mtd widen(start, index: u32, offset: u64, fact: AddressWord, types: *MemoryTypes)
        where ends .links
    {
        let target = .find(.words[index].target)
        if fact.use == .None or .isFixed(target)
        {
            return
        }

        let word = ref .words[index]
        word.use = word.use == fact.use or word.use == .None ? fact.use : .Unknown
        if offset == AnyOffset and fact.target == Native.Invalid
        {
            .addTargets(target, .regions[start].type, types)
        }
        else
        {
            .addType(target, fact.target)
        }

        .linkWord(start, target, AnyOffset, {offset: AnyOffset, size: 8, use: fact.use})
    }

    // Does the same for an address without a type, which a region keeps for itself beside its outline.
    mtd ownWordAt(region: u32, offset: u64, types: *MemoryTypes)->u32
        where ends .aliases
        where ends .links
        where ends .pending
        where ends .regions
        where ends .words
    {
        let start = .find(region)
        if .regions[start].outline == NoValue
        {
            return .wordAt(start, offset, types)
        }

        let known = .wordOf(start, offset)
        if known != NoValue
        {
            return known
        }

        let fact  = types.wordAt(.regions[start].type, offset)
        let index = .addWord(start, offset, fact)
        if types.isSealed(fact.type)
        {
            .regions[.words[index].target].isSealed = true
        }

        return index
    }

    // Adds the word at an offset of a region that has none there.
    mtd addWord(start: u32, offset: u64, fact: AddressWord)->u32
        where ends .links
        where ends .regions
        where ends .words
    {
        let target = .add(.Zero, 0, fact.target)
        let index  = cast(u32, .words.count)
        .words.add(RegionWord{offset, target, 0, fact.size != 0 ? fact.size : 8_u64, fact.use, .firstOwn(start), fact.isItem})
        .regions[target].isOwner = fact.isList
        if .regions[start].isOutline
        {
            .words[.regions[start].firstWord].next = index
        }
        else
        {
            .regions[start].firstWord = index
        }

        .countWord(start, index)
        if .isFixed(start)
        {
            // What a constant shows is a constant.
            .regions[target].flags = .Fixed
            return index
        }

        .regions[target].isEmpty = (fact.use == .View or fact.use == .Up) and
                                   (.regions[start].flags == .Local or .regions[start].flags == .Result) and
                                   .isOne(start)
        .linkWord(start, target, offset, fact)
        return index
    }

    // Adds the types of what all the addresses of a value show. An address without a type tells nothing.
    private mtd addTargets(region: u32, type: TypeId, types: *MemoryTypes)
        where ends .regionTypes
    {
        let targets = types.targetsOf(type)
        if targets.count < 2
        {
            return
        }

        for target in targets
        {
            if .regions[region].type == Native.Invalid and not .regions[region].isVaried
            {
                .regions[region].type = target
            }
            else
            {
                .addType(region, target)
            }
        }
    }

    // Tells that a region stands for objects of one more type, which is `Invalid` for one that no address with a type shows.
    mtd addType(region: u32, type: TypeId)
        where ends .regionTypes
    {
        const MaxTypes = 16
        let item = ref .regions[region]
        if not item.isVaried
        {
            if item.type == type
            {
                return
            }

            let first = item.type
            item.type     = Native.Invalid
            item.isVaried = true
            .regionTypes.add({first, NoValue})
            .regionTypes.add({type, cast(u32, .regionTypes.count) - 1})
            item.firstType = cast(u32, .regionTypes.count) - 1
            return
        }

        if item.firstType == NoValue
        {
            return
        }

        var at    = item.firstType
        var count = 0
        while at != NoValue
        {
            if .regionTypes[at].type == type
            {
                return
            }

            at    = .regionTypes[at].next
            count += 1
        }

        if count >= MaxTypes
        {
            item.firstType = NoValue
            return
        }

        .regionTypes.add({type, item.firstType})
        item.firstType = cast(u32, .regionTypes.count) - 1
    }

    // Adds the types of a region to those of the one that it becomes.
    private mtd joinTypes(into: u32, item: *const Region)
        where ends .regionTypes
    {
        let kept      = ref .regions[into]
        let isUnknown = kept.type == Native.Invalid and not kept.isVaried
        if isUnknown and not .isMerging
        {
            kept.type      = item.type
            kept.isVaried  = item.isVaried
            kept.firstType = item.firstType
            return
        }

        if not item.isVaried
        {
            if item.type != Native.Invalid or .isMerging
            {
                .addType(into, item.type)
            }

            return
        }

        if item.firstType == NoValue
        {
            kept.type      = Native.Invalid
            kept.isVaried  = true
            kept.firstType = NoValue
            return
        }

        var at = item.firstType
        while at != NoValue
        {
            let known = .regionTypes[at]
            .addType(into, known.type)
            at = known.next
        }
    }

    // Tells what a word shows that a region has it.
    private mtd linkWord(start, target: u32, offset: u64, fact: AddressWord)
        where ends .links
    {
        let size = fact.size != 0 ? fact.size : 8_u64
        if fact.use != .Owned
        {
            .link(target, {kind: .Shown, region: start, first: offset, size: size})
        }

        if fact.use == .Owned or fact.use == .Unknown
        {
            .link(target, {kind: .Inside, region: start, first: offset, size: size})
        }
    }

    // Makes one word of all those of a region.
    private mtd fold(start: u32)
    {
        let first = .firstOwn(start)
        if first == NoValue or .words[first].offset == HeadOffset
        {
            return
        }

        .isMerging = true
        let end = .regions[start].outline != NoValue ? .regions[.regions[start].outline].firstWord : NoValue
        var at  = .words[first].next
        .words[first].next        = end
        .words[first].offset      = AnyOffset
        .regions[start].wordCount = 1
        while at != end
        {
            let word = .words[at]
            .joinWords(first, word)
            at = word.next
        }
    }

    private mtd joinWords(into: u32, word: RegionWord)
    {
        let known = ref .words[into]
        known.shift  = known.shift == word.shift ? known.shift : AnyOffset
        known.use    = known.isItem or word.isItem ? .Owned : known.use == word.use ? known.use : .Unknown
        known.isItem = known.isItem or word.isItem
        .pending.add({known.target, word.target})
    }

    // Tells that the pointers of a region belong to a list that owns their objects.
    private mtd ownItems(start: u32)
        where ends .links
    {
        .open(start)
        var at = .regions[start].firstWord
        while at != NoValue
        {
            let word = ref .words[at]
            if word.use == .View
            {
                word.use    = .Owned
                word.isItem = true
                .link(.find(word.target), {kind: .Inside, region: start, first: word.offset, size: word.size})
            }

            at = word.next
        }
    }

    // Makes one region of two, and of what they lead to.
    mtd unite(first, second: u32)
        where ends .aliases
        where ends .pending
    {
        .pending.add({first, second})
        .settle()
    }

    // Does the same for two regions that are perhaps not the same object: the type of one tells nothing of the other.
    mtd merge(first, second: u32)
        where ends .aliases
        where ends .pending
    {
        .isMerging = true
        .unite(first, second)
    }

    private mtd settle()
    {
        defer .isMerging = false
        while not .pending.isEmpty()
        {
            let pair = .pending.popBack()
            .steps += 1
            var into = .find(pair.first)
            var from = .find(pair.second)
            if into == from
            {
                continue
            }

            // The outline stays when nothing else has words, and nothing names the region.
            let outline = .regions[into].outline != NoValue ? .regions[into].outline : .regions[from].outline
            let isPlain = .regions[into].flags == .Zero and .regions[from].flags == .Zero
            let isAlike = .regions[into].outline == .regions[from].outline or
                          .regions[into].firstWord == NoValue or
                          .regions[from].firstWord == NoValue
            if outline != NoValue and not (isPlain and isAlike)
            {
                .open(into)
                .open(from)
            }

            if .regions[into].wordCount < .regions[from].wordCount
            {
                let other = into
                into = from
                from = other
            }

            let item = .regions[from]
            .ups[from] = into
            .unions    += 1
            .touch(into)
            let kept = ref .regions[into]
            let head = item.outline != NoValue ? .regions[item.outline].firstWord : NoValue
            if kept.outline == NoValue and item.outline != NoValue
            {
                kept.outline   = item.outline
                kept.firstWord = head
            }

            // Bytes that never end can be of any type, which tells nothing of the other ones.
            let isKeptBytes = kept.flags == .Fixed and not kept.isMixed and not kept.isLost
            let isBytes     = item.flags == .Fixed and not item.isMixed and not item.isLost
            if isKeptBytes
            {
                kept.type      = item.type
                kept.isVaried  = item.isVaried
                kept.firstType = item.firstType
            }
            else if not isBytes
            {
                .joinTypes(into, ref item)
            }

            let isKnown = kept.isMixed and item.isMixed     // What the two show is mixed already
            let isMixed = kept.isMixed or item.isMixed or not kept.isEmpty and not item.isEmpty and (kept.flags == .Zero or item.flags == .Zero)
            let isBoth = not kept.isEmpty and not item.isEmpty
            kept.isLost    = kept.isLost or item.isLost or isBoth and (kept.flags == .Zero and not .hasPlace(into) or item.flags == .Zero and not .hasPlace(from))
            kept.isAdrift  = kept.isAdrift or item.isAdrift or isBoth and (kept.flags == .Zero and not .hasPlace(into, isShown: true) or item.flags == .Zero and not .hasPlace(from, isShown: true))
            kept.isEmpty   = kept.isEmpty and item.isEmpty
            kept.isMixed   = isKnown
            kept.isLoose   = kept.isLoose or item.isLoose
            kept.isCarved  = kept.isCarved or item.isCarved
            kept.isTold    = kept.isTold or item.isTold
            kept.isChoice  = kept.isChoice or item.isChoice
            kept.isMade    = kept.isMade or item.isMade
            kept.isShowing = kept.isShowing and item.isShowing
            kept.isSealed  = kept.isSealed and item.isSealed
            let isOwner = kept.isOwner != item.isOwner
            kept.isOwner = kept.isOwner or item.isOwner
            if item.flags != .Zero
            {
                if kept.flags == .Zero
                {
                    kept.flags = item.flags
                    kept.root  = item.root
                }
                else
                {
                    .aliases.add(RegionAlias{item.flags, item.root, kept.firstAlias})
                    kept.firstAlias = cast(u32, .aliases.count) - 1
                }
            }

            var code = item.firstCode
            while code != NoValue
            {
                let next = .codes[code].next
                .codes[code].next = kept.firstCode
                kept.firstCode    = code
                code = next
            }

            var other = item.firstAlias
            while other != NoValue
            {
                let next = .aliases[other].next
                .aliases[other].next = kept.firstAlias
                kept.firstAlias      = other
                other = next
            }

            var link = item.firstLink
            while link != NoValue
            {
                let next = .links[link].next
                .links[link].next = kept.firstLink
                kept.firstLink    = link
                link = next
            }

            var at = item.firstWord
            while at != head
            {
                let next  = .words[at].next
                let known = .wordOf(into, .words[at].offset)
                if known != NoValue
                {
                    .joinWords(known, .words[at])
                }
                else
                {
                    .words[at].next = .regions[into].firstWord
                    .regions[into].firstWord = at
                    .countWord(into, at)
                }

                at = next
            }

            // A word whose place is not known is all of them.
            let isNamed = .regions[into].wordCount > FewWords
            var isLoose = isNamed and .wordsAt.contains(mixed(into, AnyOffset))
            at = isNamed ? NoValue : .regions[into].firstWord
            while at != NoValue and .words[at].offset != HeadOffset
            {
                isLoose = isLoose or .words[at].offset == AnyOffset
                at      = .words[at].next
            }

            if isOwner
            {
                .ownItems(into)
            }

            if isMixed and not isKnown
            {
                .mix(into)
            }

            if isLoose and .regions[into].wordCount > 1 or .regions[into].wordCount > MaxWords
            {
                .fold(into)
            }
        }
    }
}
