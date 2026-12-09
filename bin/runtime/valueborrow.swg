#global namespace Swag

// Compiler-owned records live in the borrowing frame. No allocator participates in the guard.
private struct ValueBorrowRecord
{
    next:     maybe *ValueBorrowRecord
    previous: maybe *ValueBorrowRecord
    address:  *void
    size:     u64
    threadId: u64
    sequence: u64
    location: maybe *const SourceCodeLocation     // The borrower, named by the function name, and where it starts
}

private const ValueBorrowShardCount = 64
private const ValueBorrowCellCount  = 512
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
    lock:  u64
    head:  maybe *ValueBorrowRecord
    wide:  u64
    epoch: u64
    cells: [ValueBorrowCellCount] u64
}

// Independent threads can order their records for panic cleanup without sharing a
// sequence counter in the usual case. Collisions leave the per-thread order intact.
#[Swag.Align(64)]
private struct ValueBorrowSequence
{
    next: u64
}

private struct ValueBorrowRegistry
{
    extentLock: u64
    published:  u64
    shards:     [ValueBorrowShardCount + 1] ValueBorrowShard
    sequences:  [ValueBorrowShardCount] ValueBorrowSequence
}

// A conservative address range covering every open borrow.
// It has a process-wide storage of its own, so the view generated guards read stays fixed: they
// skip the call for a write outside it. The compiler mirrors this layout.
private const ValueBorrowBlockShift = 6
private const ValueBorrowBlockCells = 65536
private const ValueBorrowBlockSpan  = 16

private struct ValueBorrowExtent
{
    low:  u64
    high: u64     // Zero until the first borrow is published.

    // Open borrows too large or wrapping to be marked block by block.
    wide: u64
    pad:  u64

    // Counts, by hashed 64-byte block, the open borrows touching the block or the one after it.
    // A write of at most one block misses every borrow when its first block has a zero count.
    // The compiler mirrors this layout and the hash.
    blocks: [ValueBorrowBlockCells] u64
}

private const ValueBorrowRegistryKey = 5_u32
private const ValueBorrowExtentKey   = 6_u32

private var g_ValueBorrowRegistryAddress: u64
private var g_ValueBorrowExtentAddress:   u64

#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.NoInline]
private func valueBorrowRegistry()->*ValueBorrowRegistry
{
    let known = Swag.atomicLoad(ref g_ValueBorrowRegistryAddress)
    if known != 0
    {
        return cast(*ValueBorrowRegistry, known)
    }

    // Mapped storage survives a JIT compiler instance and a native artifact unloading.
    let shared = __hostProcessStorage(ValueBorrowRegistryKey, #sizeof(ValueBorrowRegistry))
    if not shared
    {
        __exitError()
    }

    discard Swag.atomicExchange(ref g_ValueBorrowRegistryAddress, cast(u64, shared))
    return cast(*ValueBorrowRegistry, shared)
}

#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.NoInline]
private func valueBorrowExtent()->*ValueBorrowExtent
{
    let known = Swag.atomicLoad(ref g_ValueBorrowExtentAddress)
    if known != 0
    {
        return cast(*ValueBorrowExtent, known)
    }

    let shared = __hostProcessStorage(ValueBorrowExtentKey, #sizeof(ValueBorrowExtent))
    if not shared
    {
        __exitError()
    }

    discard Swag.atomicExchange(ref g_ValueBorrowExtentAddress, cast(u64, shared))
    return cast(*ValueBorrowExtent, shared)
}

#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.NoInline]
private func valueBorrowLock(lock: *u64)
{
    for
    {
        if Swag.atomicCompareExchange(lock, 0, 1) == 0
        {
            return
        }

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
    }
}

#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.Inline]
private func valueBorrowPageIndex(page: u64)->u64 => (page ^ (page >> 6) ^ (page >> 12)) & (cast(u64, ValueBorrowShardCount) - 1_u64)

#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.Inline]
private func valueBorrowShardIndex(start, last: u64)->u64
{
    let page = start >> ValueBorrowPageShift
    return page == last >> ValueBorrowPageShift ? valueBorrowPageIndex(page) : ValueBorrowWideShard
}

#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.Inline]
private func valueBorrowSequence(registry: *ValueBorrowRegistry, thread: u64)->*u64
{
    let index = (thread ^ (thread >> 2) ^ (thread >> 8)) & (cast(u64, ValueBorrowShardCount) - 1_u64)
    return ref registry.sequences[index].next
}

// Published ranges only widen. Publishing a new shard or a wider range takes the shared
// lock; steady-state registration and removal only touch the owning shard.
#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.NoInline]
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

// A counting filter lets unrelated writes avoid the shard lock. Hash collisions
// only request the exact overlap check. Large or wrapping ranges always take that check.
#[Swag.Safety(.All, false), Swag.Sanity(.All, false)]
private func valueBorrowCell(block: u64)->u64 => (block ^ (block >> 12) ^ (block >> 24)) & (cast(u64, ValueBorrowCellCount) - 1_u64)

#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.Inline]
private func valueBorrowBlockCell(block: u64)->u64 => (block ^ (block >> 16)) & (cast(u64, ValueBorrowBlockCells) - 1_u64)

// The blocks a borrow marks: its own, and the one before the first, so a write ending in the
// first block of the borrow is seen from the write's own first block.
#[Swag.Safety(.All, false), Swag.Sanity(.All, false)]
private func valueBorrowBlocksChange(address: *void, size, delta: u64)
{
    let extent = valueBorrowExtent()
    let start  = cast(u64, address)
    if size - 1_u64 > ~start or ((start + size - 1_u64) >> ValueBorrowBlockShift) - (start >> ValueBorrowBlockShift) >= cast(u64, ValueBorrowBlockSpan)
    {
        discard Swag.atomicAdd(ref extent.wide, delta)
        return
    }

    let first = start >> ValueBorrowBlockShift
    let last  = (start + size - 1_u64) >> ValueBorrowBlockShift
    for var block = first == 0 ? 0_u64 : first - 1_u64; block <= last; block += 1_u64
    {
        discard Swag.atomicAdd(ref extent.blocks[valueBorrowBlockCell(block)], delta)
    }
}

#[Swag.Safety(.All, false), Swag.Sanity(.All, false)]
private func valueBorrowFilterChange(shard: *ValueBorrowShard, address: *void, size, delta: u64)
{
    if size == 0
    {
        return
    }

    valueBorrowBlocksChange(address, size, delta)

    // The shard lock serializes writers. Atomic publication is needed for the
    // lock-free readers, but locked read-modify-write instructions are redundant.
    let epoch = Swag.atomicLoad(ref shard.epoch)
    Swag.atomicStore(ref shard.epoch, epoch + 1)
    let start = cast(u64, address)
    if size - 1_u64 > ~start or ((start + size - 1_u64) >> 6) - (start >> 6) >= 8_u64
    {
        Swag.atomicStore(ref shard.wide, Swag.atomicLoad(ref shard.wide) + delta)
        Swag.atomicStore(ref shard.epoch, epoch + 2)
        return
    }

    let last = (start + size - 1_u64) >> 6
    for var block = start >> 6; block <= last; block += 1_u64
    {
        let cell = ref shard.cells[valueBorrowCell(block)]
        Swag.atomicStore(cell, Swag.atomicLoad(cell) + delta)
    }

    Swag.atomicStore(ref shard.epoch, epoch + 2)
}

#[Swag.Safety(.All, false), Swag.Sanity(.All, false)]
private func valueBorrowFilterMiss(shard: *ValueBorrowShard, start, size: u64)->bool
{
    // A stable even epoch makes the lock-free reads one consistent filter snapshot.
    let epoch = Swag.atomicLoad(ref shard.epoch)
    if epoch & 1 != 0 or Swag.atomicLoad(ref shard.wide) != 0 or size - 1_u64 > ~start
    {
        return false
    }

    let first = start >> 6
    let last  = (start + size - 1_u64) >> 6
    if last - first >= 8_u64
    {
        return false
    }

    for var block = first; block <= last; block += 1_u64
    {
        if Swag.atomicLoad(ref shard.cells[valueBorrowCell(block)]) != 0
        {
            return false
        }
    }

    return epoch == Swag.atomicLoad(ref shard.epoch)
}

#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.NoInline]
private func valueBorrowRemove(shard: *ValueBorrowShard, record: *ValueBorrowRecord)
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

    valueBorrowFilterChange(shard, record.address, record.size, ~0_u64)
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
#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.NoInline]
func __valueBorrowEnter(storage: *void, address: *void, size: u64, location: *const SourceCodeLocation)
{
    let registry = valueBorrowRegistry()
    let thread   = __hostCurrentThreadId()
    let record   = cast(*ValueBorrowRecord, storage)
    record.address  = address
    record.size     = size
    record.location = location
    record.threadId = thread
    record.sequence = Swag.atomicAdd(valueBorrowSequence(registry, thread), 1) + 1

    // An extent that wraps the address space ends at its top.
    let start = cast(u64, address)
    let last  = size - 1_u64 > ~start ? ~0_u64 : start + (size - 1_u64)
    let index = valueBorrowShardIndex(start, last)
    let shard = ref registry.shards[index]
    valueBorrowLock(ref shard.lock)
    valueBorrowFilterChange(shard, address, size, 1)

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

#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.NoInline]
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
    let last     = record.size - 1_u64 > ~start ? ~0_u64 : start + (record.size - 1_u64)
    let shard    = ref registry.shards[valueBorrowShardIndex(start, last)]
    valueBorrowLock(ref shard.lock)
    valueBorrowRemove(shard, record)
    Swag.atomicStore(ref shard.lock, 0)
}

#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.NoInline]
private func valueBorrowResetShard(shard: *ValueBorrowShard, thread, checkpoint: u64)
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
        let next = current.next
        if current.threadId == thread and current.sequence > checkpoint
        {
            valueBorrowRemove(shard, current)
        }

        current = next
    }
}

// A panic can leave generated frames without running their deferred cleanup.
#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.NoInline]
func __valueBorrowReset(checkpoint: u64 = 0)
{
    let registry = valueBorrowRegistry()
    let thread   = __hostCurrentThreadId()
    var shards   = Swag.atomicLoad(ref registry.published)
    while shards != 0
    {
        let index = Swag.trailingZeros(shards)
        valueBorrowResetShard(ref registry.shards[index], thread, checkpoint)
        shards &= shards - 1
    }

    valueBorrowResetShard(ref registry.shards[ValueBorrowWideShard], thread, checkpoint)
}

#[Swag.Safety(.All, false), Swag.Sanity(.All, false)]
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

    if valueBorrowFilterMiss(shard, start, size)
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

#[Swag.Safety(.All, false), Swag.Sanity(.All, false)]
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

    if first == last
    {
        return published & (1_u64 << valueBorrowPageIndex(first))
    }

    var mask: u64
    for page in first until last + 1
    {
        mask |= 1_u64 << valueBorrowPageIndex(page)
    }

    return published & mask
}

// Generated guards pass their module's cache of the extent address: they read the extent through
// it and call here only while the cache is still empty or the write falls inside the extent.
#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.NoInline]
func __valueBorrowWrite(address: *void, size: u64, location: *const SourceCodeLocation, cache: maybe *u64 = null)
{
    if cache and Swag.atomicLoad(cache) == 0
    {
        Swag.atomicStore(cache, cast(u64, valueBorrowExtent()))
    }

    if size == 0
    {
        return
    }

    let registry = valueBorrowRegistry()
    let start    = cast(u64, address)
    let wide     = ref registry.shards[ValueBorrowWideShard]
    var found: ValueBorrowConflict
    if valueBorrowOverlaps(wide, start, size, ref found)
    {
        valueBorrowPanic(start, size, ref found, location)
    }

    var candidates = valueBorrowCandidates(start, size, Swag.atomicLoad(ref registry.published))
    while candidates != 0
    {
        let index = Swag.trailingZeros(candidates)
        if valueBorrowOverlaps(ref registry.shards[index], start, size, ref found)
        {
            valueBorrowPanic(start, size, ref found, location)
        }

        candidates &= candidates - 1
    }
}

// Appends text to a fixed report buffer, cutting it at the buffer's end.
#[Swag.Safety(.All, false), Swag.Sanity(.All, false)]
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

#[Swag.Safety(.All, false), Swag.Sanity(.All, false)]
private func valueBorrowAppendNumber(buffer: [..] u8, at: *u64, value: u64)
{
    var digits: [24] u8
    __utoa(ref digits[0], value)
    valueBorrowAppend(buffer, at, cast(string, Swag.makeSlice(ref digits[0], cast(cstring, ref digits[0]).count)))
}

// Names the borrower, where it starts, and where the write lands in the borrowed bytes, so the
// report alone tells which value the write conflicts with.
#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.NoInline]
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
#[Swag.Safety(.All, false), Swag.Sanity(.All, false), Swag.NoInline]
func __valueBorrowCheckpoint()->u64
{
    let registry = valueBorrowRegistry()
    let thread   = __hostCurrentThreadId()
    return Swag.atomicLoad(valueBorrowSequence(registry, thread))
}
