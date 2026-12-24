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
}

// Relates a region to a part of another one. For `Keeps` and `Shares`, the part is the one of the region itself.
struct RegionLink
{
    kind:   LinkKind
    region: u32     // The other one
    first:  u64     // Part of the region that the link starts from, or of the other one
    size:   u64
    from:   u64     // For `Shares`, start of the part of the other one
    next:   u32
}

// Holds an address that is in a region.
struct RegionWord
{
    offset: u64            // Or [[Compiler.Semantic.AnyOffset]]
    target: u32            // Region that it shows
    shift:  u64            // Where in this region
    size:   u64            // With the count or the type that follows it
    use:    AddressUse
    next:   u32
}

struct Region
{
    up:         u32        // The region that it became, or itself
    type:       TypeId     // Type of what is at its start, or `Invalid`
    flags:      RegionFlags
    root:       u32        // Slot, parameter or symbol of the global
    firstWord:  u32
    wordCount:  u32
    firstLink:  u32
    isShowing:  bool       // It owns nothing that its addresses show
    isLoose:    bool       // It can be any part of what it is inside
    isEmpty:    bool       // What a variable of the function shows before anything is known of it
    isMixed:    bool       // It is perhaps not the variable that it stands for, but something without a name
    isLost:     bool       // It is perhaps something that no link tells the place of
    firstAlias: u32        // Other variables and parameters that it stands for, as in [[Compiler.Semantic.RegionAlias]]
}

// Holds a variable or a parameter that a region stands for beside its first one.
struct RegionAlias
{
    flags: RegionFlags
    root:  u32
    next:  u32
}

private struct RegionPair
{
    first, second: u32
}

// Holds the regions of a function.
struct RegionGraph
{
    regions: Array!{Region}
    words:   Array!{RegionWord}
    links:   Array!{RegionLink}
    aliases: Array!{RegionAlias}

    private pending: Array!{RegionPair}
}

const WholeSize = Swag.U64.Max

// Words of a region above which they are no longer told apart.
private const MaxWords = 64_u32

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
        .words.clear()
        .links.clear()
        .aliases.clear()
    }

    mtd add(flags: RegionFlags, root: u32, type: TypeId)->u32
        where ends .regions
    {
        let index = cast(u32, .regions.count)
        .regions.add(Region{index, type, flags, root, NoValue, 0, NoValue, false, false, false, false, false, NoValue})
        return index
    }

    #[Swag.Inline]
    mtd find(region: u32)->u32
    {
        var at = region
        while .regions[at].up != at
        {
            .regions[at].up = .regions[.regions[at].up].up
            at = .regions[at].up
        }

        return at
    }

    // Returns whether a region has constants only, which never end.
    mtd isFixed(region: u32)->bool
    {
        let item = ref .regions[.find(region)]
        return item.flags == .Fixed and item.firstLink == NoValue and item.firstAlias == NoValue
    }

    // Returns whether a region is one variable or one parameter, and nothing else.
    mtd const isOne(region: u32)->bool
    {
        let item = ref .regions[region]
        return item.flags != .Zero and item.firstAlias == NoValue and not item.isLoose and not item.isMixed
    }

    // Returns whether a link tells where a region is.
    mtd const hasPlace(region: u32)->bool
    {
        var at = .regions[region].firstLink
        while at != NoValue
        {
            if .links[at].kind == .Inside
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
        let start = .find(region)
        let item  = ref .regions[start]
        item.isLost  = item.isLost or not item.isEmpty and item.flags == .Zero and not .hasPlace(start)
        item.isEmpty = false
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
        var at = .regions[start].firstWord
        while at != NoValue
        {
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

    // Tells the type of what is at the start of a region.
    mtd hint(region: u32, type: TypeId)
    {
        let known = ref .regions[.find(region)]
        known.type = known.type == Native.Invalid and type != Native.Void ? type : known.type
    }

    mtd link(region: u32, link: RegionLink)
        where ends .links
    {
        let start = .find(region)
        var at    = .regions[start].firstLink
        while at != NoValue
        {
            let known = ref .links[at]
            if known.kind == link.kind and
               known.region == link.region and
               known.first == link.first and
               known.size == link.size and
               known.from == link.from
            {
                return
            }

            at = known.next
        }

        var added = link
        added.next = .regions[start].firstLink
        .regions[start].firstLink = cast(u32, .links.count)
        .links.add(added)
    }

    // Returns the word at an offset of a region, or `NoValue`.
    mtd const wordOf(start: u32, offset: u64)->u32
    {
        var at = .regions[start].firstWord
        while at != NoValue
        {
            let word = ref .words[at]
            if word.offset == offset or word.offset == AnyOffset
            {
                return at
            }

            at = word.next
        }

        return NoValue
    }

    // Returns the word at an offset of a region, which leads to a region of its own when nothing was there.
    //
    // The elements that follow each other in a region are not told apart.
    mtd wordAt(region: u32, place: u64, types: *const MemoryTypes)->u32
        where ends .aliases
        where ends .links
        where ends .pending
        where ends .regions
        where ends .words
    {
        let start  = .find(region)
        let width  = types.sizeOf(.regions[start].type)
        let offset = place != AnyOffset and width != 0 ? place % width : place
        let known = .wordOf(start, offset)
        if known != NoValue and (offset != AnyOffset or .words[known].offset == AnyOffset)
        {
            return known
        }

        if .regions[start].firstWord != NoValue and (offset == AnyOffset or .regions[start].wordCount >= MaxWords)
        {
            .fold(start)
            .settle()
            return .regions[.find(start)].firstWord
        }

        var fact   = offset == AnyOffset ? types.anyWord(.regions[start].type) : types.wordAt(.regions[start].type, offset)
        fact.use = .regions[start].isShowing and fact.use != .None ? AddressUse.View : fact.use
        return .addWord(start, offset, fact)
    }

    // Adds the word at an offset of a region that has none there.
    mtd addWord(start: u32, offset: u64, fact: AddressWord)->u32
        where ends .links
        where ends .regions
        where ends .words
    {
        let target = .add(.Zero, 0, fact.target)
        let index  = cast(u32, .words.count)
        .words.add(RegionWord{offset, target, 0, fact.size != 0 ? fact.size : 8_u64, fact.use, .regions[start].firstWord})
        .regions[start].firstWord = index
        .regions[start].wordCount += 1
        if .isFixed(start)
        {
            // What a constant shows is a constant.
            .regions[target].flags = .Fixed
            return index
        }

        .regions[target].isEmpty = (fact.use == .View or fact.use == .Up) and (.regions[start].flags == .Local or .regions[start].flags == .Result) and .isOne(start)
        let size = fact.size != 0 ? fact.size : 8_u64
        if fact.use != .Owned
        {
            .link(target, {kind: .Shown, region: start, first: offset, size: size})
        }

        if fact.use == .Owned or fact.use == .Unknown
        {
            .link(target, {kind: .Inside, region: start, first: offset, size: size})
        }

        return index
    }

    // Makes one word of all those of a region.
    private mtd fold(start: u32)
    {
        let first = .regions[start].firstWord
        if first == NoValue
        {
            return
        }

        var at = .words[first].next
        .words[first].next   = NoValue
        .words[first].offset = AnyOffset
        .regions[start].wordCount = 1
        while at != NoValue
        {
            let word = .words[at]
            .joinWords(first, word)
            at = word.next
        }
    }

    private mtd joinWords(into: u32, word: RegionWord)
    {
        let known = ref .words[into]
        known.shift = known.shift == word.shift ? known.shift : AnyOffset
        known.use   = known.use == word.use ? known.use : .Unknown
        .pending.add({known.target, word.target})
    }

    // Makes one region of two, and of what they lead to.
    mtd unite(first, second: u32)
        where ends .aliases
        where ends .pending
    {
        .pending.add({first, second})
        .settle()
    }

    private mtd settle()
    {
        while not .pending.isEmpty()
        {
            let pair = .pending.popBack()
            var into = .find(pair.first)
            var from = .find(pair.second)
            if into == from
            {
                continue
            }

            if .regions[into].wordCount < .regions[from].wordCount
            {
                let other = into
                into = from
                from = other
            }

            let item = .regions[from]
            .regions[from].up = into
            let kept    = ref .regions[into]
            let isMixed = kept.isMixed or item.isMixed or not kept.isEmpty and not item.isEmpty and (kept.flags == .Zero or item.flags == .Zero)
            kept.isLost  = kept.isLost or item.isLost or not kept.isEmpty and not item.isEmpty and
                           (kept.flags == .Zero and not .hasPlace(into) or item.flags == .Zero and not .hasPlace(from))
            kept.isEmpty = kept.isEmpty and item.isEmpty
            kept.isMixed = false
            kept.isLoose   = kept.isLoose or item.isLoose
            kept.isShowing = kept.isShowing and item.isShowing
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

            var other = item.firstAlias
            while other != NoValue
            {
                let next = .aliases[other].next
                .aliases[other].next = kept.firstAlias
                kept.firstAlias = other
                other = next
            }

            // Bytes that never end can be of any type.
            if kept.type == Native.Invalid or kept.flags == .Fixed
            {
                kept.type = item.type
            }
            else if item.type != kept.type and item.flags != .Fixed and item.type != Native.Invalid
            {
                kept.type = Native.Invalid
            }

            var link = item.firstLink
            while link != NoValue
            {
                let next = .links[link].next
                .links[link].next = kept.firstLink
                kept.firstLink = link
                link = next
            }

            var at = item.firstWord
            while at != NoValue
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
                    .regions[into].wordCount += 1
                }

                at = next
            }

            // A word whose place is not known is all of them.
            var isLoose: bool
            at = .regions[into].firstWord
            while at != NoValue
            {
                isLoose = isLoose or .words[at].offset == AnyOffset
                at      = .words[at].next
            }

            if isMixed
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
