#global namespace Swag
#global #[Swag.Safety(.All, #hastag("Swag.AllocatorSafety"))]

// The page supplier under the runtime allocator.
//
// Every carved block lives inside a *segment*: a segment-size-aligned region taken from one of a
// few large address-space reservations, whose first bytes hold the page table describing the whole
// region. Masking a block address down to its segment and indexing that table recovers the block's
// size, its owner, and its free list, which is why a live small block carries no header of its own.
// That single property is what removes both the per-block metadata and the per-block OS call.

const AllocatorPageShift       = 16_u64
const AllocatorPageSize        = 1_u64 << AllocatorPageShift
const AllocatorSegmentShift    = 22_u64
const AllocatorSegmentSize     = 1_u64 << AllocatorSegmentShift
const AllocatorUnitsPerSegment = cast(u32, (AllocatorSegmentSize >> AllocatorPageShift))

// Small classes get one 64 KiB unit per page, medium classes get eight.
//
// Both hold at least eight blocks, which is what keeps the page table's cost per block negligible. A
// medium page commits its units one at a time, as its blocks need them, so a class whose blocks are
// large does not commit half a mebibyte for its first block.
const AllocatorSmallUnitShift  = 0_u32
const AllocatorMediumUnitShift = 3_u32

// One reservation covers a gibibyte of address space and costs no memory until a segment inside it is committed.
//
// A program that exhausts every reservation keeps working through the header path, so this bound degrades
// throughput rather than failing an allocation.
const AllocatorArenaSize = 1_u64 << 30
const AllocatorMaxArenas = 16_u32

// The host commit unit determines the segment-header prefix and every commit/decommit boundary.
const AllocatorCommitGranularity = AllocatorHostCommitGranularity

private const AllocatorSegmentMagic = 0x5347_4D45_4E54_0001_u64

enum AllocatorPageState: u8
{
    // The page holds no block and its units are decommitted.
    Free

    // A live thread heap owns the page and serves allocations from it.
    Owned

    // The owning heap retired while blocks were still live; any thread may adopt the page.
    Abandoned
}

// Two cache lines.
//
// The first holds everything the owning thread reads and writes on every allocation and free; the second holds
// the links, the identity, and the fields other threads write. Pages of different threads sit side by side in
// a segment, so a page must never share a line with its neighbour, and remote frees must not invalidate the
// owner's hot line.
#[Swag.Align(64)]
struct AllocatorPage
{
    // Heads of the owner's and the remote free lists, as plain block addresses, zero when empty.
    // With 'Swag.AllocatorSafety', a free block's link is obfuscated with 'key', including
    // the end of the list. Without that tag, links are raw addresses. A stray
    // write into a freed block therefore yields an address the pop-time check rejects instead of
    // the address the writer chose, and a free block is recognizable from its first word alone,
    // which is what makes a double free cheap to detect.
    freeList: u64
    key:      u64

    // The block area: 'areaEnd' is the end of the last whole block the committed part of the page
    // holds, which the slow path moves as it commits more units, so the inlined fast path only ever
    // compares against it.
    areaStart: u64
    areaEnd:   u64
    carved:    u64

    // Blocks handed out, including those still waiting on 'remoteFree'. Only the owning thread
    // writes it, so the fast paths need no atomic to keep it exact.
    used: u32

    blockSize:  u32
    blockInv:   u32
    blockLimit: u32
    blockShift: u8
    classIndex: u8
    unitIndex:  u8
    state:      AllocatorPageState

    // Bytes committed from the page's commit start. Kept while the page is idle, so that reusing it
    // commits nothing; zero once its units are decommitted.
    committed: u32

    ownerHeap: maybe *AllocatorThreadHeap
    nextPage:  maybe *AllocatorPage
    prevPage:  maybe *AllocatorPage

    // The key is immutable until the page is reused. Remote frees read this
    // copy so the owner's writes to its free list do not invalidate it.
    remoteKey:  u64
    remoteFree: u64
    remoteLock: u32

    // Set while the page sits on its heap's full list, where the slow path no longer scans it.
    // A remote free that finds it set queues the page for its owner to take back.
    inFull: u32

    // Set while the page is on the allocator's revisit stack, linked through 'revisitNext'. Only
    // the queue and its drain touch these, so a page reused in between keeps them intact.
    revisitQueued: u32
    revisitNext:   u64
}

#assert(AllocatorUnitsPerSegment <= 256 and AllocatorClassCount <= 256)
#assert(#sizeof(AllocatorPage) == 128)

// Keeps frequently read segment metadata on a cache line separate from mutable masks.
//
// The first line is read on every free and changes almost never; the masks, which every thread claiming or
// releasing a page moves, live on a line of their own so they never invalidate it.
struct AllocatorSegment
{
    magic:     u64
    allocator: maybe *void

    nextSegment: maybe *AllocatorSegment
    prevSegment: maybe *AllocatorSegment

    // Pages the segment can ever hand out, which is 64 for small pages and 8 for medium ones.
    usableMask: u64

    unitShift: u32
    pageCount: u32

    // Bit i marks page i as carrying blocks. Pages are claimed by several threads at once, so the
    // mask moves only through compare-exchange.
    #[Swag.Align(64)]
    pageMask: u64

    // Bit i marks free page i as still committed. Recommitting a page and faulting its memory in
    // again costs far more than the page's blocks, so an emptied page stays committed, within a
    // process-wide budget, until a later claim reuses it for any class. A bit is only ever set
    // while the page bit is held and cleared by the thread that claims the page bit next.
    idleMask: u64

    pages: [AllocatorUnitsPerSegment] AllocatorPage
}

// The space reserved for the segment header before the first page.
//
// The header claims the front of the segment; the first page starts right after it and simply holds fewer
// blocks than its peers, so no address space is lost to the table.
const AllocatorSegmentHeaderBytes = (cast(u64, #sizeof(AllocatorSegment)) + AllocatorCommitGranularity - 1) & ~(AllocatorCommitGranularity - 1)

struct AllocatorArena
{
    // The exact reservation. Nothing releases it: an arena lives for the whole process, which is
    // what makes recovering a page from any address safe at any time, and it costs address space
    // rather than memory. The base is kept because it is the only record of what was reserved.
    reserveBase: maybe [*] u8

    base:     u64     // First segment-aligned address.
    usedSize: u64     // Byte extent of initialized segments, relative to base.
}

private var g_AllocatorArenas:     [AllocatorMaxArenas] AllocatorArena
private var g_AllocatorArenaCount: u32

// The emptied segments waiting for reuse, under the arena mutex.
var g_AllocatorArenaMutex:  MutexRW
var g_AllocatorFreeSegment: maybe *AllocatorSegment

// Bytes of free pages left committed for reuse.
//
// The process keeps up to a quarter of what it has committed, and never less than the floor, so the budget
// grows with the number of threads churning pages while a quiet program holds little.
const AllocatorIdleMinBytes = 8_u64 * 1024 * 1024
private var g_AllocatorIdleBytes: u64

func allocatorIdleBytes()->u64 => atomicGet(ref g_AllocatorIdleBytes)

// Committed bytes and the OS calls behind them, published for the allocator's statistics.
var g_AllocatorCommittedBytes:  u64
var g_AllocatorOsCommitCount:   u64
var g_AllocatorOsDecommitCount: u64
var g_AllocatorOsReserveCount:  u64

func atomicGet(addr: *u32)->u32 => Swag.atomicLoad(addr)
func atomicGet(addr: *u64)->u64 => Swag.atomicLoad(addr)

func atomicAddU64(addr: *u64, delta: u64) { discard Swag.atomicAdd(addr, delta) }

// Two's complement wrap-around: the counters are unsigned and never underflow in a well-formed
// sequence, so subtracting is adding the complement. The wrap is the mechanism, not an accident.
#[Swag.Safety(.Overflow, false)]
{
    func atomicSubU64(addr: *u64, delta: u64)
    {
        discard Swag.atomicAdd(addr, ~delta + 1)
    }

    func atomicSubU32(addr: *u32, delta: u32)
    {
        discard Swag.atomicAdd(addr, ~delta + 1)
    }
}

// Reserves address space without committing it, or returns null when the host refuses.
//
// Every reservation the allocator makes passes through here, which is where a test makes the host
// refuse one.
func allocatorOsReserve(size: u64)->maybe [*] u8
{
    #static if #command == Swag.CompilerCommand.Test
    {
        if allocatorInjectOsFailure(ref g_AllocatorOsFailures.reserve)
        {
            return null
        }
    }

    let address = __hostPageReserve(size)
    if address
    {
        atomicAddU64(ref g_AllocatorOsReserveCount, 1)
    }

    return address
}

// Commits 'size' bytes of a reservation, or returns false and changes nothing when the host refuses.
func allocatorOsCommit(address: u64, size: u64)->bool
{
    if size == 0
    {
        return true
    }

    #static if #command == Swag.CompilerCommand.Test
    {
        if allocatorInjectOsFailure(ref g_AllocatorOsFailures.commit)
        {
            return false
        }
    }

    if not __hostPageCommit(cast(*void, address), size)
    {
        return false
    }

    atomicAddU64(ref g_AllocatorCommittedBytes, size)
    atomicAddU64(ref g_AllocatorOsCommitCount, 1)
    return true
}

func allocatorOsDecommit(address: u64, size: u64)
{
    if size == 0
    {
        return
    }

    __hostPageDecommit(cast(*void, address), size)

    atomicSubU64(ref g_AllocatorCommittedBytes, size)
    atomicAddU64(ref g_AllocatorOsDecommitCount, 1)
}

#static if #hastag("Swag.AllocatorSafety")
{
    private var g_AllocatorKeySeed: u64

    // Mixes the segment address, which carries the loader's randomization, with a running counter so
    // two pages never share a free-list key. Every step is modular arithmetic by construction: the
    // wrap-around is what spreads the bits.
    #[Swag.Safety(.Overflow, false)]
    private func allocatorNextKey(seed: u64)->u64
    {
        var value = seed ^ (Swag.atomicAdd(ref g_AllocatorKeySeed, 0x9E37_79B9_7F4A_7C15_u64) + 0x9E37_79B9_7F4A_7C15_u64)
        value ^= value >> 30
        value *= 0xBF58_476D_1CE4_E5B9_u64
        value ^= value >> 27
        value *= 0x94D0_49BB_1331_11EB_u64
        value ^= value >> 31

        // An odd key keeps an encoded link non-zero for every aligned block address, which is what lets
        // zero stand for "list empty" with no extra flag.
        return value | 1
    }

    // Out of line, so the fast paths that can detect a corrupted list do not carry the panic's arguments in their own frames.
    #[Swag.NoInline, Swag.NoReturn]
    func allocatorCorruptedFreeList()
    {
        Swag.panic("allocator free list is corrupted", #curlocation)
    }

    #[Swag.NoInline, Swag.NoReturn]
    func allocatorFreedBlockWritten()
    {
        Swag.panic("memory block was written after being freed", #curlocation)
    }
}

impl AllocatorPage
{
    // The block area of page 'index', which starts after the segment header for the first page.
    mtd setup(segment: *AllocatorSegment, index: u32, classIndex: u32, blockSize: u32)
    {
        let unitIndex = index << segment.unitShift
        let start     = segment.pageCommitStart(index)
        let blocks    = cast(u64, .committed) / cast(u64, blockSize)

        .freeList   = 0
        .remoteFree = 0
        #static if #hastag("Swag.AllocatorSafety")
        {
            .key       = allocatorNextKey(cast(u64, me))
            .remoteKey = .key
        }
        else
        {
            .key       = 0
            .remoteKey = 0
        }

        .areaStart  = start
        .areaEnd    = start + blocks * cast(u64, blockSize)
        .carved     = start
        .ownerHeap  = null
        .nextPage   = null
        .prevPage   = null
        .used       = 0
        .remoteLock = 0
        .classIndex = cast(u8, classIndex)
        .unitIndex  = cast(u8, unitIndex)
        .state      = .Owned
        .inFull     = 0

        .setupBlockDivision(blockSize)
    }

    // Precomputes the exact-division test used to reject an interior or bogus address on free.
    //
    // Multiplying by the inverse of the odd factor and rotating out the power of two turns divisibility into
    // one unsigned comparison. The Newton iteration converges modulo 2^32, so it wraps on purpose.
    #[Swag.Safety(.Overflow, false)]
    mtd setupBlockDivision(blockSize: u32)
    {
        let odd = blockSize >> cast(u32, Swag.trailingZeros(blockSize))
        .blockSize  = blockSize
        .blockShift = cast(u8, Swag.trailingZeros(blockSize))
        .blockLimit = 0xFFFF_FFFF_u32 / blockSize

        var inverse = odd
        for 5
        {
            inverse *= 2_u32 - odd * inverse
        }

        .blockInv = inverse
    }

    // Accepts only an address that starts a block of this page.
    //
    // A free list corrupted by an overflow, an interior pointer, and a stale pointer all fail here rather than
    // later. The divisibility test multiplies modulo 2^32, so it wraps by design.
    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd isBlockAddress(address: u64)->bool
    {
        // An address below the area wraps to a huge offset, so one comparison bounds both ends.
        let offset = address - .areaStart
        if offset >= .areaEnd - .areaStart
        {
            return false
        }

        return Swag.ror(cast(u32, offset) * .blockInv, cast(u8, .blockShift)) <= .blockLimit
    }

    #[Swag.Inline]
    mtd encode(address: u64)->u64
    {
        #static if #hastag("Swag.AllocatorSafety")
        {
            return address ^ .key
        }
        else
        {
            return address
        }
    }

    #[Swag.Inline]
    mtd decode(link: u64)->u64
    {
        #static if #hastag("Swag.AllocatorSafety")
        {
            return link ^ .key
        }
        else
        {
            return link
        }
    }

    // Blocks pushed by other threads and not yet collected.
    //
    // Counted on demand, so a remote free pays one compare-exchange and nothing else.
    mtd remoteCount()->u32
    {
        .lockRemote()
        defer .unlockRemote()

        var count = 0_u32
        var scan  = atomicGet(ref .remoteFree)
        while scan != 0
        {
            count += 1
            scan  = .nextFree(scan)
        }

        return count
    }

    // 'used' counts the blocks still waiting on the remote list too.
    mtd liveCount()->u32
    {
        let remote = .remoteCount()
        let used   = atomicGet(ref .used)
        return used > remote ? used - remote : 0
    }

    mtd capacityBytes()->u64 => .areaEnd - .areaStart

    // Commits the next units of the page so that one more block fits, and reports whether it did.
    //
    // Only the owner calls this, from its slow path, once the fast path found no block to carve. Other
    // threads read 'areaEnd' to validate the addresses they free, which only ever name blocks carved
    // after the store they see.
    mtd extendCommit()->bool
    {
        let segment = allocatorSegmentOf(me)
        let index   = cast(u32, .unitIndex) >> segment.unitShift
        let start   = segment.pageCommitStart(index)
        let pageEnd = segment.pageCommitEnd(index)
        let current = start + cast(u64, .committed)
        if current >= pageEnd
        {
            return false
        }

        let needed = .carved + cast(u64, .blockSize)
        let target = Swag.min(pageEnd, (needed + AllocatorPageSize - 1_u64) & ~(AllocatorPageSize - 1_u64))
        if not allocatorOsCommit(current, target - current)
        {
            return false
        }

        .committed = cast(u32, target - start)
        .areaEnd   = start + ((target - start) / cast(u64, .blockSize)) * cast(u64, .blockSize)
        return true
    }

    mtd lockRemote()
    {
        while Swag.atomicCompareExchange(ref .remoteLock, 0, 1) != 0 {}
    }

    // Releases the lock and publishes the protected writes.
    //
    // The next owner's compare-exchange acquires those writes. An exchange here would
    // add a locked instruction without strengthening that handoff.
    mtd unlockRemote()
    {
        Swag.atomicStore(ref .remoteLock, 0)
    }

    // Moves the blocks other threads freed onto the owner's free list.
    //
    // Producers only ever push, and this takes the whole list in one exchange, so a block can never be popped
    // from under a producer that is linking in front of it and no ABA case exists. The lock only orders this
    // detach against 'holdsFreeBlock', which walks the list without taking it. Only the owner collects: a
    // block freed into the page of an idle thread waits here, counted free by the statistics but holding
    // its page, until that thread allocates, trims, or retires.
    mtd collectRemote()
    {
        if atomicGet(ref .remoteFree) == 0
        {
            return
        }

        .lockRemote()
        var list = Swag.atomicExchange(ref .remoteFree, 0)
        .unlockRemote()
        var taken = 0_u32

        while list != 0
        {
            let next = .nextFree(list)
            deref cast(*u64, list) = .encode(.freeList)
            .freeList = list
            list      = next
            taken     += 1
        }

        Swag.assert(.used >= taken)
        .used -= taken
    }

    // Pushes a block freed by a thread that does not own the page.
    //
    // The page metadata outlives every block it carries, so this never dereferences storage that could already
    // be gone. The block belongs to the pusher until the exchange publishes it, so writing its link needs no
    // lock. One compare-exchange per block is the chosen policy, as in mimalloc's thread-free list: a
    // per-thread batch published once would hold blocks hostage in an idle thread and make the
    // statistics inexact, for a cost that is already within the parity gate.
    //
    // With two producer/consumer pairs the consumer's remote frees run at 110 ns per block end to end against
    // mimalloc's 110, the 99th percentile of a batch of sixty-four at 13 us against 15; four pairs run at
    // 200 ns against 303.
    mtd pushRemote(address: u64)
    {
        .markFree(address)
        var head = atomicGet(ref .remoteFree)
        while true
        {
            #static if #hastag("Swag.AllocatorSafety")
            {
                deref cast(*u64, address) = head ^ .remoteKey
            }
            else
            {
                deref cast(*u64, address) = head
            }

            let seen = Swag.atomicCompareExchange(ref .remoteFree, head, address)
            if seen == head
            {
                // The exchange above is a full barrier, so this read pairs with the owner's
                // 'parkFullPage', which marks the page before reading the remote list again.
                if atomicGet(ref .inFull) != 0
                {
                    allocatorQueueRevisit(me)
                }

                return
            }

            head = seen
        }
    }

    // Hands out the next block, from the free list first and from the untouched tail after that.
    //
    // Returning zero means the page is exhausted and the caller must look further.
    #[Swag.Inline]
    mtd acquireBlock()->u64
    {
        let block = .freeList
        if block != 0
        {
            .checkStillFree(block)
            .freeList = .nextFree(block)
            .used     += 1

            // Under memory safety, a block handed out must not keep reading as free, or freeing
            // it before its first word is written would look like a double free and cost a walk
            // of the lists.
            #static if #hastag("Swag.AllocatorSafety")
            {
                deref cast(*u64, block) = 0
            }

            return block
        }

        if .carved < .areaEnd
        {
            let block = .carved
            .carved += cast(u64, .blockSize)
            .used   += 1
            return block
        }

        return 0
    }

    // Reports whether the block at 'address' is currently waiting on one of the page's free lists.
    //
    // Linear in the number of free blocks, so this belongs to a check a caller asked for, never to the free
    // path. Only the owner may read its free list while it changes.
    mtd holdsFreeBlock(address: u64, heap: maybe *AllocatorThreadHeap)->bool
    {
        if (not .ownerHeap or .ownerHeap == heap) and .holdsOwnFreeBlock(address)
        {
            return true
        }

        return .holdsRemoteFreeBlock(address)
    }

    // Walks the owner's list, so only the owning thread, or a caller that holds the page while no heap owns it, may ask.
    mtd holdsOwnFreeBlock(address: u64)->bool
    {
        return .listHolds(.freeList, address)
    }

    // Any thread may ask: producers only prepend, and the lock keeps the owner from detaching the list during the walk.
    mtd holdsRemoteFreeBlock(address: u64)->bool
    {
        .lockRemote()
        defer .unlockRemote()

        return .listHolds(atomicGet(ref .remoteFree), address)
    }

    // Walks the free list starting at 'head'. The caller keeps the list from being detached meanwhile.
    mtd listHolds(head, address: u64)->bool
    {
        var scan = head
        while scan != 0
        {
            if scan == address
            {
                return true
            }

            scan = .nextFree(scan)
        }

        return false
    }

    // Reads the link a free block stores.
    //
    // Under memory safety, a link that names no block of this page, other than the end of the list, means the
    // block was overwritten after it was freed.
    #[Swag.Inline]
    mtd nextFree(block: u64)->u64
    {
        let next = .decode(deref cast(*const u64, block))
        #static if #hastag("Swag.AllocatorSafety")
        {
            if next != 0 and not .isBlockAddress(next)
            {
                allocatorCorruptedFreeList()
            }
        }

        return next
    }

    // Reports whether a block's first word reads as a free-list link.
    //
    // Every free block holds the end of the list or an address within the page's block area. A
    // live block matches only by coincidence with the key, about one chance in 2^40, so a match
    // needs a list walk to distinguish a double free. The range test keeps coincidences rare
    // enough that divisibility need not be checked again.
    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd looksFree(address: u64)->bool
    {
        let next = .decode(deref cast(*const u64, address))
        if next == 0
        {
            return true
        }

        return next - .areaStart < .areaEnd - .areaStart
    }

    // Under memory safety, a free block of sixteen bytes or more carries a canary in its second word, derived from the page key.
    //
    // Handing the block out again checks it, so a write through a pointer kept past its free that reaches the
    // start of the block - where an object's fields begin - is reported instead of silently corrupting the
    // next owner's data. The 8-byte class has no room for it.
    #[Swag.Inline]
    mtd markFree(address: u64)
    {
        #static if #hastag("Swag.AllocatorSafety")
        {
            if .blockSize >= 16
            {
                deref cast(*u64, (address + 8)) = ~.key
            }
        }
    }

    #[Swag.Inline]
    mtd checkStillFree(block: u64)
    {
        #static if #hastag("Swag.AllocatorSafety")
        {
            if .blockSize >= 16 and deref cast(*const u64, (block + 8)) != ~.key
            {
                allocatorFreedBlockWritten()
            }
        }
    }

    #[Swag.Inline]
    mtd releaseBlock(address: u64)
    {
        .markFree(address)
        deref cast(*u64, address) = .encode(.freeList)
        .freeList = address
        Swag.assert(.used > 0)
        .used -= 1
    }
}

impl AllocatorSegment
{
    mtd segmentBase()->u64 => cast(u64, me)

    // The committed extent of one page.
    //
    // The first page shares its unit with the header, which is committed for the segment's whole life, so only
    // the remainder is committed and decommitted.
    mtd pageCommitStart(index: u32)->u64
    {
        let base  = .segmentBase()
        let start = base + cast(u64, (index << .unitShift)) * AllocatorPageSize
        return Swag.max(start, base + AllocatorSegmentHeaderBytes)
    }

    mtd pageCommitEnd(index: u32)->u64
    {
        let unitIndex = (index + 1) << .unitShift
        return .segmentBase() + cast(u64, unitIndex) * AllocatorPageSize
    }

    // Claims a free page for a size class.
    //
    // Several threads carve pages from the same segment, so the mask moves only through compare-exchange and
    // the loser simply retries.
    mtd acquirePage(classIndex: u32, blockSize: u32)->maybe *AllocatorPage
    {
        var mask = .pageMask
        while true
        {
            let free = ~mask & .usableMask
            if free == 0
            {
                return null
            }

            let index = cast(u32, Swag.trailingZeros(free))
            let bit   = 1_u64 << index
            let seen  = Swag.atomicCompareExchange(ref .pageMask, mask, mask | bit)
            if seen != mask
            {
                mask = seen
                continue
            }

            // An idle page is still committed as far as it was; a fresh one commits its first unit
            // only, and a medium page commits the rest as its blocks need them.
            let page  = ref .pages[index]
            let start = .pageCommitStart(index)
            if .takeIdleBit(bit)
            {
                atomicSubU64(ref g_AllocatorIdleBytes, cast(u64, page.committed))
            }
            else
            {
                let first = Swag.min(.pageCommitEnd(index), (start & ~(AllocatorPageSize - 1)) + AllocatorPageSize)
                if not allocatorOsCommit(start, first - start)
                {
                    .clearPageBit(bit)
                    return null
                }

                page.committed = cast(u32, first - start)
            }

            page.setup(me, index, classIndex, blockSize)
            return page
        }
    }

    // Returns a page with no live block.
    //
    // It stays committed while the process-wide idle budget allows, so the next page any class needs costs no
    // system call and no page fault; past the budget its units are decommitted and the resident cost drops
    // back to the segment header.
    mtd releasePage(page: *AllocatorPage)
    {
        Swag.assert(page.used == 0)
        let index = page.unitIndex >> .unitShift
        let bit   = 1_u64 << index
        let size  = cast(u64, page.committed)

        page.state     = .Free
        page.ownerHeap = null
        page.freeList  = 0
        page.carved    = page.areaStart

        if allocatorReserveIdle(size)
        {
            .setIdleBit(bit)
        }
        else
        {
            allocatorOsDecommit(.pageCommitStart(index), size)
            page.committed = 0
        }

        .clearPageBit(bit)
    }

    // Decommits every idle page of the segment.
    //
    // A page is claimed first, exactly as an allocation would claim it, so no other thread can be reusing it
    // while its units go away.
    mtd decommitIdlePages()
    {
        var idle = atomicGet(ref .idleMask)
        while idle
        {
            let index = cast(u32, Swag.trailingZeros(idle))
            let bit   = 1_u64 << index
            idle &= ~bit

            let mask = atomicGet(ref .pageMask)
            if mask & bit
            {
                continue
            }

            if Swag.atomicCompareExchange(ref .pageMask, mask, mask | bit) != mask
            {
                idle = atomicGet(ref .idleMask)
                continue
            }

            if .takeIdleBit(bit)
            {
                let page = ref .pages[index]
                let size = cast(u64, page.committed)
                atomicSubU64(ref g_AllocatorIdleBytes, size)
                allocatorOsDecommit(.pageCommitStart(index), size)
                page.committed = 0
            }

            .clearPageBit(bit)
        }
    }

    mtd setIdleBit(bit: u64)
    {
        var mask = .idleMask
        while true
        {
            let seen = Swag.atomicCompareExchange(ref .idleMask, mask, mask | bit)
            if seen == mask
            {
                return
            }

            mask = seen
        }
    }

    // Clears the idle bit of a page the caller has claimed, and reports whether it was set.
    mtd takeIdleBit(bit: u64)->bool
    {
        var mask = .idleMask
        while mask & bit
        {
            let seen = Swag.atomicCompareExchange(ref .idleMask, mask, mask & ~bit)
            if seen == mask
            {
                return true
            }

            mask = seen
        }

        return false
    }

    mtd clearPageBit(bit: u64)
    {
        var mask = .pageMask
        while true
        {
            let seen = Swag.atomicCompareExchange(ref .pageMask, mask, mask & ~bit)
            if seen == mask
            {
                return
            }

            mask = seen
        }
    }

    mtd isEmpty()->bool => atomicGet(ref .pageMask) == 0
}

// Charges 'size' bytes to the idle budget, or reports that the budget has no room for them.
func allocatorReserveIdle(size: u64)->bool
{
    let budget  = Swag.max(atomicGet(ref g_AllocatorCommittedBytes) / 4_u64, AllocatorIdleMinBytes)
    var current = atomicGet(ref g_AllocatorIdleBytes)
    while true
    {
        if current + size > budget
        {
            return false
        }

        let seen = Swag.atomicCompareExchange(ref g_AllocatorIdleBytes, current, current + size)
        if seen == current
        {
            return true
        }

        current = seen
    }

    return false
}

// Adds one address-space reservation. The caller holds the arena mutex.
private func allocatorAddArena()->bool
{
    if g_AllocatorArenaCount >= AllocatorMaxArenas
    {
        return false
    }

    // Reserving one extra segment guarantees an aligned window inside the reservation, because a
    // reservation is released as a whole and cannot be trimmed to alignment.
    let reserved = allocatorOsReserve(AllocatorArenaSize + AllocatorSegmentSize)
    if not reserved
    {
        return false
    }

    let arena = ref g_AllocatorArenas[g_AllocatorArenaCount]
    arena.reserveBase = reserved
    arena.base        = (cast(u64, reserved) + AllocatorSegmentSize - 1_u64) & ~(AllocatorSegmentSize - 1_u64)
    arena.usedSize    = 0

    // Publish the arena only once its bounds are readable, so a concurrent lookup never sees a
    // half-built entry.
    discard Swag.atomicAdd(ref g_AllocatorArenaCount, 1)
    return true
}

// Reports whether one more segment fits in the arena. A test can make every arena report no room,
// which is the only way to reach the path that reserves another one.
private func allocatorArenaHasRoom(arena: *AllocatorArena)->bool
{
    #static if #command == Swag.CompilerCommand.Test
    {
        if g_AllocatorOsFailures.arenasFull
        {
            return false
        }
    }

    return arena.usedSize + AllocatorSegmentSize <= AllocatorArenaSize
}

// Carves a fresh segment out of the reservations and commits its header.
private func allocatorCreateSegment(unitShift: u32)->maybe *AllocatorSegment
{
    var chosen: maybe *AllocatorArena
    for i in g_AllocatorArenaCount
    {
        let arena = ref g_AllocatorArenas[i]
        if allocatorArenaHasRoom(arena)
        {
            chosen = arena
            break
        }
    }

    if not chosen
    {
        if not allocatorAddArena()
        {
            return null
        }

        chosen = ref g_AllocatorArenas[g_AllocatorArenaCount - 1]
    }

    // Commit the page table before publishing the address range that contains it. A lookup only
    // ever reads within 'usedSize', so no thread can reach a segment whose header is not yet mapped -
    // not even one asked to free an address that never came from here.
    let arena = chosen
    let base  = arena.base + arena.usedSize
    if not allocatorOsCommit(base, AllocatorSegmentHeaderBytes)
    {
        return null
    }

    let segment = cast(*AllocatorSegment, base)
    Swag.memset(cast(*void, base), 0, AllocatorSegmentHeaderBytes)
    segment.unitShift  = unitShift
    segment.pageCount  = AllocatorUnitsPerSegment >> unitShift
    segment.usableMask = segment.pageCount >= 64 ? ~0_u64 : (1_u64 << segment.pageCount) - 1
    segment.magic      = AllocatorSegmentMagic

    arena.usedSize += AllocatorSegmentSize
    return segment
}

// Hands the caller a segment shaped for 'unitShift', reusing an emptied one when possible.
func allocatorAcquireSegment(owner: *void, unitShift: u32)->maybe *AllocatorSegment
{
    g_AllocatorArenaMutex.lock()
    defer g_AllocatorArenaMutex.unlock()

    var prev: maybe *AllocatorSegment
    var scan: maybe *AllocatorSegment = g_AllocatorFreeSegment
    while scan
    {
        let next = scan.nextSegment
        if scan.unitShift == unitShift
        {
            if not prev
            {
                g_AllocatorFreeSegment = next
            }
            else
            {
                prev.nextSegment = next
            }

            scan.nextSegment = null
            scan.prevSegment = null
            scan.allocator   = owner
            return scan
        }

        prev = scan
        scan = next
    }

    let segment = allocatorCreateSegment(unitShift)
    if not segment
    {
        return null
    }

    segment.allocator = owner
    return segment
}

// Returns an emptied segment to the shared pool.
//
// Its header stays committed and its address stays reserved for the process lifetime, which is what keeps an
// address-to-page lookup always safe.
func allocatorReleaseSegment(segment: *AllocatorSegment)
{
    Swag.assert(segment.isEmpty())
    segment.decommitIdlePages()

    g_AllocatorArenaMutex.lock()
    defer g_AllocatorArenaMutex.unlock()

    segment.allocator      = null
    segment.prevSegment    = null
    segment.nextSegment    = g_AllocatorFreeSegment
    g_AllocatorFreeSegment = segment
}

// Recovers the page owning an address, or null when the address did not come from a segment.
//
// An arena range test and shifts replace every per-block header the old layout needed.
#[Swag.Inline, Swag.Safety(.Overflow, false)]
func allocatorPageOf(address: u64)->maybe *AllocatorPage
{
    // Plain loads: the target is x86-64, where a store is visible to another core in program
    // order, and a caller that reached this address already synchronized with its producer.
    // An address below an arena wraps to a huge offset, so one comparison bounds both ends.
    // The first arena serves every program that stays under a gibibyte of small blocks, so it is
    // tested first without the loop.
    let first = ref g_AllocatorArenas[0]
    if address - first.base < first.usedSize
    {
        return allocatorPageInSegment(address)
    }

    return allocatorPageInOtherArenas(address)
}

// Keep the uncommon reservation scan out of the first arena's allocation and free paths.
#[Swag.NoInline, Swag.Safety(.Overflow, false)]
private func allocatorPageInOtherArenas(address: u64)->maybe *AllocatorPage
{
    var index = 1_u32
    while index < g_AllocatorArenaCount
    {
        let arena = ref g_AllocatorArenas[index]
        if address - arena.base < arena.usedSize
        {
            return allocatorPageInSegment(address)
        }

        index += 1
    }

    return null
}

// Returns the page for an address inside an initialized arena segment.
//
// The segment's header remains committed for the arena's lifetime.
#[Swag.Inline]
func allocatorPageInSegment(address: u64)->maybe *AllocatorPage
{
    let segment = cast(*AllocatorSegment, (address & ~(AllocatorSegmentSize - 1)))

    // The arena publishes only initialized headers and never unmaps them. A different magic
    // therefore means corrupted metadata, checked by the guarded configuration.
    #static if #hastag("Swag.AllocatorSafety")
    {
        if segment.magic != AllocatorSegmentMagic
        {
            return null
        }
    }

    let unit = cast(u32, ((address >> AllocatorPageShift) & (AllocatorUnitsPerSegment - 1)))
    return ref segment.pages[unit >> segment.unitShift]
}

#[Swag.Inline]
func allocatorSegmentOf(page: *AllocatorPage)->*AllocatorSegment
    => cast(*AllocatorSegment, (cast(u64, page) & ~(AllocatorSegmentSize - 1)))
