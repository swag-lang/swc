#global namespace Swag
#global #[Swag.Safety(.All, false), Swag.Sanity(.All, false)]

// Compiler-owned records live in the borrowing frame. No allocator participates in the guard.
private struct ValueBorrowRecord
{
    next:     maybe *ValueBorrowRecord
    previous: maybe *ValueBorrowRecord
    address:  *void
    size:     u64
    threadId: u64
    epoch:    u64
    location: maybe *const SourceCodeLocation     // The borrower, named by the function name, and where it starts
}

private const ValueBorrowShardCount = 64
private const ValueBorrowPageShift  = 16
private const ValueBorrowWideShard  = ValueBorrowShardCount

// A borrow that fits in one address page only shares a lock with pages of the same hash.
// Ranges spanning pages go in a separate shard, checked in addition to the affected pages.
#[Swag.Align(64)]
private struct ValueBorrowShard
{
    low:  u64
    high: u64     // Inclusive, covering every range published by this shard.
    #[Swag.Align(64)]
    lock: u64
    head: maybe *ValueBorrowRecord
}

// Returns the last byte of a range. A range that wraps the address space ends at its top.
#[Swag.Inline]
private func valueBorrowLast(start, size: u64)->u64 => size - 1_u64 > ~start ? ~0_u64 : start + (size - 1_u64)

// A panic catch starts a new epoch, which tells the records of its caller from the later ones.
// Borrows only read it. Threads that share one start more epochs, which leaves the order intact.
#[Swag.Align(64)]
private struct ValueBorrowEpoch
{
    current: u64
}

private struct ValueBorrowRegistry
{
    extentLock: u64
    published:  u64
    shards:     [ValueBorrowShardCount + 1] ValueBorrowShard
    epochs:     [ValueBorrowShardCount] ValueBorrowEpoch
}

// A conservative address range covering every open borrow.
//
// It has a process-wide storage of its own, so the view generated guards read stays fixed: they
// skip the registry lookup for a write outside it.
private const ValueBorrowBlockShift = 6
private const ValueBorrowBlockCells = 65536
private const ValueBorrowBlockSpan  = 16
const __ValueBorrowShortLimit        = (1_u64 << ValueBorrowBlockShift) + 1

private struct ValueBorrowExtent
{
    low:  u64
    high: u64     // Zero until the first borrow is published.

    // Open borrows too large or wrapping to be marked block by block.
    wide: u64
    pad:  u64

    // Counts, by hashed 64-byte block, the open borrows touching the block or the one after it.
    // A zero count excludes borrows in both blocks when no wide borrow is open.
    // The cells of an address page follow each other, and only change under the lock of its shard.
    blocks: [ValueBorrowBlockCells] u64
}

private const ValueBorrowRegistryKey = 5_u32
private const ValueBorrowExtentKey   = 6_u32

private var g_ValueBorrowRegistryAddress: u64
private var g_ValueBorrowExtentAddress:   u64
private var g_ValueBorrowStorageLock:     u64

// Returns the process storage of 'key', whose address 'cache' keeps for the next calls. Mapped
// storage survives a JIT compiler instance and a native artifact unloading.
#[Swag.Inline]
private func valueBorrowStorage(cache: *u64, key, size: u32)->*void
{
    let known = Swag.atomicLoad(cache)
    return known != 0 ? cast(*void, known) : valueBorrowOpen(cache, key, size)
}

#[Swag.NoInline]
private func valueBorrowOpen(cache: *u64, key, size: u32)->*void
{
    // A hosted program can get a private mapping on each request. Publish only one, even when two
    // threads first reach the guard together, or a write could miss the other thread's records.
    valueBorrowLock(ref g_ValueBorrowStorageLock)
    defer Swag.atomicStore(ref g_ValueBorrowStorageLock, 0)
    let opened = Swag.atomicLoad(cache)
    if opened != 0
    {
        return cast(*void, opened)
    }

    let shared = __hostProcessStorage(key, size)
    if not shared
    {
        __exitError()
    }

    Swag.atomicStore(cache, cast(u64, shared))
    return shared
}

#[Swag.Inline]
private func valueBorrowRegistry()->*ValueBorrowRegistry
    => cast(*ValueBorrowRegistry, valueBorrowStorage(ref g_ValueBorrowRegistryAddress, ValueBorrowRegistryKey, #sizeof(ValueBorrowRegistry)))

#[Swag.Inline]
private func valueBorrowExtent()->*ValueBorrowExtent
    => cast(*ValueBorrowExtent, valueBorrowStorage(ref g_ValueBorrowExtentAddress, ValueBorrowExtentKey, #sizeof(ValueBorrowExtent)))

#[Swag.Inline]
private func valueBorrowLock(lock: *u64)
{
    if Swag.atomicCompareExchange(lock, 0, 1) != 0
    {
        valueBorrowWait(lock)
    }
}

#[Swag.NoInline]
private func valueBorrowWait(lock: *u64)
{
    for
    {
        // Mapped registries can have different virtual addresses in different artifacts.
        // Poll shared bytes, and yield if the holder cannot finish within a short spin.
        var spins: u32
        while Swag.atomicLoad(lock) != 0
        {
            spins += 1
            if spins == 64
            {
                __hostThreadYield()
                spins = 0
            }
        }

        if Swag.atomicCompareExchange(lock, 0, 1) == 0
        {
            return
        }
    }
}

// The shard of a page is also the high part of the cells of its blocks, see 'valueBorrowBlockCell'.
#[Swag.Inline]
private func valueBorrowPageIndex(page: u64)->u64 => (page ^ (page >> 16)) & (cast(u64, ValueBorrowShardCount) - 1_u64)

#[Swag.Inline]
private func valueBorrowShardIndex(start, last: u64)->u64
{
    let page = start >> ValueBorrowPageShift
    return page == last >> ValueBorrowPageShift ? valueBorrowPageIndex(page) : ValueBorrowWideShard
}

#[Swag.Inline]
private func valueBorrowEpoch(registry: *ValueBorrowRegistry, thread: u64)->*u64
{
    let index = (thread ^ (thread >> 2) ^ (thread >> 8)) & (cast(u64, ValueBorrowShardCount) - 1_u64)
    return ref registry.epochs[index].current
}

// Published ranges only widen. Publishing a new shard or a wider range takes the shared
// lock; steady-state registration and removal only touch the owning shard.
#[Swag.NoInline]
private func valueBorrowPublish(registry: *ValueBorrowRegistry, index, start, end: u64)
{
    valueBorrowLock(ref registry.extentLock)
    defer Swag.atomicStore(ref registry.extentLock, 0)
    let extent    = valueBorrowExtent()
    let published = Swag.atomicLoad(ref registry.published)
    let bit       = index == cast(u64, ValueBorrowWideShard) ? 0_u64 : 1_u64 << index
    let oldLow    = Swag.atomicLoad(ref extent.low)
    let oldHigh   = Swag.atomicLoad(ref extent.high)
    let low       = oldHigh == 0 ? start : Swag.min(oldLow, start)
    let high      = Swag.max(oldHigh, end)
    if low != oldLow
    {
        Swag.atomicStore(ref extent.low, low)
    }

    if high != oldHigh
    {
        Swag.atomicStore(ref extent.high, high)
    }

    if published & bit == 0
    {
        Swag.atomicStore(ref registry.published, published | bit)
    }
}

#[Swag.Inline]
private func valueBorrowBlockCell(block: u64)->u64 => (block ^ (block >> 16)) & (cast(u64, ValueBorrowBlockCells) - 1_u64)

// Returns whether the lock of its own shard protects every block that a borrow marks: its own, and the
// one before the first, so a write ending in the first block of the borrow is seen from the write's own first block.
#[Swag.Inline]
private func valueBorrowIsPaged(start, last: u64)->bool
{
    #assert(ValueBorrowBlockCells >> (ValueBorrowPageShift - ValueBorrowBlockShift) == ValueBorrowShardCount)
    let before = start - #wrap (1_u64 << ValueBorrowBlockShift)
    return before >> ValueBorrowPageShift == last >> ValueBorrowPageShift and
           (last >> ValueBorrowBlockShift) - #wrap (start >> ValueBorrowBlockShift) < cast(u64, ValueBorrowBlockSpan)
}

// Marks or clears the blocks of a borrow for which 'valueBorrowIsPaged' holds, under the lock of its shard.
#[Swag.Inline]
private func valueBorrowMark(extent: *ValueBorrowExtent, start, last, delta: u64)
{
    let first  = start >> ValueBorrowBlockShift
    let final  = last >> ValueBorrowBlockShift
    if first == final
    {
        // A paged range cannot start in block zero: its wrapped predecessor is outside its small page span.
        let before = ref extent.blocks[valueBorrowBlockCell(first - #wrap 1_u64)]
        let own    = ref extent.blocks[valueBorrowBlockCell(first)]
        Swag.atomicStore(before, Swag.atomicLoad(before) + #wrap delta)
        Swag.atomicStore(own, Swag.atomicLoad(own) + #wrap delta)
        return
    }

    for var block = first - #wrap 1_u64; block <= final; block += 1_u64
    {
        let cell = ref extent.blocks[valueBorrowBlockCell(block)]
        Swag.atomicStore(cell, Swag.atomicLoad(cell) + #wrap delta)
    }
}

// Does it for the other ones, whose blocks can belong to two shards. No shard can be locked.
#[Swag.NoInline]
private func valueBorrowMarkApart(registry: *ValueBorrowRegistry, start, size, delta: u64)
{
    if size == 0
    {
        return
    }

    let extent = valueBorrowExtent()
    let first  = start >> ValueBorrowBlockShift
    let last   = valueBorrowLast(start, size) >> ValueBorrowBlockShift
    if size - 1_u64 > ~start or last - first >= cast(u64, ValueBorrowBlockSpan)
    {
        discard Swag.atomicAdd(ref extent.wide, delta)
        return
    }

    for var block = first == 0 ? 0_u64 : first - 1_u64; block <= last; block += 1_u64
    {
        let page  = block >> (ValueBorrowPageShift - ValueBorrowBlockShift)
        let shard = ref registry.shards[valueBorrowPageIndex(page)]
        let cell  = ref extent.blocks[valueBorrowBlockCell(block)]
        valueBorrowLock(ref shard.lock)
        Swag.atomicStore(cell, Swag.atomicLoad(cell) + #wrap delta)
        Swag.atomicStore(ref shard.lock, 0)
    }
}

// Takes a record out of its shard, which is locked. The marks of its blocks stay.
#[Swag.Inline]
private func valueBorrowUnlink(shard: *ValueBorrowShard, record: *ValueBorrowRecord)
{
    if record.previous
    {
        record.previous.next = record.next
    }
    else
    {
        Swag.atomicStore(cast(*u64, ref shard.head), cast(u64, record.next))
    }

    if record.next
    {
        record.next.previous = record.previous
    }

    record.size = 0
}

// The open borrow a write ran into, copied out of its shard for the safety report.
private struct ValueBorrowConflict
{
    address:  u64
    size:     u64
    location: maybe *const SourceCodeLocation
}

// Both native artifacts and JIT calls share their registry with their callees.
#[Swag.NoInline]
func __valueBorrowEnter(storage: *void, address: *void, size: u64, location: *const SourceCodeLocation)
{
    let registry = valueBorrowRegistry()
    let thread   = __hostCurrentThreadId()
    let record   = cast(*ValueBorrowRecord, storage)
    record.address  = address
    record.size     = size
    record.location = location
    record.threadId = thread
    record.epoch    = Swag.atomicLoad(valueBorrowEpoch(registry, thread)) + 1

    let start   = cast(u64, address)
    let last    = valueBorrowLast(start, size)
    let index   = valueBorrowShardIndex(start, last)
    let shard   = ref registry.shards[index]
    let isPaged = valueBorrowIsPaged(start, last)
    if not isPaged
    {
        valueBorrowMarkApart(registry, start, size, 1)
    }

    valueBorrowLock(ref shard.lock)
    if isPaged
    {
        valueBorrowMark(valueBorrowExtent(), start, last, 1)
    }

    let low  = Swag.atomicLoad(ref shard.low)
    let high = Swag.atomicLoad(ref shard.high)
    if high == 0 or start < low or last > high
    {
        let newLow = high == 0 ? start : Swag.min(low, start)
        let end    = last == ~0_u64 ? last : last + 1
        valueBorrowPublish(registry, index, start, end)
        Swag.atomicStore(ref shard.low, newLow)
        Swag.atomicStore(ref shard.high, Swag.max(high, last))
    }

    record.previous = null
    record.next     = shard.head
    if shard.head
    {
        shard.head.previous = record
    }

    Swag.atomicStore(cast(*u64, ref shard.head), cast(u64, record))
    Swag.atomicStore(ref shard.lock, 0)
}

#[Swag.NoInline]
func __valueBorrowLeave(storage: *void)
{
    let record = cast(*ValueBorrowRecord, storage)

    // A resume boundary can return normally after panic cleanup removed its record.
    if record.size == 0
    {
        return
    }

    let registry = valueBorrowRegistry()
    let start    = cast(u64, record.address)
    let size     = record.size
    let last     = valueBorrowLast(start, size)
    let shard    = ref registry.shards[valueBorrowShardIndex(start, last)]
    let isPaged  = valueBorrowIsPaged(start, last)
    valueBorrowLock(ref shard.lock)
    valueBorrowUnlink(shard, record)
    if isPaged
    {
        valueBorrowMark(valueBorrowExtent(), start, last, ~0_u64)
    }

    Swag.atomicStore(ref shard.lock, 0)
    if not isPaged
    {
        valueBorrowMarkApart(registry, start, size, ~0_u64)
    }
}

#[Swag.NoInline]
private func valueBorrowResetShard(registry: *ValueBorrowRegistry, shard: *ValueBorrowShard, thread, checkpoint: u64)
{
    if Swag.atomicLoad(cast(*u64, ref shard.head)) == 0
    {
        return
    }

    valueBorrowLock(ref shard.lock)
    defer Swag.atomicStore(ref shard.lock, 0)
    var current = shard.head
    while current
    {
        if current.threadId != thread or current.epoch <= checkpoint
        {
            current = current.next
            continue
        }

        // Clearing the marks can need the locks of other shards. Other threads can change the
        // list meanwhile, so read it again from its start.
        let start = cast(u64, current.address)
        let size  = current.size
        valueBorrowUnlink(shard, current)
        Swag.atomicStore(ref shard.lock, 0)
        valueBorrowMarkApart(registry, start, size, ~0_u64)
        valueBorrowLock(ref shard.lock)
        current = shard.head
    }
}

// A panic can leave generated frames without running their deferred cleanup.
#[Swag.NoInline]
func __valueBorrowReset(checkpoint: u64 = 0)
{
    let registry = valueBorrowRegistry()
    let thread   = __hostCurrentThreadId()
    var shards   = Swag.atomicLoad(ref registry.published)
    while shards != 0
    {
        let index = Swag.trailingZeros(shards)
        valueBorrowResetShard(registry, ref registry.shards[index], thread, checkpoint)
        shards &= shards - 1
    }

    valueBorrowResetShard(registry, ref registry.shards[ValueBorrowWideShard], thread, checkpoint)
}

private func valueBorrowOverlaps(shard: *ValueBorrowShard, start, size: u64, found: *ValueBorrowConflict)->bool
{
    // Disjoint ranges miss without observing the filter or touching the lock's cache line.
    let low = Swag.atomicLoad(ref shard.low)
    if start > Swag.atomicLoad(ref shard.high) or (start < low and low - start >= size)
    {
        return false
    }

    if Swag.atomicLoad(cast(*u64, ref shard.head)) == 0
    {
        return false
    }

    valueBorrowLock(ref shard.lock)
    defer Swag.atomicStore(ref shard.lock, 0)
    var current = shard.head
    while current
    {
        let borrowed = cast(u64, current.address)

        // Subtractions avoid an overflowing end address, including erased byte views.
        if start >= borrowed ? start - borrowed < current.size : borrowed - start < size
        {
            // Copied under the lock: the report reads it after another thread may close it.
            found.address  = cast(u64, current.address)
            found.size     = current.size
            found.location = current.location
            return true
        }

        current = current.next
    }

    return false
}

private func valueBorrowCandidates(start, size, published: u64)->u64
{
    if size - 1_u64 > ~start
    {
        return published
    }

    let first = start >> ValueBorrowPageShift
    let last  = (start + size - 1_u64) >> ValueBorrowPageShift
    if last - first >= cast(u64, ValueBorrowShardCount)
    {
        return published
    }

    var mask: u64
    for page in first until last + 1
    {
        mask |= 1_u64 << valueBorrowPageIndex(page)
    }

    return published & mask
}

// A borrow marks the block before it too. One cell therefore suffices for
// any write that fits in its first two blocks, including an aligned pair.
#[Swag.Inline]
private func valueBorrowBlockIsClear(extent: *ValueBorrowExtent, start: u64)->bool
{
    let cell = valueBorrowBlockCell(start >> ValueBorrowBlockShift)
    return (Swag.atomicLoad(ref extent.wide) | Swag.atomicLoad(ref extent.blocks[cell])) == 0
}

// Keep just the short write test at the store. A cold mapping, a larger write or a possible
// overlap still goes through the full guard, including the exact range comparison.
//
// When it holds, no borrow touches a byte from the address to the end of the next block, at least
// Block + 1 bytes: the compiler shares the answer with other writes in these bytes.
#[Swag.Inline]
func __valueBorrowIsApart(address: *void, size: u64)->bool
{
    const Block = 1_u64 << ValueBorrowBlockShift

    // Even from the last byte of a block a write of Block + 1 still fits.
    if size <= Block + 1 { return __valueBorrowIsApartSmall(address) }
    return __valueBorrowIsApartLarge(address, size)
}

// The caller has already checked that the write is larger than the short filter's limit.
#[Swag.Inline]
func __valueBorrowIsApartLarge(address: *void, size: u64)->bool
{
    const Block = 1_u64 << ValueBorrowBlockShift
    if size > 2 * Block or size > 2 * Block - (cast(u64, address) & (Block - 1))
    {
        return false
    }

    return __valueBorrowIsApartSmall(address)
}

// For a write no larger than [[Swag.__ValueBorrowShortLimit]], one cell covers all of its bytes.
#[Swag.Inline]
func __valueBorrowIsApartSmall(address: *void)->bool
{
    let known = Swag.atomicLoad(ref g_ValueBorrowExtentAddress)
    return known != 0 and valueBorrowBlockIsClear(cast(*ValueBorrowExtent, known), cast(u64, address))
}

// Returns whether no open borrow touches a range, which a loop is about to write. It can also be false when the range wraps.
#[Swag.NoInline]
private func valueBorrowIsFree(start, size: u64)->bool
{
    // Marks are read up to this size. The records tell for larger ranges.
    const MaxMarked = 1024_u64

    if size == 0 or size - 1 > ~start
    {
        return false
    }

    let known = Swag.atomicLoad(ref g_ValueBorrowExtentAddress)
    if known != 0
    {
        let extent = cast(*ValueBorrowExtent, known)
        if not valueBorrowMayOverlap(extent, start, size)
        {
            return true
        }

        if size <= MaxMarked
        {
            // Each cell tells about its block and the next one.
            let last = (start + (size - 1)) >> ValueBorrowBlockShift
            var held = Swag.atomicLoad(ref extent.wide)
            for var block = start >> ValueBorrowBlockShift; block <= last; block += 2
            {
                held |= Swag.atomicLoad(ref extent.blocks[valueBorrowBlockCell(block)])
            }

            if held == 0
            {
                return true
            }
        }
    }

    var found: ValueBorrowConflict
    discard valueBorrowExtent()
    return not valueBorrowFind(start, size, ref found)
}

// Makes the full test of a write for which the short one does not hold. It returns false, so that a guard ends by a jump here.
#[Swag.NoInline]
func __valueBorrowStore(address: *void, size: u64, location: maybe *const SourceCodeLocation)->bool
{
    if not location
    {
        return valueBorrowIsFree(cast(u64, address), size)
    }

    __valueBorrowWrite(address, size, location)
    return false
}

// A write outside the extent cannot touch any open borrow. A cold cache says nothing about
// the other modules in the process, so the first write looks up their shared extent too.
#[Swag.NoInline]
func __valueBorrowWrite(address: *void, size: u64, location: *const SourceCodeLocation, cache: maybe *u64 = null)
{
    let start = cast(u64, address)
    let known = Swag.atomicLoad(ref g_ValueBorrowExtentAddress)
    if cache or size != 0 and (known == 0 or valueBorrowMayOverlap(cast(*ValueBorrowExtent, known), start, size))
    {
        valueBorrowCheck(start, size, location, cache)
    }
}

#[Swag.Inline]
private func valueBorrowMayOverlap(extent: *ValueBorrowExtent, start, size: u64)->bool
{
    // The upper end is exclusive unless the borrow reaches the last address.
    let high = Swag.atomicLoad(ref extent.high)
    if start >= high and high != ~0_u64
    {
        return false
    }

    let low = Swag.atomicLoad(ref extent.low)
    if start < low and low - start >= size
    {
        return false
    }

    return size > 1_u64 << ValueBorrowBlockShift or not valueBorrowBlockIsClear(extent, start)
}

// Keep the registry lookup, its locks and the storage for a report off the common path.
#[Swag.NoInline]
private func valueBorrowCheck(start, size: u64, location: *const SourceCodeLocation, cache: maybe *u64)
{
    let extent = valueBorrowExtent()
    if cache and Swag.atomicLoad(cache) == 0
    {
        Swag.atomicStore(cache, cast(u64, extent))
    }

    if size == 0
    {
        return
    }

    var found: ValueBorrowConflict
    if valueBorrowFind(start, size, ref found)
    {
        valueBorrowPanic(start, size, ref found, location)
    }
}

// Looks in the registry for an open borrow that touches a range, which is not empty.
private func valueBorrowFind(start, size: u64, found: *ValueBorrowConflict)->bool
{
    let registry = valueBorrowRegistry()
    let wide     = ref registry.shards[ValueBorrowWideShard]
    if Swag.atomicLoad(cast(*u64, ref wide.head)) != 0 and valueBorrowOverlaps(wide, start, size, found)
    {
        return true
    }

    // A write inside one page needs just its shard, including when the page was never published.
    const PageSize = 1_u64 << ValueBorrowPageShift
    if size <= PageSize - (start & (PageSize - 1))
    {
        return valueBorrowOverlaps(ref registry.shards[valueBorrowPageIndex(start >> ValueBorrowPageShift)], start, size, found)
    }

    var candidates = valueBorrowCandidates(start, size, Swag.atomicLoad(ref registry.published))
    while candidates != 0
    {
        let index = Swag.trailingZeros(candidates)
        if valueBorrowOverlaps(ref registry.shards[index], start, size, found)
        {
            return true
        }

        candidates &= candidates - 1
    }

    return false
}

// Appends text to a fixed report buffer, cutting it at the buffer's end.
private func valueBorrowAppend(buffer: [..] u8, at: *u64, text: maybe string)
{
    if not text
    {
        return
    }

    for i in text.count
    {
        if deref at >= buffer.count
        {
            return
        }

        buffer[deref at] = text[i]
        deref at         += 1
    }
}

private func valueBorrowAppendNumber(buffer: [..] u8, at: *u64, value: u64)
{
    var digits: [24] u8
    __utoa(ref digits[0], value)
    valueBorrowAppend(buffer, at, cast(string, Swag.makeSlice(ref digits[0], cast(cstring, ref digits[0]).count)))
}

// Names the borrower, where it starts, and where the write lands in the borrowed bytes, so the
// report alone tells which value the write conflicts with.
#[Swag.NoInline]
private func valueBorrowPanic(start, size: u64, found: *const ValueBorrowConflict, location: *const SourceCodeLocation)
{
    var storage: [2048] u8
    let buffer = storage[0 until storage.count]
    var at     = 0_u64
    valueBorrowAppend(buffer, ref at, "write of ")
    valueBorrowAppendNumber(buffer, ref at, size)
    valueBorrowAppend(buffer, ref at, " bytes conflicts with the ")
    valueBorrowAppendNumber(buffer, ref at, found.size)
    valueBorrowAppend(buffer, ref at, " bytes borrowed by ")
    if let borrowed = found.location
    {
        valueBorrowAppend(buffer, ref at, borrowed.funcName ? borrowed.funcName : "a value argument")
        valueBorrowAppend(buffer, ref at, " at ")
        valueBorrowAppend(buffer, ref at, borrowed.fileName)
        valueBorrowAppend(buffer, ref at, ":")
        valueBorrowAppendNumber(buffer, ref at, borrowed.lineStart)
        valueBorrowAppend(buffer, ref at, ":")
        valueBorrowAppendNumber(buffer, ref at, borrowed.colStart)
    }
    else
    {
        valueBorrowAppend(buffer, ref at, "a value argument")
    }

    if start >= found.address
    {
        valueBorrowAppend(buffer, ref at, " (the write starts at byte ")
        valueBorrowAppendNumber(buffer, ref at, start - found.address)
        valueBorrowAppend(buffer, ref at, " of the borrow)")
    }
    else
    {
        valueBorrowAppend(buffer, ref at, " (the write starts ")
        valueBorrowAppendNumber(buffer, ref at, found.address - start)
        valueBorrowAppend(buffer, ref at, " bytes before the borrow)")
    }

    valueBorrowAppend(buffer, ref at, "; [help] pass a copy of the value, declare the parameter '#move' to consume it, or write the storage once the call returns")
    Swag.safetyPanic(cast(string, Swag.makeSlice(ref storage[0], at)), deref location)
}

// A native panic catch retains the borrows owned by its caller's still-live frames.
#[Swag.NoInline]
func __valueBorrowCheckpoint()->u64
{
    let registry = valueBorrowRegistry()
    let thread   = __hostCurrentThreadId()
    return Swag.atomicAdd(valueBorrowEpoch(registry, thread), 1) + 1
}
