#global internal

using Core, Swag

// Holds what some bytes of memory can be, at one place of a function.
//
// Bytes that no entry tells about are still what the function found there.
struct BorrowEntry
{
    region:   u32
    stride:   u32     // As in [[Compiler.BorrowPlace]]
    offset:   u64
    first:    u32
    last:     u32
    size:     u64
    set:      PlaceSet     // What the word is, or the places that the bytes were copied from when `isRange` is set
    isRange:  bool
    isWeak:   bool         // The bytes can also be what the other entries tell
    isCall:   bool         // A call wrote them
    isUnsure: bool         // The call read them in what it was given, or does not always write them there
    isLeaked: bool         // Something that is not followed can have copied them
    position: u32          // Where they were written, as in [[Compiler.IrInst]]
    fix:      u8           // As [[Compiler.MovedFix]], for the bytes that were copied
    former:   u32          // What a call had written there before, plus one, or zero
    goal:     PlaceSet     // Where the value that was there has gone, when the bytes are null since it was moved
}

impl BorrowEntry
{
    #[Swag.Inline]
    mtd const place()->BorrowPlace => {.region, .stride, .offset, .first, .last}

    mtd const isBefore(other: *const BorrowEntry)->bool
    {
        return .region != other.region
               ? .region < other.region
               : .offset != other.offset
               ? .offset < other.offset
               : .size != other.size
               ? .size < other.size
               : .stride != other.stride
               ? .stride < other.stride
               : .first != other.first
               ? .first < other.first
               : .last != other.last
               ? .last < other.last
               : not .isRange and other.isRange
    }

    // Returns whether both tell about the same bytes in the same way.
    mtd const isAlike(other: *const BorrowEntry)->bool
    {
        return .region == other.region and
               .offset == other.offset and
               .size == other.size and
               .stride == other.stride and
               .first == other.first and
               .last == other.last and
               .isRange == other.isRange
    }

    // Returns what a word read at `place`, which is in the same region, can be of the one written here.
    //
    // An element that shows itself, at an index that is not known, says nothing of the fields around it.
    mtd const shownTo(table: *BorrowTable, place: BorrowPlace)->PlaceSet
        where ends table
    {
        let isElsewhere = .stride != 0 and not .isRange and .place() != place
        return isElsewhere ? table.without(.set, table.only(.place()), 8) : .set
    }

    // Returns whether some of the bytes can be among `size` bytes at `place`, which is in the same region.
    mtd const touches(place: BorrowPlace, size: u64)->bool
    {
        if .stride == 0 and place.stride == 0
        {
            return .offset < place.offset + #wrap size and place.offset < .offset + #wrap .size
        }

        if (.last | place.last) != 0 and .place().isApart(.size, place, size)
        {
            return false
        }

        // The start of the one can be anywhere in a period of the other.
        let step  = cast(u64, commonStride(.stride, place.stride))
        let ahead = (place.offset - #wrap .offset) % step
        return ahead < .size or step - ahead < size
    }
}

// Returns the place that the word at `place` was copied from. `entry` holds the copy, and `source` is the first place
// of the copied bytes.
private func copiedPlace(entry: *const BorrowEntry, source, place: BorrowPlace)->BorrowPlace
{
    let distance = place.offset - #wrap entry.offset
    var result   = BorrowPlace{source.region, 0, source.offset + #wrap distance}
    if entry.stride != 0
    {
        return result
    }

    // Both places are known, but for the element that is read, or for the one that was copied.
    if place.stride == 0
    {
        return source.after({0, 0, distance})
    }

    if source.stride != 0 or place.last == 0 or source.offset > Swag.U32.Max
    {
        return result
    }

    // Only the bytes of the copy count.
    let low  = Math.max(cast(u64, place.first), entry.offset) - entry.offset + source.offset
    let high = Math.min(cast(u64, place.last), entry.offset + entry.size) - #wrap entry.offset + #wrap source.offset
    if low < high and high <= Swag.U32.Max
    {
        result.first = cast(u32, low)
        result.last  = cast(u32, high)
    }

    return result
}

// The entries of one region at different offsets from which those that are weak are one.
private const MaxParts = 24

// What was done to some bytes after they were copied from their first place.
const NotFixed = 0_u8

// The value is one of those that show themselves: the addresses in it follow it.
const MovedFix = 1_u8

// The same, and the value has its own copy of what it owns.
const CopiedFix = 2_u8

// The bytes of a constant whose words are read one by one, when the one to read is not known.
private const MaxConstant = 1024_u64

// Region of the registers that several instructions write, each one being an offset.
const RegisterRegion = NoValue - 1

// Holds what is known of the memory at one place of a function.
struct BorrowState
{
    entries: Array!{BorrowEntry}     // In the order of the places
}

impl BorrowState
{
    // Returns the index of the first entry at or after an offset of a region.
    mtd const find(region: u32, offset: u64)->u64
    {
        var low, high = 0_u64
        high = .entries.count
        while low < high
        {
            let middle = (low + high) / 2
            let entry  = ref .entries[middle]
            if entry.region < region or entry.region == region and entry.offset < offset
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    // Returns what a register is.
    mtd const register(value: IrValue)->PlaceSet
    {
        let index = .find(RegisterRegion, value)
        let isSet = index < .entries.count and
                    .entries[index].region == RegisterRegion and
                    .entries[index].offset == value
        return isSet ? .entries[index].set : NoPlace
    }

    // Writes a register.
    mtd setRegister(value: IrValue, set: PlaceSet)
        where ends .entries
    {
        let index = .find(RegisterRegion, value)
        let isSet = index < .entries.count and
                    .entries[index].region == RegisterRegion and
                    .entries[index].offset == value
        if set <= NullPlace
        {
            if isSet
            {
                .entries.removeAtOrdered(index)
            }

            return
        }

        if isSet
        {
            .entries[index].set = set
            return
        }

        .entries.insertAt(index, BorrowEntry{region: RegisterRegion, offset: value, size: 1, set: set})
    }

    // Returns what the word at `place` can be. `isOwned` tells that the value around it ends what it points to.
    mtd const read(table: *BorrowTable, place: BorrowPlace, isOwned = false)->PlaceSet
    {
        var result  = NoPlace
        var isTold  = false
        var isEmpty = true
        var index   = .find(place.region, 0)
        while index < .entries.count and .entries[index].region == place.region
        {
            let entry = ref .entries[index]
            index += 1
            if not entry.touches(place, 8)
            {
                continue
            }

            isEmpty = isEmpty and entry.set <= NullPlace
            if place.stride == 0 and
               entry.stride == 0 and
               entry.offset <= place.offset and
               entry.offset + #wrap entry.size >= place.offset + #wrap 8
            {
                isTold = isTold or not entry.isWeak
            }

            if not entry.isRange
            {
                result = table.join(result, entry.shownTo(table, place))
                continue
            }

            if isOwned and entry.fix == CopiedFix
            {
                continue
            }

            // The places are read again in case the table grows.
            for i in table.placesOf(entry.set).count
            {
                var from = table.placesOf(entry.set)[i]
                if from.region == GlobalRegion and
                   from.stride == 0 and
                   (entry.stride | place.stride) != 0 and
                   entry.size <= MaxConstant
                {
                    // Each word is known.
                    let step = commonStride(entry.stride, place.stride)
                    for word in entry.size / 8
                    {
                        let at = entry.offset + word * 8
                        if (at - #wrap place.offset) % step == 0
                        {
                            result = table.join(result, table.found({GlobalRegion, 0, from.offset + word * 8}, isOwned))
                        }
                    }

                    continue
                }

                let step = commonStride(commonStride(from.stride, entry.stride), place.stride)
                from.offset += #wrap (place.offset - #wrap entry.offset)
                if from.last != 0 or place.last != 0
                {
                    from = copiedPlace(entry, table.placesOf(entry.set)[i], place)
                }

                from.stride = step
                from.offset = step != 0 ? from.offset % step : from.offset
                if from.isWord()
                {
                    result = table.join(result, table.found(from, isOwned))
                }
            }
        }

        // What an owned field leads to keeps its name when another block takes its place, unless the field was emptied.
        if not isTold or isOwned and not isEmpty
        {
            result = table.join(result, table.found(place, isOwned))
        }

        return result
    }

    // Returns where the value that was at `place`, whose offset is known, has gone.
    mtd const goalAt(table: *BorrowTable, place: BorrowPlace)->PlaceSet
        where ends table
    {
        for i in .find(place.region, 0) until .entries.count
        {
            let entry = .entries[i]
            if entry.region != place.region or entry.offset > place.offset
            {
                break
            }

            if entry.goal > NullPlace and place.offset - entry.offset < entry.size
            {
                return table.moved(entry.goal, place.offset - entry.offset)
            }
        }

        return NoPlace
    }

    // Forgets what the entries tell about `size` bytes at `place`, whose offset is known.
    mtd cut(table: *BorrowTable, place: BorrowPlace, size: u64)
        where ends .entries
        where ends table
    {
        let end   = place.offset + #wrap size
        var index = .find(place.region, 0)
        while index < .entries.count and
              .entries[index].region == place.region and
              .entries[index].offset < end
        {
            let entry = .entries[index]
            if entry.stride != 0 or entry.offset + #wrap entry.size <= place.offset
            {
                index += 1
                continue
            }

            .entries.removeAtOrdered(index)
            if entry.isRange or entry.set <= NullPlace
            {
                if entry.offset < place.offset
                {
                    var head = entry
                    head.size = place.offset - entry.offset
                    index     += .insert(table, head) ? 1 : 0
                }

                let last = entry.offset + entry.size
                if last > end
                {
                    var tail = entry
                    tail.goal   = table.moved(entry.goal, end - entry.offset)
                    tail.offset = end
                    tail.size   = last - end
                    tail.set    = table.moved(entry.set, end - entry.offset)
                    discard .insert(table, tail)
                }
            }
        }
    }

    // Adds an entry at its place. Returns whether it is a new one, rather than more about the same bytes.
    mtd insert(table: *BorrowTable, entry: BorrowEntry)->bool
        where ends .entries
        where ends table
    {
        var index = .find(entry.region, entry.offset)
        while index < .entries.count and .entries[index].isBefore(ref entry)
        {
            index += 1
        }

        if index < .entries.count and not entry.isBefore(ref .entries[index])
        {
            let known = ref .entries[index]
            known.set      = table.join(known.set, entry.set)
            known.isWeak   = known.isWeak and entry.isWeak
            known.fix      = Math.max(known.fix, entry.fix)
            known.isLeaked = known.isLeaked or entry.isLeaked
            return false
        }

        table.regions[entry.region].isWritten = true
        .entries.insertAt(index, entry)
        return true
    }

    // Adds what some bytes can also be.
    mtd addWeak(table: *BorrowTable, entry: BorrowEntry)
        where ends .entries
        where ends table
    {
        var index = .find(entry.region, entry.offset)
        while index < .entries.count and
              .entries[index].region == entry.region and
              .entries[index].offset == entry.offset
        {
            let known = ref .entries[index]
            if known.isAlike(ref entry)
            {
                let set = table.join(known.set, entry.set)
                if set != known.set
                {
                    known.set      = set
                    known.position = entry.position
                    known.isCall   = entry.isCall
                    known.isUnsure = entry.isUnsure
                }

                known.fix = Math.max(known.fix, entry.fix)

                return
            }

            index += 1
        }

        var added = entry
        added.isWeak = true
        if entry.region > OutsideRegion and entry.stride != AnyWord
        {
            let first = .find(entry.region, 0)
            let last  = .find(entry.region + 1, 0)
            if last - first >= MaxParts
            {
                added.stride = AnyWord
                added.offset = 0
                added.first  = 0
                added.last   = 0
                added.size   = 8
                if entry.isRange
                {
                    added.set = table.moved(added.set, 0, AnyWord)
                }

                for i in reversed(last - first)
                {
                    let known = .entries[first + i]
                    if known.isWeak and known.isRange == entry.isRange
                    {
                        let set = entry.isRange ? table.moved(known.set, 0, AnyWord) : known.set
                        added.set = table.join(added.set, set)
                        added.fix = Math.min(added.fix, known.fix)
                        .entries.removeAtOrdered(first + i)
                    }
                }
            }
        }

        discard .insert(table, added)
    }

    // Forgets everything about a region.
    mtd forget(region: u32)
    {
        let first = .find(region, 0)
        var last  = first
        while last < .entries.count and .entries[last].region == region
        {
            last += 1
        }

        if last != first
        {
            .entries.removeAtOrdered(first, last - first)
        }
    }

    // Returns whether another path tells nothing more.
    private mtd const isSame(other: *const BorrowState)->bool
    {
        if .entries.count != other.entries.count
        {
            return false
        }

        for i in .entries.count
        {
            let known = ref .entries[i]
            let item  = ref other.entries[i]
            if known.set != item.set or
               not known.isAlike(item) or
               item.isWeak and
               not known.isWeak or
               item.isLeaked and
               not known.isLeaked or
               item.fix > known.fix or
               item.former != 0 and
               known.former == 0
            {
                return false
            }
        }

        return true
    }

    // Cuts the null places where the entries of another state start or end, so that both tell the same bytes apart.
    private mtd splitNulls(table: *BorrowTable, other: *const BorrowState)
    {
        var index = 0_u64
        while index < .entries.count
        {
            let item = ref .entries[index]
            index += 1
            if item.set != NullPlace or item.isRange or item.stride != 0 or item.size <= 8
            {
                continue
            }

            let entry = deref item

            // The first of the limits that are inside of it.
            let end = entry.offset + entry.size
            var cut = end
            for i in other.find(entry.region, 0) until other.entries.count
            {
                let known = ref other.entries[i]
                if known.region != entry.region or known.offset >= cut
                {
                    break
                }

                if known.stride == 0
                {
                    let last = known.offset + #wrap known.size
                    cut = known.offset > entry.offset ? known.offset : last > entry.offset and last < cut ? last : cut
                }
            }

            if cut != end
            {
                var tail = entry
                .entries[index - 1].size = cut - entry.offset
                tail.offset = cut
                tail.size   = end - cut
                tail.goal   = table.moved(entry.goal, cut - entry.offset)
                .entries.insertAt(index, tail)
            }
        }
    }

    // Keeps what the memory can be on this path or on another one. Returns whether that says more than before.
    mtd meet(table: *BorrowTable, other: *BorrowState, scratch: *Array!{BorrowEntry})->bool
        where .entries keeps scratch
        where scratch keeps me
        where ends .entries
        where ends other.entries
        where ends scratch
        where ends table
    {
        // Many paths change nothing.
        if .isSame(other)
        {
            return false
        }

        .splitNulls(table, other)
        other.splitNulls(table, me)

        scratch.clear()
        var isMore = false
        var a, b   = 0_u64
        while a < .entries.count or b < other.entries.count
        {
            let isLeft  = b == other.entries.count or a < .entries.count and .entries[a].isBefore(ref other.entries[b])
            let isRight = not isLeft and (a == .entries.count or other.entries[b].isBefore(ref .entries[a]))
            var entry   = isRight ? other.entries[b] : .entries[a]
            if isLeft or isRight
            {
                a += isLeft ? 1 : 0
                b += isRight ? 1 : 0

                // A null on one path only tells nothing more than what was there.
                if entry.set <= NullPlace
                {
                    isMore = isMore or isLeft and not entry.isWeak
                    continue
                }

                isMore       = isMore or isRight or not entry.isWeak and entry.region != RegisterRegion
                entry.isWeak = entry.region != RegisterRegion
            }
            else
            {
                let second = ref other.entries[b]
                let set    = table.join(entry.set, second.set)
                let isWeak = entry.isWeak or second.isWeak
                isMore         = isMore or second.isLeaked and not entry.isLeaked
                entry.isLeaked = entry.isLeaked or second.isLeaked
                entry.former   = entry.former == 0 ? second.former : entry.former
                entry.goal     = entry.goal == second.goal ? entry.goal : NoPlace
                if set != entry.set
                {
                    isMore = true
                    if entry.set <= NullPlace
                    {
                        entry.position = second.position
                        entry.isCall   = second.isCall
                        entry.isUnsure = second.isUnsure
                    }
                }

                isMore       = isMore or isWeak != entry.isWeak
                entry.set    = set
                entry.isWeak = isWeak
                entry.fix    = Math.max(entry.fix, second.fix)
                a            += 1
                b            += 1
            }

            scratch.add(entry)
        }

        swap(ref .entries, scratch)
        return isMore
    }
}
