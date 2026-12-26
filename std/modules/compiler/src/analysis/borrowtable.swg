#global internal

using Core

// Names where an address leads.
enum RegionKind: u8
{
    Global        // A variable or a constant of the module, at the offset it has there
    Outside       // Memory that a call reaches, and that its caller knows nothing of
    Context       // The context of the thread, a word at offset zero
    Slot          // Stack variable `index` of the function
    Parameter     // What parameter `index` points to
    Code          // The code of function `index`
    Result        // What the call at instruction `index` returned, when nothing tells where it comes from
    Content       // What the address found in memory, at `offset` of region `parent`, points to
}

// Holds a piece of memory that the code of a function can reach.
struct BorrowRegion
{
    kind:       RegionKind
    depth:      u8       // Number of addresses to read before reaching it
    isOwned:    bool     // It is what the value in `root` owns, and that ends with it
    index:      u32
    root:       u32     // Region where the first of these addresses is
    parent:     u32
    stride:     u32     // As in [[Compiler.BorrowPlace]]
    offset:     u64
    first:      u32
    last:       u32
    firstChild: u32      = NoValue
    next:       u32      = NoValue     // Another content of the same parent
    contents:   u32                    // Regions that this root leads to
    start:      PlaceSet = NoPlace     // The set of its first address, once something asked for it
    isWritten:  bool                   // The function wrote in it, on one path or another
    isForeign:  bool                   // Unknown code gave it, and the function never lent it to a call
}

// Holds an address: `offset` bytes after the start of a region, plus any number of times `stride`.
//
// The element of an array whose length is known is between two offsets, so it is never a field beside the array.
struct BorrowPlace
{
    region: u32
    stride: u32     // Zero when the offset is known
    offset: u64
    first:  u32     // Lowest offset of the address, with a stride and a known end
    last:   u32     // The one just after its highest offset, or zero when nothing tells the end
}

impl BorrowPlace
{
    // Returns whether an address can be stored there: what is read at any byte is text or numbers.
    #[Swag.Inline]
    mtd const isWord()->bool => (.stride | .offset) & 7 == 0

    // Returns whether the address can be at any word of its region.
    #[Swag.Inline]
    mtd const isWhole()->bool => .stride == AnyWord and .offset == 0 and .last == 0

    // Returns whether `size` bytes there and `otherSize` ones at another address of the region are always apart, as
    // far as the bounds tell.
    mtd const isApart(size: u64, other: BorrowPlace, otherSize: u64)->bool
    {
        if .last == 0 and other.last == 0 or .stride != 0 and .last == 0 or other.stride != 0 and other.last == 0
        {
            return false
        }

        // An offset below the start of the region is a very large one.
        let low      = .last != 0 ? .first : .offset
        let high     = .last != 0 ? cast(u64, .last) : .offset + #wrap 1
        let otherLow = other.last != 0 ? other.first : other.offset
        let otherEnd = other.last != 0 ? cast(u64, other.last) : other.offset + #wrap 1
        if Math.max(low, otherLow) > Swag.U32.Max
        {
            return false
        }

        return high - 1 + #wrap size <= otherLow or otherEnd - 1 + #wrap otherSize <= low
    }

    // Returns the address as far from this one as `by` is from the start of its region.
    mtd const after(by: BorrowPlace)->BorrowPlace
    {
        let sum = .offset + #wrap by.offset
        if (.stride | by.stride) == 0
        {
            return {.region, 0, sum}
        }

        let step   = commonStride(.stride, by.stride)
        var result = BorrowPlace{.region, step, sum % step}
        if .last == 0 and by.last == 0 or .stride != 0 and .last == 0 or by.stride != 0 and by.last == 0
        {
            return result
        }

        let low  = (.last != 0 ? .first : .offset) + #wrap (by.last != 0 ? by.first : by.offset)
        let room = (.last != 0 ? .last - .first : 1_u32) + #wrap (by.last != 0 ? by.last - by.first : 1_u32) - #wrap 1
        if low <= Swag.U32.Max and low + room <= Swag.U32.Max
        {
            result.first = cast(u32, low)
            result.last  = cast(u32, low + room)
        }

        return result
    }

    // Returns whether another address is one of these. Bytes do not stand for words.
    #[Swag.Inline]
    mtd const covers(other: BorrowPlace)->bool
    {
        return .stride == 0
               ? .offset == other.offset and other.stride == 0
               : other.stride % .stride == 0 and
                 other.offset % .stride == .offset and
                 (.last == 0 or
                  other.last != 0 and
                  other.first >= .first and
                  other.last <= .last or
                  other.stride == 0 and
                  other.offset >= .first and
                  other.offset < .last) and
                 (.isWord() or not other.isWord())
    }

    #[Swag.Inline]
    {
        func opEquals(me, other: BorrowPlace)->bool
        {
            return .region == other.region and
                   .stride == other.stride and
                   .offset == other.offset and
                   .first == other.first and
                   .last == other.last
        }
    }

    mtd const isBefore(other: *const BorrowPlace)->bool
    {
        return .region != other.region
               ? .region < other.region
               : .isWord() != other.isWord()
               ? .isWord()
               : .offset != other.offset
               ? .offset < other.offset
               : .stride != other.stride
               ? .stride < other.stride
               : .first != other.first
               ? .first < other.first
               : .last < other.last
    }
}

// Refers to the addresses that a value can be, on one path or another.
alias PlaceSet = u32

// The value is a number.
const NoPlace: PlaceSet = 0

// The value is null, or an address that leads nowhere known.
const NullPlace: PlaceSet = 1

// Region of the variables of the module.
const GlobalRegion = 0_u32

// Region of the memory that only a called function knows.
const OutsideRegion = 1_u32

// Region of the first stack variable.
const FirstRoot = 3_u32

// Region of the word that holds the context of the thread.
const ContextRegion = 2_u32

private struct SetRecord
{
    first, count: u32
    hash:         u32
    next:         u32     // Another set of the same bucket
}

// Remembers the join of two sets.
private struct JoinRecord
{
    a, b, result: PlaceSet
}

// Stride of an address that can be at any word of its region.
const AnyWord = 8_u32

// The addresses read one after another from which the rest of a chain is one region.
private const MaxDepth = 3_u8

// The regions behind one root from which they are all one: the nodes of a tree have no end.
private const MaxContents = 16

// The same, once they are only told apart by the word of the root that leads to them.
private const MaxFolded = 48

// The distinct offsets of one region that a set keeps.
private const MaxOffsets = 4

private const Buckets = 256

// Holds the regions of one function, and the sets of addresses that its values can be.
//
// A set is kept once, so that two of them are the same when their numbers are.
struct BorrowTable
{
    regions:   Array!{BorrowRegion}
    constants: maybe *const BorrowSummaries     // What the data of the module holds
    hasMerged: bool                  // A root has just got too many contents, and the function is to be looked at again
    keepsRead: bool                  // Fill the lists after this
    read:      Array!{u64}           // Places of the data of the module whose content the analysis used
    queries:   Array!{ViewQuery}     // What it asked the functions that look for a value of a type
    found:     Array!{u32}           // Functions that it found somewhere else than in the calls of the code

    private
    {
        merged:    Array!{MergeLevel}     // Level of each root, from the first one
        lowest:    MergeLevel             // Level of the others
        items:     Array!{BorrowPlace}
        sets:      Array!{SetRecord}
        buckets:   [Buckets] u32
        work:      Array!{BorrowPlace}
        chosen:    Array!{BorrowPlace}
        joined:    [Buckets] JoinRecord     // The last joins, by what they are made of
        hasJoined: bool     // One of them is known
        isCovered: Array!{bool}
    }
}

// Tells how the contents of a root are kept apart.
enum MergeLevel: u8
{
    Apart      // By every address read on the way
    Folded     // By the word of the root that leads to them
    Merged     // Not at all
}

// Returns the largest stride that both `a` and `b` are a multiple of.
func commonStride(a, b: u64)->u32
{
    var x, y = 0_u64
    x = a
    y = b
    while y != 0
    {
        let rest = x % y
        x = y
        y = rest
    }

    return x > 0x4000_0000 ? 1_u32 : cast(u32, x)
}

// Returns whether every address of a set is in another one. Both are in their order.
private func holdsAll(places, items: [..] const BorrowPlace)->bool
{
    if items.count > places.count
    {
        return false
    }

    var at = 0_u64
    for ref item in items
    {
        while at < places.count and places[at].isBefore(item)
        {
            at += 1
        }

        if at == places.count or places[at] != deref item
        {
            return false
        }
    }

    return true
}

impl BorrowTable
{
    // Starts with no region besides those that always exist.
    //
    // The roots keep their level when the table is for the same function, and it is never below `lowest`.
    mtd clear(isSame: bool, lowest: MergeLevel)
        where ends .regions
        where ends .sets
    {
        .hasMerged = false
        if not isSame
        {
            .lowest = lowest
            .merged.clear()
        }

        // Most functions make a few sets, so only their places are cleared.
        for ref set in .sets
        {
            .buckets[(set.hash ^ set.hash >> 15) % Buckets] = NoValue
        }

        if .hasJoined or .sets.isEmpty()
        {
            for i in cast(u64, Buckets)
            {
                .buckets[i] = NoValue
                .joined[i]  = {}
            }
        }

        .hasJoined = false
        .regions.clear()
        .items.clear()
        .sets.clear()

        .regions.add(BorrowRegion{kind: .Global, root: GlobalRegion})
        .regions.add(BorrowRegion{kind: .Outside, root: OutsideRegion})
        .regions.add(BorrowRegion{kind: .Context, root: ContextRegion})
        .sets.add(SetRecord{next: NoValue})
        .sets.add(SetRecord{next: NoValue})
    }

    // Adds a region that no other one leads to.
    mtd addRoot(kind: RegionKind, index: u32)->u32
        where ends .regions
    {
        let result = cast(u32, .regions.count)
        .regions.add(BorrowRegion{kind: kind, index: index, root: result})
        return result
    }

    // Returns the addresses of a set.
    #[Swag.Inline]
    mtd const placesOf(set: PlaceSet)->[..] const BorrowPlace
    {
        let record = ref .sets[set]
        return record.count == 0 ? [] : .items.toSlice()[record.first until record.first + record.count]
    }

    // Returns the set of one address.
    mtd only(place: BorrowPlace)->PlaceSet
        where ends .items
        where ends .sets
        where ends .work
    {
        .work.clear()
        .work.add(place)
        return .keepSettled()
    }

    // Returns the set of the addresses of two others.
    mtd join(a, b: PlaceSet)->PlaceSet
        where ends .chosen
        where ends .isCovered
        where ends .items
        where ends .sets
        where ends .work
    {
        if a == b or b <= NullPlace
        {
            return Math.max(a, a <= NullPlace ? b : a)
        }

        if a <= NullPlace
        {
            return b
        }

        let known = ref .joined[(a * #wrap 31 + #wrap b) % Buckets]
        if known.a == a and known.b == b
        {
            return known.result
        }

        var result = a
        if not holdsAll(.placesOf(a), .placesOf(b))
        {
            result = .mergeInto(.placesOf(a), .placesOf(b)) ? .keep() : .keepSettled()
        }

        deref known = {a, b, result}
        .hasJoined  = true
        return result
    }

    // Writes in `work` the addresses of two sets, in their order. Returns whether both have some in the same region:
    // otherwise, there is nothing to settle.
    private mtd mergeInto(left, right: [..] const BorrowPlace)->bool
    {
        .work.clear()
        var a, b  = 0_u64
        var meets = false
        while a < left.count and b < right.count
        {
            meets = meets or left[a].region == right[b].region
            if right[b].isBefore(ref left[a])
            {
                .work.add(right[b])
                b += 1
            }
            else
            {
                .work.add(left[a])
                a += 1
            }
        }

        .work.add(left[a to])
        .work.add(right[b to])
        return meets
    }

    // Returns the addresses `offset` bytes after others, plus any number of times `stride`.
    #[Swag.Inline]
    mtd moved(set: PlaceSet, offset: u64, stride: u32 = 0)->PlaceSet
        where ends .chosen
        where ends .isCovered
        where ends .items
        where ends .sets
        where ends .work => .movedBy(set, {0, stride, offset, 0, 0})

    // Returns the addresses as far from others as `by` is from the start of its region.
    mtd movedBy(set: PlaceSet, by: BorrowPlace)->PlaceSet
        where ends .chosen
        where ends .isCovered
        where ends .items
        where ends .sets
        where ends .work
    {
        if set <= NullPlace or by.offset == 0 and by.stride == 0
        {
            return set
        }

        .work.clear()
        for ref place in .placesOf(set)
        {
            .work.add(place.after(by))
        }

        return .keep()
    }

    // Returns a set without its addresses in `size` bytes after those of another one.
    mtd without(set, places: PlaceSet, size: u64)->PlaceSet
        where ends .chosen
        where ends .isCovered
        where ends .items
        where ends .sets
        where ends .work
    {
        var isMet = false
        .work.clear()
        for place in .placesOf(set)
        {
            var isInside = false
            for from in .placesOf(places) where from.region == place.region
            {
                isInside = isInside or
                           from.stride != 0 or
                           place.stride != 0 or
                           place.offset - #wrap from.offset < size
            }

            isMet = isMet or isInside
            if not isInside
            {
                .work.add(place)
            }
        }

        return not isMet ? set : .work.isEmpty() ? NullPlace : .keep()
    }

    // Returns the region of the code of a function.
    mtd codeOf(function: u32)->u32
        where ends .regions
    {
        for i in .regions.count
        {
            if .regions[i].kind == .Code and .regions[i].index == function
            {
                return cast(u32, i)
            }
        }

        return .addRoot(.Code, function)
    }

    // Returns the addresses that the function finds at `place`, when it starts.
    //
    // What a constant holds is known.
    mtd found(place: BorrowPlace, isOwned: bool)->PlaceSet
        where ends .items
        where ends .merged
        where ends .regions
        where ends .sets
        where ends .work
    {
        let known = unwrap .constants
        if place.region != GlobalRegion or place.stride != 0 or .isVariable(place.offset)
        {
            let target = .content(place, isOwned)
            let start  = .regions[target.region].start
            if start != NoPlace and .placesOf(start)[0] == target
            {
                return start
            }

            let result = .only(target)
            .regions[target.region].start = result
            return result
        }

        .noteRead(place.offset)
        let function = known.functionAt(place.offset)
        if function != NoValue
        {
            return .only({.codeOf(function), 0, 0})
        }

        let target = known.targetAt(place.offset)
        return target == Swag.U64.Max ? NullPlace : .only({GlobalRegion, 0, target})
    }

    // Returns whether the program can change what is at a place of the data.
    mtd isVariable(offset: u64)->bool
    {
        let known  = unwrap .constants
        let result = known.isVariable(offset)
        if not result and known.isAtEnd(offset)
        {
            // Another variable can come right after.
            .noteRead(offset)
        }

        return result
    }

    // Notes that the analysis depends on what is at a place of the data.
    #[Swag.Inline]
    mtd noteRead(offset: u64)
    {
        if .keepsRead
        {
            .read.add(offset)
        }
    }

    // Returns the address that the function finds at `place`, when it starts.
    mtd content(place: BorrowPlace, isOwned: bool)->BorrowPlace
        where ends .merged
        where ends .regions
    {
        let parent  = .regions[place.region]
        let root    = .regions[parent.root]
        let isKnown = root.kind == .Slot or root.kind == .Parameter
        if parent.depth >= (isKnown ? MaxDepth : 1_u8) or root.kind == .Outside or root.kind == .Result
        {
            return {place.region, AnyWord, 0}
        }

        if root.kind == .Global and place.stride != 0 and not place.isWhole()
        {
            return .content({place.region, AnyWord, 0}, isOwned)
        }

        let level = isKnown ? .levelOf(parent.root) : MergeLevel.Apart
        if level == .Folded and parent.kind == .Content and (not parent.isOwned or isOwned)
        {
            return {place.region, AnyWord, 0}
        }

        if level == .Folded and parent.kind == .Content and not place.isWhole()
        {
            return .content({place.region, AnyWord, 0}, false)
        }

        if level == .Merged and (place.region != parent.root or place.stride != AnyWord or place.last != 0)
        {
            // What an owned part owns is owned too, and nothing else is.
            let isPart = isOwned and (parent.kind != .Content or parent.isOwned)
            return .content({parent.root, AnyWord, 0}, isPart)
        }

        var child = parent.firstChild
        while child != NoValue
        {
            let known = ref .regions[child]
            if known.offset == place.offset and
               known.stride == place.stride and
               known.first == place.first and
               known.last == place.last and
               known.isOwned == isOwned
            {
                return {child, .restStride(child), 0}
            }

            child = known.next
        }

        let result = cast(u32, .regions.count)
        let next   = parent.firstChild
        let count  = root.contents + 1
        .regions[place.region].firstChild = result
        .regions[parent.root].contents    = count
        if isKnown and count > (level == .Apart ? MaxContents : MaxFolded) and level != .Merged
        {
            while .merged.count <= parent.root
            {
                .merged.add(.Apart)
            }

            .merged[parent.root] = level == .Apart ? .Folded : .Merged
            .hasMerged = true
        }

        .regions.add(BorrowRegion{
            kind: .Content,
            depth: parent.depth + 1,
            isOwned: isOwned,
            root: parent.root,
            parent: place.region,
            stride: place.stride,
            offset: place.offset,
            first: place.first,
            last: place.last,
            next: next})
        return {result, .restStride(result), 0}
    }

    // Returns whether a region is what a call gave, in a register or in a variable that it was lent.
    mtd const isCreated(region: u32)->bool
    {
        let known = ref .regions[region]
        return known.kind == .Result or known.kind == .Content and .regions[known.root].kind == .Slot and not .isOwnedByRoot(region)
    }

    // Returns whether a region is one block that a value owns, and not one of several that the table does not tell apart.
    mtd const isAlone(region: u32)->bool => .isOne(region) and (.regions[region].kind == .Parameter or .regions[region].isOwned)

    // Returns whether a region is one block, and not one of several that the table does not tell apart.
    mtd const isOne(region: u32)->bool
    {
        let known = ref .regions[region]
        var item  = known
        while item.kind == .Content
        {
            if item.stride != 0
            {
                return false
            }

            item = ref .regions[item.parent]
        }

        return known.kind == .Parameter or
               known.kind == .Content and
               .levelOf(known.root) == .Apart
    }

    // Returns whether an address can also be one of those that its region leads to, which the table does not tell apart.
    mtd const isBlurred(place: BorrowPlace)->bool
    {
        let known  = ref .regions[place.region]
        let root   = .regions[known.root].kind
        let isDeep = known.depth >= (root == .Slot or root == .Parameter ? MaxDepth : 1_u8)
        return isDeep and place.isWhole()
    }

    private mtd const levelOf(root: u32)->MergeLevel => root < .merged.count and .merged[root] > .lowest ? .merged[root] : .lowest

    // Returns the stride of an address in a content, which is one when it stands for all those of its root.
    private mtd const restStride(region: u32)->u32
    {
        let content = ref .regions[region]
        let level   = .levelOf(content.root)
        return level == .Folded or level == .Merged and content.stride == AnyWord ? AnyWord : 0
    }

    // Returns whether a region is one that a global only points to: a pool, or a cache, gives it to one user at a time,
    // who writes it again before it reads it. "Any word" also stands for what follows it.
    mtd const isShared(region, stride: u32)->bool
    {
        let known = ref .regions[region]
        return known.kind == .Content and
               .regions[known.root].kind == .Global and
               (stride == AnyWord or not .isOwnedByRoot(region))
    }

    // Returns whether a region is only known as what one of the variables of the module, any of them, leads to.
    mtd const isAnywhere(region: u32)->bool
    {
        let known = ref .regions[region]
        return known.kind == .Content and known.parent == GlobalRegion and known.stride == AnyWord
    }

    // Returns whether everything between the root of a region and it ends with the value in the root.
    mtd const isOwnedByRoot(region: u32)->bool
    {
        var item = ref .regions[region]
        while item.kind == .Content
        {
            if not item.isOwned
            {
                return false
            }

            item = ref .regions[item.parent]
        }

        return true
    }

    // Returns the set of the addresses in `work`.
    private mtd keep()->PlaceSet
    {
        .settle()
        return .keepSettled()
    }

    // Returns the set of the addresses in `work`, which are sorted and as few as they can be.
    private mtd keepSettled()->PlaceSet
    {
        var sum = 0_u64
        for ref place in .work
        {
            // The places are different from each other, so that their order tells nothing.
            const First  = 0x9E37_79B9_7F4A_7C15_u64
            const Second = 0xC2B2_AE3D_27D4_EB4F_u64
            let bounds = cast(u64, place.first) << 32 | place.last
            var item   = (cast(u64, place.region) << 32 | place.stride) * #wrap First
            item = (item ^ item >> 32 ^ place.offset ^ (bounds * #wrap Second)) * #wrap Second
            sum  += #wrap (item ^ item >> 29)
        }

        let hash = cast #wrap (u32, sum ^ sum >> 32)

        let bucket = (hash ^ hash >> 15) % Buckets
        var set    = .buckets[bucket]
        while set != NoValue
        {
            let known = ref .sets[set]
            if known.hash == hash and known.count == .work.count
            {
                var isSame = true
                for i in known.count
                {
                    isSame = isSame and .items[known.first + i] == .work[i]
                }

                if isSame
                {
                    return set
                }
            }

            set = known.next
        }

        let result = cast(PlaceSet, .sets.count)
        .sets.add(SetRecord{cast(u32, .items.count), cast(u32, .work.count), hash, .buckets[bucket]})
        .items.add(.work.toSlice())
        .buckets[bucket] = result
        return result
    }

    // Sorts `work` and removes what it holds twice. Many offsets of one region become one with a stride, and without
    // bounds: those of an address that a loop moves would never stop to grow.
    private mtd settle()
    {
        // Most sets have one address of each region, and are in order.
        var isSettled = true
        for i in 1_u64 until .work.count
        {
            isSettled = isSettled and .work[i - 1].region < .work[i].region
        }

        if isSettled
        {
            return
        }

        for i in 1 until .work.count
        {
            let place = .work[i]
            var at    = i
            while at != 0 and place.isBefore(ref .work[at - 1])
            {
                .work[at] = .work[at - 1]
                at        -= 1
            }

            if at != i
            {
                .work[at] = place
            }
        }

        var kept, from = 0_u64
        while from < .work.count
        {
            let place = .work[from]
            if from + 1 == .work.count or .work[from + 1].region != place.region
            {
                // Most regions have one address in a set.
                .work[kept] = place
                kept        += 1
                from        += 1
                continue
            }

            // One that can be at any word of the region takes the place of the others.
            var isWhole = false
            var isByte  = false
            for i in from until .work.count
            {
                if .work[i].region != place.region
                {
                    break
                }

                isWhole = isWhole or .work[i].isWhole()
                isByte  = isByte or not .work[i].isWord()
            }

            if isWhole
            {
                let first = from
                while from < .work.count and .work[from].region == place.region
                {
                    from += 1
                }

                .work[kept] = {place.region, AnyWord, 0}
                kept        += 1
                if isByte and from - first > 1
                {
                    .work[kept] = {place.region, 1, 0}
                    kept        += 1
                }

                continue
            }

            var end = from
            while end < .work.count and .work[end].region == place.region
            {
                end += 1
            }

            // Those that another one stands for are left out, and the words are told from the bytes.
            for i in from until end
            {
                let item      = .work[i]
                var isCovered = false
                for j in from until end
                {
                    isCovered = isCovered or j != i and .work[j].covers(item) and (j < i or not item.covers(.work[j]))
                }

                .isCovered.add(isCovered)
            }

            for isWord in [true, false]
            {
                var count = 0_u64
                var whole = place
                for i in from until end
                {
                    let item = .work[i]
                    if .isCovered[i - from] or item.isWord() != isWord
                    {
                        continue
                    }

                    whole = count == 0
                            ? item
                            : {item.region, commonStride(commonStride(whole.stride, item.stride), item.offset - #wrap whole.offset), whole.offset}
                    count += 1
                }

                if count > MaxOffsets
                {
                    whole.offset %= whole.stride
                    whole.first  = 0
                    whole.last   = 0
                    .chosen.add(whole)
                    continue
                }

                for i in from until end where not .isCovered[i - from] and .work[i].isWord() == isWord
                {
                    .chosen.add(.work[i])
                }
            }

            for item in .chosen
            {
                .work[kept] = item
                kept        += 1
            }

            from = end
            .chosen.clear()
            .isCovered.clear()
        }

        .work.resize(kept)
    }
}
