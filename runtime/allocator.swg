#global namespace Swag
#global #[Swag.Safety(.All, #hastag("Swag.AllocatorSafety"))]

private const AllocatorHasSafety      = #hastag("Swag.AllocatorSafety")
private const AllocatorHasDiagnostics = #hastag("Swag.AllocatorDiagnostics")

// The runtime allocator.
//
// Two paths, chosen by the request and never mixed up at free time because a block's address says
// which one produced it:
//
//   - The page path serves every request up to 64 KiB with an ordinary alignment. Blocks are carved
//     from segment pages (see allocator.pages.swg), carry no header, and are recovered on free by
//     masking the address down to its page. Cached allocation and local free avoid locks and
//     atomics; remote handoff and page acquisition synchronize separately.
//   - The header path serves larger blocks, over-aligned blocks, and every allocation made while a
//     diagnostic mode is on. It keeps a header, an optional safety footer and tracking, which is what
//     leak reports, electric mode, and the double-free diagnostic need.
//
// What the allocator guarantees about a misuse depends on the configuration:
//
//   - With 'Swag.AllocatorSafety', a free block's links are keyed, so a stray write into a freed block
//     cannot aim a free list at chosen memory, and a corrupted link is rejected when it is followed.
//     This is mitigation, not detection: the write itself is not reported.
//   - With 'Swag.AllocatorSafety', a free of an address that starts no block,
//     of a block already on a free list,
//     and of a header-path block already freed is reported, as is a write into the first sixteen
//     bytes of a freed page block of sixteen bytes or more, when that block is handed out again. A
//     write further into a freed page block or into a freed 8-byte block, a write past the requested
//     size of a live page block inside its class, a block freed by its owner and freed again by
//     another thread while it sits on the owner's list, and a free of a block on an abandoned page
//     are not seen.
//   - With memory filling, freed header-path payloads are filled and, while the diagnostic quarantine
//     holds them, checked when they leave it and when 'checkAllMemory' runs: a write after free
//     anywhere in such a payload is reported then, not at the write.
//   - In electric mode, every block has its own region ending at a guard page, so an access past the
//     end of its alignment slack faults at the access, and a write into that slack, which is less
//     than one alignment unit, is reported when the block is freed. Once freed, the payload is made
//     inaccessible and its address is never reused, so a read or write through a stale pointer faults
//     at the access, whatever the offset. Freed regions keep their reservation and their header page
//     for the life of the allocator: electric mode trades address space for detection.
//
// Allocator checks, including compiler-inserted guards, use the early 'Swag.AllocatorSafety' tag.
// Diagnostic modes need 'Swag.AllocatorDiagnostics'. Both tags are present in devmode and release-safe.
// Use '--tag' to enable either capability in release and '=false' to disable either default tag;
// module setup cannot change the selection.

const AllocatorClassCount   = 45_u32
const AllocatorInvalidClass = 0xFFFF_FFFF_u32

// Classes 0 to 32 are carved from 64 KiB pages, the rest from 512 KiB pages, so that every class holds at least eight blocks per page.
const AllocatorMediumFirstClass = 33_u32
const AllocatorMaxClassSize     = 65536_u64

// The alignment the page path satisfies without moving a request to another class.
//
// Blocks of class 1 and above are a multiple of 16 bytes and start on a 16-byte boundary, so the page path
// already satisfies any alignment up to that. Up to a cache line, a stricter alignment moves the request to a
// class whose size is a multiple of it; anything stricter takes the header path.
const AllocatorPagePathAlignment = 16_u32
const AllocatorPageAlignmentMax  = 64_u32

// Bounds of the committed cache of freed header-path blocks.
//
// The budget between the two byte bounds follows the bytes held live through the header path; the
// entry count only has to exceed the live sets that fit the budget, since a program whose live
// blocks outnumber the entries would send its misses to the system and fault their pages again. A freed
// block that committed more than the budget goes back to the system at once, unless the cache is empty:
// one such block may wait there alone, until the next cached block replaces it or the purge delay
// expires. That is the whole of the huge-block policy; reservation rounding and in-place growth are
// the same for every header-path block, and nothing above the upper bound is ever kept.
const AllocatorBlockCacheMinBytes = 16_u64 * 1024 * 1024

// Number of header-path blocks each thread can cache at its front.
//
// Recently freed blocks below [[Swag.AllocatorBlockFrontMaxBytes]] serve the thread's
// next requests without taking the block-cache lock.
const AllocatorBlockFrontCount    = 16_u32
const AllocatorBlockFrontMaxBytes = 2_u64 * 1024 * 1024
#assert(AllocatorBlockFrontMaxBytes <= AllocatorBlockCacheMinBytes)

// Number of address-based shards in the list of ordinary live headers.
//
// Sharding lets threads cycling large blocks link and unlink headers without
// usually taking the same lock.
const AllocatorHeaderShardCount = 8_u64

// Header-path blocks above this size are rounded to eight sizes per power of two.
const AllocatorLargeRoundMin = 64_u64 * 1024

// The idle delay before a periodic purge may return unused pages and cached large blocks to the system.
//
// Idle pages and cached large blocks that stay unused this long go back to the system at a periodic purge
// check reached by an allocator slow path. A scheduler worker that found no work for this long, or claimed no
// page for a heap grown large, gives its whole heap up and runs the same purge, so what finished work left
// goes back without another allocation. No other thread runs in the background: what a program frees while
// its workers already sleep stays until it allocates or submits work again, trims, or exits. The delay does
// not follow the memory pressure the host reports, which only a thread of its own could watch.
const AllocatorPurgeDelayMs = 500_u64

// Segments one purge visits at most, so that threads emptying pages meanwhile cannot keep it going.
private const AllocatorIdleSegmentTurns = 1024_u32
private var g_AllocatorPurgeDelayTicks: u64

// Pages a thread that still runs short work must have claimed before its heap is worth giving up. Below it,
// the thread keeps the few pages that work reuses.
private const AllocatorRestPages = 64_u32

// The purge delay in monotonic ticks.
private func allocatorPurgeDelay()->u64
{
    var delay = atomicGet(ref g_AllocatorPurgeDelayTicks)
    if delay == 0
    {
        delay = Swag.max(__hostMonotonicFrequency() * AllocatorPurgeDelayMs / 1000, 1)
        discard Swag.atomicExchange(ref g_AllocatorPurgeDelayTicks, delay)
    }

    return delay
}

private const AllocatorInvalidFlsId = 0xFFFF_FFFF_u64
private const AllocatorInvalidTlsId = Swag.U64.Max

struct AllocatorTracking
{
    loc:        SourceCodeLocation
    hint:       maybe string
    stack:      [16] maybe *void
    stackCount: u32
    allocId:    u32
}

// Carried only by header-path blocks.
//
// A page-path block has none of this: its size and owner are recovered from the page table.
struct AllocatorHeader
{
    allocAddr: maybe [*] void

    // Bytes reserved at 'allocAddr', and the leading part of them that is committed. Only a
    // block of the cached path, and a freed electric block, commit less than they reserve.
    allocSize:  u64
    commitSize: u64

    // Where the payload starts. An ordinary header sits right before it; an electric header sits
    // in the first page of its region, which stays readable after the payload pages are gone.
    userAddr:  u64
    userSize:  u64
    blockSize: u64
    prev:      maybe *AllocatorHeader
    next:      maybe *AllocatorHeader
    tracking:  maybe *AllocatorTracking
    alignment: u32
    isTracked: bool

    // An electric block ends near a reserved guard page, with less than one alignment unit of
    // trailing slack that holds a pattern checked on free. It carries no footer: an access reaching
    // the guard faults immediately, and so does any access to the payload once the block is freed.
    isElectric: bool
    magic:      u32
}

impl AllocatorHeader
{
    mtd region()->AllocatorRegion => {cast(u64, .allocAddr), .allocSize, .commitSize}
}

// One reservation of the header path, of which a leading part is committed.
struct AllocatorRegion
{
    address:   u64     // Zero when there is no region.
    reserved:  u64
    committed: u64
}

// One entry of the cache of freed header-path blocks.
//
// 'stamp' orders the entries by age, and 'freedAt' is the monotonic tick of the free, which the idle purge
// compares with its delay.
struct AllocatorCachedBlock
{
    using region: AllocatorRegion
    stamp:        u64
    freedAt:      u64
    next:         maybe *AllocatorCachedBlock
    prev:         maybe *AllocatorCachedBlock
}

struct AllocatorFooter
{
    magic: u32
}

private const AllocatorFooterSize = (AllocatorHasSafety or AllocatorHasDiagnostics) ? #sizeof(AllocatorFooter) : 0

// An electric header and its tracking record share the first page of their region.
#assert(#sizeof(AllocatorTracking) + #sizeof(AllocatorHeader) <= AllocatorCommitGranularity)

// An exact snapshot of what the allocator holds.
//
// Producing it walks the segment and heap lists, so the fast paths keep no counter and pay nothing for
// statistics that nobody is reading.
struct AllocatorStats
{
    // Blocks handed to callers and not yet returned, and the bytes their size classes reserve.
    countAlloc: u64
    sizeAlloc:  u64

    // Blocks sitting on a page free list, and the committed page bytes not currently handed out.
    countFree:  u64
    sizeCached: u64

    // Pages and segments this allocator holds.
    countPage:    u64
    countSegment: u64

    // Bytes committed from the operating system, and the calls that moved them. Both are process
    // wide, because segments are drawn from reservations shared by every allocator.
    sizeCommitted:   u64
    countOsCommit:   u64
    countOsDecommit: u64
    countOsReserve:  u64
}

struct AllocatorThreadClass
{
    // The page the fast path serves from, plus every other page this heap owns for the class that
    // may still have a block to give.
    page:  maybe *AllocatorPage
    first: maybe *AllocatorPage
    last:  maybe *AllocatorPage

    // Pages found exhausted, which the slow path no longer scans. A local free moves its page
    // back; a remote free queues it on the allocator's revisit stack.
    full: maybe *AllocatorPage

    // One emptied page kept on the heap, linked like the others, instead of given back: a live set
    // that spans two pages of a class would otherwise release its second page and claim it again
    // under the segment mutex every time it empties.
    spare: maybe *AllocatorPage
}

struct AllocatorThreadHeap
{
    allocator: maybe *void
    nextHeap:  maybe *AllocatorThreadHeap
    prevHeap:  maybe *AllocatorThreadHeap
    threadId:  u64
    retired:   u32

    // Counts slow-path page refills, to read the clock for the idle purge only now and then.
    purgeCountdown: u32

    // Pages taken since the heap exists, and the value and time of the last check that found it changed: they
    // tell a heap still growing from one at rest.
    claimedPages: u32
    restPages:    u32
    restSince:    u64
    classes:      [AllocatorClassCount] AllocatorThreadClass

    // The thread's front of the block cache, in the order the blocks were freed. Only the owning
    // thread touches it: freed into by its frees, taken from by its requests, purged by its own
    // purge checks, and emptied when it trims or retires.
    frontCount: u32
    front:      [AllocatorBlockFrontCount] AllocatorCachedBlock
}

// The pages of one size class that lost their owner, oldest first.
//
// A page that cannot serve an allocation goes to the end, so a claim that looks at a few pages finds
// the others next time instead of walking the same full ones again.
struct AllocatorAbandonedPages
{
    first: maybe *AllocatorPage
    last:  maybe *AllocatorPage
}

// Abandoned pages one claim looks at before it takes a fresh page. A large structure built by a thread that
// went away leaves thousands of full ones.
const AllocatorAdoptionTries = 8_u32

// One shard of the list of ordinary live headers, on a cache line of its own.
#[Swag.Align(64)]
struct AllocatorHeaderShard
{
    mutex: MutexRW
    first: maybe *AllocatorHeader
}

impl AllocatorAbandonedPages
{
    mtd append(page: *AllocatorPage)
    {
        page.prevPage = null
        page.nextPage = null
        if .last
        {
            .last.nextPage = page
        }
        else
        {
            .first = page
        }

        .last = page
    }

    // Adds the chain of pages from `first` to `last`, or nothing when there is none.
    mtd join(first, last: maybe *AllocatorPage)
    {
        if not first
        {
            return
        }

        if .last
        {
            .last.nextPage = first
        }
        else
        {
            .first = first
        }

        .last = last
    }

    mtd takeFirst()->maybe *AllocatorPage
    {
        let page = .first
        if page
        {
            .first = page.nextPage
            if not .first
            {
                .last = null
            }

            page.nextPage = null
        }

        return page
    }
}

// Fiber-local storage gives both real per-thread isolation and a destructor that runs on a thread
// the runtime never started, which is what lets an OS-owned callback thread give its pages back.
private var g_AllocatorThreadHeapFlsId = AllocatorInvalidFlsId

// A plain thread-local copy of the same pointer, which every allocation and free reads. It is several
// times cheaper to read than fiber-local storage, but owns nothing: the fiber-local slot keeps the
// cleanup, and every write to that slot writes this copy too, so both always name the same heap.
private var g_AllocatorThreadHeapTlsId = AllocatorInvalidTlsId

// Allocates page-backed blocks with optional allocation diagnostics.
//
// Alignment is zero for the default or a power of two. An invalid alignment, an unrepresentable
// size, or an operating-system allocation failure sets the request address to null. A failed
// reallocation leaves the original block live; retain its address before submitting the request.
// Bulk release and teardown require all users to have stopped accessing this allocator's blocks.
// Diagnostic options need compiler tag 'Swag.AllocatorDiagnostics'; requesting them without
// it panics. Diagnostic fields retain their layout across configurations, but their values are
// ignored when the capability is absent. Explicit memory checks are then disabled too unless
// 'Swag.AllocatorSafety' is present.
struct Allocator
{
    // Guards the diagnostic quarantine and the tracked-allocation list.
    mutex: MutexRW

    // Guards the list of tracked live headers.
    headerMutex: MutexRW

    // Guards the segment list, the thread-heap list, and the abandoned pages.
    segmentMutex: MutexRW

    firstSegment:   maybe *AllocatorSegment
    firstHeap:      maybe *AllocatorThreadHeap
    abandoned:      [AllocatorClassCount] AllocatorAbandonedPages
    abandonedCount: u64

    // Every live header belongs to one list so bulk release can discover it. Only tracked blocks
    // enter firstAlloc and supply detailed leak reports; ordinary headers enter the shard their
    // address selects.
    firstAlloc:      maybe *AllocatorHeader
    shards:          [AllocatorHeaderShardCount] AllocatorHeaderShard
    firstQuarantine: maybe *AllocatorHeader
    lastQuarantine:  maybe *AllocatorHeader

    // Bytes live through the header path, which the block cache budget follows; the live headers
    // themselves are counted by walking their lists, so an operation moves one counter only.
    headerBytes:     u64
    quarantineBytes: u64
    quarantineCount: u64

    // Recently freed header-path blocks, kept committed for reuse inside a budget. A
    // decoder that frees and reallocates an image-sized buffer per call would otherwise
    // pay a release, a reserve, and a fault per touched page on every cycle. The index
    // lives here rather than in the blocks, so searching it never touches cold memory.
    cachedBlocks:     maybe *AllocatorCachedBlock
    cachedBlockSpare: maybe *AllocatorCachedBlock
    cachedBlockBytes: u64
    cachedBlockCount: u64
    cachedBlockStamp: u64

    // Full pages that received a remote free, pushed by the freeing thread and taken back by
    // their owners' slow paths. A lock-free stack of pages: page metadata outlives every heap.
    // It and the purge deadline, which every large free reads, sit on a line of their own, away
    // from the list heads and counters other threads write on every header-path operation.
    #[Swag.Align(64)]
    revisitPages: u64

    // Monotonic tick after which idle memory is purged, or zero when no purge is pending.
    purgeDeadline: u64

    #[Swag.Align(64)]
    nextId:       u32
    installMagic: u32 = 0

    // Bounds the diagnostic quarantine, which retains freed header-path blocks for the double-free
    // and corruption diagnostics and, with memory filling on, for the write-after-free check that
    // runs when a block leaves it. Electric mode never evicts, so the bound does not apply to it.
    maxQuarantineBytes: u64
    showMaxLeaks:       u32
    breakOnAllocId:     u32
    captureAllocStack:  bool
    detectLeaks:        bool
    trackAllocations:   bool
    fillAlloc:          bool
    fillFree:           bool
    electricMode:       bool

    // Set once an electric block exists and cleared by bulk release. While it is set, a header
    // lookup first asks the host for the region, because the block's payload may be inaccessible.
    hasElectricBlocks: bool

    // Set when any diagnostic mode or fill pattern is on, which sends every operation through
    // the general path. Kept in step with the flags above by 'configure'.
    slowPath: bool
}

private var g_DefaultAllocator: Allocator

#[Swag.CallingConvention(.C)]
private func retireAllocatorThreadHeap(value: maybe *void)
{
    if not value
    {
        return
    }

    // The thread may still allocate after this callback, from a later destructor. Its fast slot must
    // not keep naming the heap that is about to be freed.
    let heap = cast(*AllocatorThreadHeap, value)
    if fastThreadHeap() == heap
    {
        setFastThreadHeap(null)
    }

    let allocator = cast(maybe *Allocator, heap.allocator)
    if allocator and allocator.installed()
    {
        allocator.retireThreadHeap(heap)
    }
}

private func allocatorThreadHeapFlsId()->u64
{
    let id = atomicGet(ref g_AllocatorThreadHeapFlsId)
    if id != AllocatorInvalidFlsId
    {
        return id
    }

    let candidate = __hostThreadStorageAlloc(ref retireAllocatorThreadHeap)
    Swag.assert(candidate != 0)

    let previous = Swag.atomicCompareExchange(ref g_AllocatorThreadHeapFlsId, AllocatorInvalidFlsId, candidate)
    if previous != AllocatorInvalidFlsId
    {
        __hostThreadStorageFree(candidate)
        return previous
    }

    return candidate
}

// Returns the thread-local slot of the fast copy, allocating it on first use. Running out of
// thread-local slots is not an error: the fiber-local slot alone still answers.
private func allocatorThreadHeapTlsId()->u64
{
    let id = atomicGet(ref g_AllocatorThreadHeapTlsId)
    if id != AllocatorInvalidTlsId
    {
        return id
    }

    let candidate = __hostTlsAlloc()
    if candidate == AllocatorInvalidTlsId
    {
        return AllocatorInvalidTlsId
    }

    let previous = Swag.atomicCompareExchange(ref g_AllocatorThreadHeapTlsId, AllocatorInvalidTlsId, candidate)
    if previous != AllocatorInvalidTlsId
    {
        __hostTlsFree(candidate)
        return previous
    }

    return candidate
}

#[Swag.Inline]
private func fastThreadHeap()->maybe *AllocatorThreadHeap
{
    let id = atomicGet(ref g_AllocatorThreadHeapTlsId)
    return id != AllocatorInvalidTlsId ? cast(maybe *AllocatorThreadHeap, __tlsGetValue(id)) : null
}

private func setFastThreadHeap(heap: maybe *AllocatorThreadHeap)
{
    let id = allocatorThreadHeapTlsId()
    if id != AllocatorInvalidTlsId
    {
        discard __hostTlsSet(id, heap)
    }
}

#[Swag.Inline]
func currentAllocatorThreadHeap()->maybe *AllocatorThreadHeap
{
    let heap = fastThreadHeap()
    if heap
    {
        return heap
    }

    return cast(maybe *AllocatorThreadHeap, __hostThreadStorageGet(allocatorThreadHeapFlsId()))
}

private func setCurrentAllocatorThreadHeap(heap: maybe *AllocatorThreadHeap)
{
    let installed = __hostThreadStorageSet(allocatorThreadHeapFlsId(), heap)
    Swag.assert(installed)
    setFastThreadHeap(heap)
}

private func currentThreadId()->u64 => __hostCurrentThreadId()

// Reports whether an alignment is one a request may carry: zero for the default, or a power of two.
#[Swag.Inline]
func isAllocatorAlignment(alignment: u32)->bool => alignment == 0 or (alignment & (alignment - 1)) == 0

// Returns the index of the cached block that fits 'size' best, or the entry count when none fits.
//
// A block up to twice the request is accepted: it is already committed and touched,
// while a miss costs a reservation, a commit, and a page fault per page.
#[Swag.Inline, Swag.Safety(.Overflow, false)]
private func bestCachedBlock(entries: [..] const AllocatorCachedBlock, size: u64)->u64
{
    let limit = size > Swag.U64.Max / 2_u64 ? Swag.U64.Max : size * 2_u64
    var best  = entries.count

    // An undersized block wraps past the allowed slack. One comparison therefore
    // rejects it, enforces the reuse limit, and keeps the closest fit.
    var bestSlack = limit - size + 1_u64
    for i in entries.count
    {
        let slack = entries[i].reserved - size
        if slack < bestSlack
        {
            best      = i
            bestSlack = slack
            if slack == 0
            {
                break
            }
        }
    }

    return best
}

// Queues a page that a remote free found on its owner's full list.
//
// The page is pushed once until a drain takes it; the queue belongs to the allocator, never to a heap, because
// a heap can retire at any moment while a page's metadata lives as long as its segment.
func allocatorQueueRevisit(page: *AllocatorPage)
{
    if Swag.atomicCompareExchange(ref page.revisitQueued, 0, 1) != 0
    {
        return
    }

    let allocator = cast(maybe *Allocator, allocatorSegmentOf(page).allocator)
    if not allocator
    {
        discard Swag.atomicExchange(ref page.revisitQueued, 0)
        return
    }

    let stack = ref allocator.revisitPages
    var head  = atomicGet(stack)
    for
    {
        page.revisitNext = head
        let seen = Swag.atomicCompareExchange(stack, head, cast(u64, page))
        if seen == head
        {
            return
        }

        head = seen
    }
}

impl Allocator
{
    const MagicAlloc     = 0xC0DEF00D
    const MagicFree      = 0xFEE1DEAD
    const AllocByte      = 0xAB
    const FreeByte       = 0xFB
    const SlackByte      = 0x5C
    const InstalledMagic = 0xA110CA7E

    // Class 0 is 8 bytes, classes 1 to 8 step by 16 up to 128, and every class above that splits a power of two into four.
    //
    // The widest step is a fifth of the class it lands in, which is the bound on how much of a page-path block
    // a request can leave unused.
    func classSize(index: u32)->u64
    {
        if index == 0
        {
            return 8
        }

        if index <= 8
        {
            return cast(u64, index) * 16
        }

        let bucket = 7 + (index - 9) / 4
        let step   = (index - 9) % 4
        return cast(u64, (5 + step)) << (bucket - 2)
    }

    // The inverse of 'classSize', in a handful of instructions and with no table walk.
    func sizeClass(size: u64)->u32
    {
        if size <= 8
        {
            return 0
        }

        if size <= 128
        {
            return cast(u32, ((size + 15) >> 4))
        }

        if size > AllocatorMaxClassSize
        {
            return AllocatorInvalidClass
        }

        let value  = size - 1
        let bucket = 63_u32 - cast(u32, Swag.leadingZeros(value))
        let step   = cast(u32, ((value >> (bucket - 2)) & 3))
        return 9_u32 + (bucket - 7_u32) * 4_u32 + step
    }

    // A block starts at its page's block area, which is aligned on the commit granularity, plus a multiple of its class size.
    //
    // A class whose size is a multiple of 'alignment' therefore aligns every one of its blocks. Returns the
    // smallest such class from 'index' up, or an invalid class when none is left below the page-path limit.
    func alignedClass(index: u32, alignment: u32)->u32
    {
        var candidate = index
        while candidate < AllocatorClassCount
        {
            if (classSize(candidate) & (cast(u64, alignment) - 1_u64)) == 0
            {
                return candidate
            }

            candidate += 1
        }

        return AllocatorInvalidClass
    }

    func classUnitShift(index: u32)->u32 => index >= AllocatorMediumFirstClass ? AllocatorMediumUnitShift : AllocatorSmallUnitShift

    func memAlign(value: u64, alignment: u32)->u64
    {
        let toAlign = cast(u64, (alignment != 0 ? alignment : cast(u32, #sizeof(*void)))) - 1_u64
        if value > Swag.U64.Max - toAlign
        {
            return 0
        }

        return (value + toAlign) & ~toAlign
    }

    func printDisplaySize(value: u64)
    {
        #static if AllocatorHasDiagnostics
        {
            var size = value
            if size < 1024
            {
                Swag.print(size, " bytes")
                return
            }

            size /= 1024
            if size < 1024
            {
                Swag.print(size, " KB")
                return
            }

            size /= 1024
            if size < 1024
            {
                Swag.print(size, " MB")
                return
            }

            size /= 1024
            Swag.print(size, " GB")
        }
    }

    // Initializes an allocator, with leak reporting enabled when diagnostics are compiled.
    mtd setup()
    {
        Swag.init(me, 1)
        .installMagic = InstalledMagic
        .configure(false, AllocatorHasDiagnostics, false, false, false)
    }

    // Selects diagnostic modes already compiled through 'Swag.AllocatorDiagnostics'.
    //
    // Without that compiler tag, all arguments need to be false; another value panics.
    // Tags are fixed before module setup and cannot be changed by this method.
    mtd configure(electricMode: bool, detectLeaks: bool, captureStack: bool, trackAllocations: bool, fillMemory: bool)
    {
        #static if AllocatorHasDiagnostics
        {
            .maxQuarantineBytes = 16 * 1024 * 1024
            .showMaxLeaks       = 100
            .breakOnAllocId     = 0
            .captureAllocStack  = captureStack
            .detectLeaks        = detectLeaks
            .trackAllocations   = trackAllocations
            .fillAlloc          = fillMemory
            .fillFree           = fillMemory
            .electricMode       = electricMode
            .slowPath           = .diagnosticMode() or fillMemory
        }
        else
        {
            if electricMode or detectLeaks or captureStack or trackAllocations or fillMemory
            {
                Swag.panic("allocator diagnostics need compiler tag 'Swag.AllocatorDiagnostics'; add '--tag Swag.AllocatorDiagnostics' before compiling", #curlocation)
            }
        }
    }

    mtd installed()->bool => .installMagic == InstalledMagic

    #[Swag.Inline]
    mtd diagnosticMode()->bool
    {
        #static if AllocatorHasDiagnostics
        {
            return .trackAllocations or .captureAllocStack or .electricMode or .breakOnAllocId != 0
        }
        else
        {
            return false
        }
    }

    // ###################################################################################
    // Operating system blocks, used by the header path and by the thread-heap records
    // ###################################################################################

    // Reserves 'reserveSize' bytes and commits the first 'commitSize' of them.
    //
    // A reservation whose commit is refused is released again, so a failure leaves nothing behind.
    mtd osAllocPartial(reserveSize: u64, commitSize: u64)->maybe [*] u8
    {
        let address = allocatorOsReserve(reserveSize)
        if not address
        {
            return null
        }

        if not allocatorOsCommit(cast(u64, address), commitSize)
        {
            __hostPageRelease(address, reserveSize)
            return null
        }

        return address
    }

    mtd osAlloc(size: u64)->maybe [*] u8
    {
        let rounded = memAlign(size, cast(u32, AllocatorCommitGranularity))
        if rounded == 0
        {
            return null
        }

        return .osAllocPartial(rounded, rounded)
    }

    // Reserves one extra page past the block and leaves it uncommitted.
    //
    // Electric mode places the aligned payload immediately before it, leaving only the slack required by
    // alignment.
    mtd osAllocGuarded(commitBytes: u64)->maybe [*] u8
    {
        #static if AllocatorHasDiagnostics
        {
            if commitBytes == 0 or commitBytes > Swag.U64.Max - AllocatorCommitGranularity
            {
                return null
            }

            return .osAllocPartial(commitBytes + AllocatorCommitGranularity, commitBytes)
        }

        return null
    }

    mtd osFree(address: maybe *void, reservedSize, committedSize: u64)
    {
        if not address
        {
            return
        }

        // Return the complete reservation, but subtract only pages that were committed.
        let roundedReserved  = memAlign(reservedSize, cast(u32, AllocatorCommitGranularity))
        let roundedCommitted = memAlign(committedSize, cast(u32, AllocatorCommitGranularity))
        allocatorHostPageRelease(address, roundedReserved, roundedCommitted)

        atomicSubU64(ref g_AllocatorCommittedBytes, roundedCommitted)
        atomicAddU64(ref g_AllocatorOsDecommitCount, 1)
    }

    mtd osFree(region: AllocatorRegion)
    {
        .osFree(cast(*void, region.address), region.reserved, region.committed)
    }

    // ###################################################################################
    // Thread heaps
    // ###################################################################################

    mtd allocateThreadHeap()->maybe *AllocatorThreadHeap
    {
        let address = .osAlloc(#sizeof(AllocatorThreadHeap))
        if not address
        {
            return null
        }

        Swag.memset(address, 0, #sizeof(AllocatorThreadHeap))
        let heap = cast(*AllocatorThreadHeap, address)
        heap.allocator = me
        heap.threadId  = currentThreadId()

        .segmentMutex.lock()
        heap.nextHeap = .firstHeap
        if .firstHeap
        {
            .firstHeap.prevHeap = heap
        }

        .firstHeap = heap
        .segmentMutex.unlock()

        return heap
    }

    #[Swag.Inline]
    mtd threadHeap()->maybe *AllocatorThreadHeap
    {
        // 'retired' is only ever set from the owning thread, so reading it needs no barrier here.
        let heap = currentAllocatorThreadHeap()
        if heap and heap.allocator == me and heap.retired == 0
        {
            return heap
        }

        return .installThreadHeap(heap)
    }

    // Returns the calling thread's live heap when it belongs to this allocator, and never installs one.
    #[Swag.Inline]
    mtd ownThreadHeap()->maybe *AllocatorThreadHeap
    {
        // 'retired' is only ever set from the owning thread, so reading it needs no barrier here.
        let heap = currentAllocatorThreadHeap()
        return heap and heap.allocator == me and heap.retired == 0 ? heap : null
    }

    // Gives the calling thread a heap of this allocator, the first time it allocates or after the slot was handed to another allocator.
    mtd installThreadHeap(heap: maybe *AllocatorThreadHeap)->maybe *AllocatorThreadHeap
    {
        // The slot holds another allocator's heap, which happens when a program installs a second
        // allocator on a thread that already allocated. Give the old one back before replacing it.
        if heap
        {
            setCurrentAllocatorThreadHeap(null)
            let oldAllocator = cast(maybe *Allocator, heap.allocator)
            oldAllocator?.retireThreadHeap(heap)
        }

        let newHeap = .allocateThreadHeap()
        if not newHeap
        {
            return null
        }

        setCurrentAllocatorThreadHeap(newHeap)
        return newHeap
    }

    // Gives every page the heap still owns back: emptied ones to their segment, the rest to the abandoned list where any thread can adopt them.
    //
    // The page table outlives the heap, so a remote free racing with this only ever lands on storage that is
    // still mapped.
    mtd retireThreadHeap(heap: *AllocatorThreadHeap)
    {
        if Swag.atomicExchange(ref heap.retired, 1) != 0
        {
            return
        }

        .purgeFront(heap, Swag.U64.Max)

        // Releasing pages costs system calls, so only the lists are changed under the segment mutex,
        // which every thread claiming a page needs.
        var left:  [AllocatorClassCount] AllocatorAbandonedPages
        var count: u64
        for i in AllocatorClassCount
        {
            let cls = ref heap.classes[i]
            for list in [cls.first, cls.full]
            {
                var scan = list
                while scan
                {
                    let next = scan.nextPage
                    scan.inFull = 0
                    scan.collectRemote()
                    if scan.used == 0
                    {
                        allocatorSegmentOf(scan).releasePage(scan)
                    }
                    else
                    {
                        scan.ownerHeap = null
                        scan.state     = .Abandoned
                        left[i].append(scan)
                        count += 1
                    }

                    scan = next
                }
            }

            cls.page  = null
            cls.first = null
            cls.last  = null
            cls.full  = null
            cls.spare = null
        }

        .segmentMutex.lock()
        for i in AllocatorClassCount
        {
            .abandoned[i].join(left[i].first, left[i].last)
        }

        atomicAddU64(ref .abandonedCount, count)
        .unlinkHeap(heap)
        .segmentMutex.unlock()

        .osFree(heap, #sizeof(AllocatorThreadHeap), #sizeof(AllocatorThreadHeap))
    }

    // Releases the abandoned pages whose last block was freed.
    //
    // The pages leave the lists while they are read, so no other thread adopts one meanwhile and the
    // segment mutex is never held through a system call.
    mtd collectAbandoned()
    {
        if atomicGet(ref .abandonedCount) == 0
        {
            return
        }

        .segmentMutex.lock()
        var taken = .abandoned
        for ref list in .abandoned
        {
            deref list = {}
        }

        discard Swag.atomicExchange(ref .abandonedCount, 0)
        .segmentMutex.unlock()

        var left:  [AllocatorClassCount] AllocatorAbandonedPages
        var count: u64
        for i in AllocatorClassCount
        {
            var scan = taken[i].first
            while scan
            {
                let next = scan.nextPage
                scan.collectRemote()
                if scan.used == 0
                {
                    allocatorSegmentOf(scan).releasePage(scan)
                }
                else
                {
                    left[i].append(scan)
                    count += 1
                }

                scan = next
            }
        }

        .segmentMutex.lock()
        for i in AllocatorClassCount
        {
            .abandoned[i].join(left[i].first, left[i].last)
        }

        atomicAddU64(ref .abandonedCount, count)
        .segmentMutex.unlock()
    }

    // Decommits every idle page, one segment at a time so that a thread claiming a page waits for one segment
    // at most.
    private mtd decommitIdle()
    {
        var turns = 0_u32
        while allocatorIdleBytes() != 0 and turns < AllocatorIdleSegmentTurns
        {
            .segmentMutex.lock()
            var segment: maybe *AllocatorSegment = .firstSegment
            while segment and (atomicGet(ref segment.idleMask) & ~atomicGet(ref segment.pageMask)) == 0
            {
                segment = segment.nextSegment
            }

            segment?.decommitIdlePages()
            .segmentMutex.unlock()
            if not segment
            {
                return
            }

            turns += 1
        }
    }

    // Unlinks a heap from the allocator's list. The caller holds the segment mutex.
    mtd unlinkHeap(heap: *AllocatorThreadHeap)
    {
        if heap.prevHeap
        {
            heap.prevHeap.nextHeap = heap.nextHeap
        }
        else
        {
            .firstHeap = heap.nextHeap
        }

        if heap.nextHeap
        {
            heap.nextHeap.prevHeap = heap.prevHeap
        }

        heap.prevHeap = null
        heap.nextHeap = null
    }

    // ###################################################################################
    // Page path
    // ###################################################################################

    mtd linkPage(heap: *AllocatorThreadHeap, page: *AllocatorPage)
    {
        let cls = ref heap.classes[page.classIndex]
        page.prevPage = cls.last
        page.nextPage = null
        if cls.last
        {
            cls.last.nextPage = page
        }
        else
        {
            cls.first = page
        }

        cls.last = page
    }

    mtd linkPageFront(heap: *AllocatorThreadHeap, page: *AllocatorPage)
    {
        let cls = ref heap.classes[page.classIndex]
        page.prevPage = null
        page.nextPage = cls.first
        if cls.first
        {
            cls.first.prevPage = page
        }
        else
        {
            cls.last = page
        }

        cls.first = page
    }

    // Unlinks a page from whichever of its class's lists holds it.
    mtd unlinkPage(heap: *AllocatorThreadHeap, page: *AllocatorPage)
    {
        let cls = ref heap.classes[page.classIndex]
        if page.prevPage
        {
            page.prevPage.nextPage = page.nextPage
        }
        else if page.inFull
        {
            cls.full = page.nextPage
        }
        else
        {
            cls.first = page.nextPage
        }

        if page.nextPage
        {
            page.nextPage.prevPage = page.prevPage
        }
        else if not page.inFull
        {
            cls.last = page.prevPage
        }

        if cls.page == page
        {
            cls.page = null
        }

        page.prevPage = null
        page.nextPage = null
    }

    // Adopts an abandoned page of the class, or carves a new one out of a segment.
    //
    // The caller must not hold the segment mutex.
    mtd acquirePageForClass(heap: *AllocatorThreadHeap, classIndex: u32)->maybe *AllocatorPage
    {
        let blockSize = cast(u32, classSize(classIndex))
        let unitShift = classUnitShift(classIndex)

        heap.claimedPages += 1
        .segmentMutex.lock()
        defer .segmentMutex.unlock()

        let orphans = ref .abandoned[classIndex]
        for _ in AllocatorAdoptionTries
        {
            let page = orphans.takeFirst()
            if not page
            {
                break
            }

            page.collectRemote()
            if not page.hasRoom()
            {
                orphans.append(page)
                continue
            }

            atomicSubU64(ref .abandonedCount, 1)
            page.state     = .Owned
            page.ownerHeap = heap
            .linkPage(heap, page)
            return page
        }

        var segment: maybe *AllocatorSegment = .firstSegment
        while segment
        {
            if segment.unitShift == unitShift
            {
                let page = segment.acquirePage(classIndex, blockSize)
                if page
                {
                    page.ownerHeap = heap
                    .linkPage(heap, page)
                    return page
                }
            }

            segment = segment.nextSegment
        }

        let fresh = allocatorAcquireSegment(me, unitShift)
        if not fresh
        {
            return null
        }

        // Every page of a fresh segment is free, so only a refused commit leaves it without one;
        // it then goes back to the pool instead of staying linked here empty.
        let page = fresh.acquirePage(classIndex, blockSize)
        if not page
        {
            allocatorReleaseSegment(fresh)
            return null
        }

        fresh.nextSegment = .firstSegment
        if .firstSegment
        {
            .firstSegment.prevSegment = fresh
        }

        .firstSegment = fresh

        page.ownerHeap = heap
        .linkPage(heap, page)
        return page
    }

    // Moves a page the slow path found exhausted to its class's full list.
    //
    // The page is marked before its remote list is read again; 'pushRemote' publishes a block before reading
    // the mark, so one of the two always sees the other and no block freed into a page going full is stranded
    // there. Returns false, the page back on the scanned list, when such a block arrived.
    mtd parkFullPage(heap: *AllocatorThreadHeap, page: *AllocatorPage)->bool
    {
        .unlinkPage(heap, page)
        discard Swag.atomicExchange(ref page.inFull, 1)
        if atomicGet(ref page.remoteFree) != 0
        {
            discard Swag.atomicExchange(ref page.inFull, 0)
            .linkPageFront(heap, page)
            return false
        }

        let cls = ref heap.classes[page.classIndex]
        page.prevPage = null
        page.nextPage = cls.full
        if cls.full
        {
            cls.full.prevPage = page
        }

        cls.full = page
        return true
    }

    // Puts a full page back on the scanned list, behind the pages already there.
    //
    // Clearing the mark needs no barrier: a remote free that still sees it only queues the page once more.
    mtd unparkFullPage(heap: *AllocatorThreadHeap, page: *AllocatorPage)
    {
        .unlinkPage(heap, page)
        page.inFull = 0
        .linkPage(heap, page)
    }

    // Takes back the full pages of this heap that received remote frees.
    //
    // Pages of other heaps go back on the stack for their owners.
    mtd reviveFullPages(heap: *AllocatorThreadHeap)
    {
        if atomicGet(ref .revisitPages) == 0
        {
            return
        }

        var list = Swag.atomicExchange(ref .revisitPages, 0)
        while list
        {
            let page = cast(*AllocatorPage, list)
            list = page.revisitNext
            discard Swag.atomicExchange(ref page.revisitQueued, 0)
            if page.ownerHeap == heap
            {
                if page.inFull
                {
                    .unparkFullPage(heap, page)
                }
            }
            else if page.ownerHeap and atomicGet(ref page.inFull)
            {
                allocatorQueueRevisit(page)
            }
        }
    }

    // Gives idle pages back once idle memory has existed for the purge delay, and cached large blocks freed longer ago than that delay.
    //
    // The first check that sees idle memory arms the deadline; the first one past it purges. Costs one clock
    // read per check while idle memory exists, and nothing otherwise.
    mtd maybePurge()
    {
        let delay = allocatorPurgeDelay()

        // An armed deadline is the common case while idle memory exists; only arming it reads the
        // counters other threads keep writing.
        let own      = .ownThreadHeap()
        let deadline = atomicGet(ref .purgeDeadline)
        if deadline == 0
        {
            if allocatorIdleBytes() != 0 or
               atomicGet(ref .cachedBlockCount) != 0 or
               atomicGet(ref .abandonedCount) != 0 or
               (own and own.frontCount != 0)
            {
                discard Swag.atomicCompareExchange(ref .purgeDeadline, 0, __hostMonotonicTicks() + delay)
            }

            return
        }

        let now = __hostMonotonicTicks()
        if now < deadline or Swag.atomicCompareExchange(ref .purgeDeadline, deadline, 0) != deadline
        {
            return
        }

        // The front belongs to this thread alone, so only its own purge check can empty it.
        if own and now >= delay
        {
            .purgeFront(own, now - delay)
        }

        .purgeShared(now, delay)
    }

    // Gives back the memory no thread owns: abandoned pages freed since, idle pages, and the cached large
    // blocks freed longer ago than 'delay'.
    mtd purgeShared(now, delay: u64)
    {
        .collectAbandoned()
        .decommitIdle()
        if not .diagnosticMode()
        {
            .mutex.lock()
            var scan = .cachedBlocks
            while scan
            {
                let entry = scan
                let next  = scan.next
                // A block freed by a thread that read the clock after this one is newer than 'now'.
                if entry.freedAt >= now or now - entry.freedAt < delay
                {
                    scan = next
                    continue
                }

                .removeCachedBlock(entry)
                .osFree(entry.region)
                .recycleCachedBlock(entry)
                scan = next
            }

            .mutex.unlock()
        }
    }

    // Serves a block when the class's current page has none left.
    //
    // Takes back full pages that other threads freed into, then looks through the pages that may still give a
    // block, parking the exhausted ones on the full list so that a growing live set is not rescanned page after
    // page, then asks for a new one.
    mtd acquireBlockSlow(heap: *AllocatorThreadHeap, classIndex: u32)->u64
    {
        let cls = ref heap.classes[classIndex]
        .reviveFullPages(heap)

        // A page runs out every few hundred allocations; one in 64 is often enough to notice that
        // idle memory has outlived the purge delay, and keeps the clock off the common slow path.
        heap.purgeCountdown += 1
        if (heap.purgeCountdown & 63) == 0
        {
            .maybePurge()
        }

        var scan = cls.first
        while scan
        {
            let next = scan.nextPage
            scan.collectRemote()
            var block = scan.acquireBlock()
            if block == 0 and scan.extendCommit()
            {
                block = scan.acquireBlock()
            }

            if block == 0 and not .parkFullPage(heap, scan)
            {
                scan.collectRemote()
                block = scan.acquireBlock()
            }

            if block != 0
            {
                cls.page = scan
                return block
            }

            scan = next
        }

        // A thread can retire with every block on one of its pages still live. Such a page remains
        // adoptable once one of them is freed. The commit of an adopted page can still be refused, so
        // keep looking until an abandoned or fresh page can actually provide a block.
        for
        {
            let page = .acquirePageForClass(heap, classIndex)
            if not page
            {
                return 0
            }

            cls.page = page
            var block = page.acquireBlock()
            if block == 0 and page.extendCommit()
            {
                block = page.acquireBlock()
            }

            if block != 0
            {
                return block
            }
        }
    }

    #[Swag.Inline]
    mtd acquireBlock(heap: *AllocatorThreadHeap, classIndex: u32)->u64
    {
        let page = heap.classes[classIndex].page
        if page
        {
            let block = page.acquireBlock()
            if block != 0
            {
                return block
            }
        }

        return .acquireBlockSlow(heap, classIndex)
    }

    // Returns an empty page to its segment.
    //
    // The page the fast path is serving from is kept, so an allocate/free pair on a single block never touches
    // the operating system.
    mtd retirePage(heap: *AllocatorThreadHeap, page: *AllocatorPage)
    {
        let cls = ref heap.classes[page.classIndex]
        if cls.page == page or cls.spare == page
        {
            return
        }

        // An emptied page replaces a spare that has been used since; while the spare is still
        // empty, the page goes back.
        if cls.spare == null or cls.spare.used != 0
        {
            cls.spare = page
            return
        }

        .unlinkPage(heap, page)
        allocatorSegmentOf(page).releasePage(page)
    }

    // ###################################################################################
    // Header path
    // ###################################################################################

    // Recovers the header of a header-path block from its payload address.
    //
    // An ordinary header sits right before the payload. An electric header sits in the first page of the
    // block's region, which the host names from any address of the reservation; the payload may be
    // inaccessible, so nothing next to it is read before such a region has been ruled out.
    mtd headerOf(address: u64)->*AllocatorHeader
    {
        if AllocatorHasDiagnostics and .hasElectricBlocks
        {
            let header = .electricHeaderOf(address)
            if header
            {
                return header
            }
        }

        return adjacentHeaderOf(address)
    }

    func adjacentHeaderOf(address: u64)->*AllocatorHeader => cast(*AllocatorHeader, (address - #sizeof(AllocatorHeader)))

    // The electric header of the region holding 'address', or null when no such region holds it.
    mtd electricHeaderOf(address: u64)->maybe *AllocatorHeader
    {
        #static if AllocatorHasDiagnostics
        {
            let base = __hostPageAllocationBase(address)
            if base == 0
            {
                return null
            }

            let header = cast(*AllocatorHeader, (base + #sizeof(AllocatorTracking)))
            if (header.magic != MagicAlloc and header.magic != MagicFree) or
               not header.isElectric or
               header.userAddr != address
            {
                return null
            }

            return header
        }

        return null
    }

    mtd userAddress(header: *AllocatorHeader)->[*] u8 => cast([*] u8, header.userAddr)

    mtd footer(header: *AllocatorHeader)->*AllocatorFooter => cast(*AllocatorFooter, (.userAddress(header) + header.userSize))

    // An electric block has no footer: only alignment slack separates its payload from the guard.
    mtd footerMagic(header: *AllocatorHeader)->u32
    {
        #static if AllocatorHasSafety or AllocatorHasDiagnostics
        {
            return (AllocatorHasDiagnostics and header.isElectric) ? header.magic : .footer(header).magic
        }
        else
        {
            return 0
        }
    }

    #[Swag.Inline]
    mtd setFooterMagic(header: *AllocatorHeader, value: u32)
    {
        #static if (AllocatorHasSafety or AllocatorHasDiagnostics)
        {
            if not (AllocatorHasDiagnostics and header.isElectric)
            {
                .footer(header).magic = value
            }
        }
    }

    // The location a diagnostic reports for a freed block: where it was freed, when that is known.
    mtd reportLocation(header: *AllocatorHeader, callerLoc: SourceCodeLocation)->SourceCodeLocation
    {
        #static if AllocatorHasDiagnostics
        {
            let tracking = header.tracking
            if tracking and tracking.loc.fileName
            {
                return tracking.loc
            }
        }

        return callerLoc
    }

    // Checks the header, footer, and enabled fill pattern of a quarantined block.
    //
    // The payload must still hold the pattern written when it was freed. A freed
    // electric payload is inaccessible, so a write into it has already faulted.
    mtd checkFree(header: *AllocatorHeader, callerLoc = #callerlocation)
    {
        #static if AllocatorHasDiagnostics
        {
            if header.magic != MagicFree or .footerMagic(header) != MagicFree
            {
                Swag.panic("memory block corruption", callerLoc)
            }

            if not .fillFree or header.isElectric
            {
                return
            }

            let payload = .userAddress(header)
            for i in header.userSize
            {
                if payload[i] != FreeByte
                {
                    Swag.panic("memory block was written after being freed", .reportLocation(header, callerLoc))
                }
            }
        }
    }

    mtd checkAllocated(header: *AllocatorHeader, callerLoc = #callerlocation)
    {
        #static if (AllocatorHasSafety or AllocatorHasDiagnostics)
        {
            let footMagic = .footerMagic(header)
            if (header.magic != MagicAlloc and header.magic != MagicFree) or
               (footMagic != MagicAlloc and footMagic != MagicFree)
            {
                Swag.panic("memory block corruption", callerLoc)
            }

            if header.magic == MagicFree
            {
                Swag.panic("memory block is freed twice", .reportLocation(header, callerLoc))
            }
        }
    }

    // Reports a write into the slack between an electric payload and its guard page.
    mtd checkSlack(header: *AllocatorHeader, callerLoc: SourceCodeLocation)
    {
        #static if AllocatorHasDiagnostics
        {
            let slack = cast([*] u8, (header.userAddr + header.userSize))
            let guard = cast(u64, header.allocAddr) + header.allocSize - AllocatorCommitGranularity
            let count = guard - header.userAddr - header.userSize
            for i in count
            {
                if slack[i] != SlackByte
                {
                    Swag.panic("memory block was written past its end", callerLoc)
                }
            }
        }
    }

    // Makes a freed electric payload inaccessible and returns its committed memory.
    //
    // Every page after the header page is decommitted and stays reserved. Its address
    // is never reused, so any later access faults.
    mtd retireElectricPayload(header: *AllocatorHeader)
    {
        #static if AllocatorHasDiagnostics
        {
            let base  = cast(u64, header.allocAddr)
            let start = base + AllocatorCommitGranularity
            allocatorOsDecommit(start, base + header.commitSize - start)
            header.commitSize = AllocatorCommitGranularity
        }
    }

    // Multiplicative mixing reaches changing address bits even for strongly aligned reservations.
    //
    // The golden-ratio product wraps on purpose; scale its high word into the shard count.
    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd shardOf(header: *AllocatorHeader)->*AllocatorHeaderShard
    {
        let pageNumber = cast(u64, header) / AllocatorCommitGranularity
        let mixed      = pageNumber * 0x9E37_79B9_7F4A_7C15_u64
        let index      = ((mixed >> 32) * AllocatorHeaderShardCount) >> 32
        return ref .shards[index]
    }

    mtd linkAllocated(header: *AllocatorHeader)
    {
        let shard = .shardOf(header)
        let mutex = (AllocatorHasDiagnostics and header.isTracked) ? ref .headerMutex : ref shard.mutex
        let first = (AllocatorHasDiagnostics and header.isTracked) ? ref .firstAlloc : ref shard.first
        mutex.lock()
        defer mutex.unlock()
        header.prev = null
        header.next = deref first
        if header.next
        {
            header.next.prev = header
        }

        deref first = header
    }

    mtd unlinkAllocated(header: *AllocatorHeader)
    {
        let shard = .shardOf(header)
        let mutex = (AllocatorHasDiagnostics and header.isTracked) ? ref .headerMutex : ref shard.mutex
        let first = (AllocatorHasDiagnostics and header.isTracked) ? ref .firstAlloc : ref shard.first
        mutex.lock()
        defer mutex.unlock()
        if not header.prev
        {
            deref first = header.next
        }
        else
        {
            header.prev.next = header.next
        }

        if header.next
        {
            header.next.prev = header.prev
        }

        header.prev = null
        header.next = null
    }

    // Holds a freed block instead of unmapping it.
    //
    // A second free is diagnosed through its header. A block leaving the quarantine is checked: header and
    // footer always, the payload pattern too when memory filling is on.
    mtd quarantine(header: *AllocatorHeader)
    {
        #static if AllocatorHasDiagnostics
        {
            header.prev = .lastQuarantine
            header.next = null
            if .lastQuarantine
            {
                .lastQuarantine.next = header
            }
            else
            {
                .firstQuarantine = header
            }

            .lastQuarantine  = header
            .quarantineBytes += header.allocSize
            .quarantineCount += 1

            // Electric mode never evicts: an address it handed out is never handed out again, so a
            // pointer kept past its free can never reach a different, live allocation.
            while not .electricMode and .firstQuarantine and .quarantineBytes > .maxQuarantineBytes
            {
                let oldest = .firstQuarantine
                .checkFree(oldest)
                .firstQuarantine = oldest.next
                if .firstQuarantine
                {
                    .firstQuarantine.prev = null
                }
                else
                {
                    .lastQuarantine = null
                }

                Swag.assert(.quarantineBytes >= oldest.allocSize)
                .quarantineBytes -= oldest.allocSize
                .quarantineCount -= 1
                .osFree(oldest.region())
            }
        }
    }

    // Rounds a header-path block up to one of eight sizes per power of two.
    //
    // Blocks requested with slightly different sizes can share the cache. Rounding
    // wastes at most an eighth of the block in address space and commitment; the
    // allocator never touches pages past the request.
    func largeBlockSize(size: u64)->u64
    {
        if size <= AllocatorLargeRoundMin
        {
            return size
        }

        let bucket = 63 - cast(u64, Swag.leadingZeros(size - 1))
        let step   = Swag.max(1_u64 << (bucket - 3), cast(u64, AllocatorCommitGranularity))
        if size > Swag.U64.Max - step
        {
            return size
        }

        return (size + step - 1) & ~(step - 1)
    }

    // Takes the cached block that fits 'size' best, or returns no region when none fits.
    mtd popCachedBlock(size: u64)->AllocatorRegion
    {
        if atomicGet(ref .cachedBlockCount) == 0
        {
            return {}
        }

        .mutex.lock()
        defer .mutex.unlock()

        let limit = size > Swag.U64.Max / 2_u64 ? Swag.U64.Max : size * 2_u64
        var best: maybe *AllocatorCachedBlock
        var bestSlack = limit - size + 1_u64
        var scan = .cachedBlocks
        while scan
        {
            if scan.reserved >= size
            {
                let slack = scan.reserved - size
                if slack < bestSlack
                {
                    best      = scan
                    bestSlack = slack
                    if slack == 0
                    {
                        break
                    }
                }
            }

            scan = scan.next
        }

        if not best
        {
            return {}
        }

        let region = best.region
        .removeCachedBlock(best)
        .recycleCachedBlock(best)
        return region
    }

    // Removes an entry from the linked cache. The caller holds the mutex.
    mtd removeCachedBlock(entry: *AllocatorCachedBlock)
    {
        if entry.prev
        {
            entry.prev.next = entry.next
        }
        else
        {
            .cachedBlocks = entry.next
        }

        if entry.next
        {
            entry.next.prev = entry.prev
        }

        .cachedBlockBytes -= entry.committed
        atomicSubU64(ref .cachedBlockCount, 1)
        entry.next = null
        entry.prev = null
    }

    // Keeps metadata for reuse so frequent block cycles do not allocate from the bootstrap heap.
    mtd recycleCachedBlock(entry: *AllocatorCachedBlock)
    {
        entry.prev = null
        entry.next = .cachedBlockSpare
        .cachedBlockSpare = entry
    }

    // Sets the committed-byte budget to the live header-path bytes, with a floor for a few large buffers.
    //
    // Programs working with large buffers can recycle them while returning memory when
    // they are done. The floor absorbs cycles involving a few large buffers.
    mtd blockCacheBudget()->u64
    {
        let live = atomicGet(ref .headerBytes)
        return Swag.max(live, AllocatorBlockCacheMinBytes)
    }

    // Keeps a freed operating-system block committed for reuse.
    //
    // Beyond the budget the oldest cached blocks go back to the operating system first, so the resident cost
    // of the cache stays bounded whatever the churn. The budget counts committed bytes.
    mtd cacheFreedBlock(region: AllocatorRegion)
    {
        if region.address == 0
        {
            return
        }

        let committed = region.committed

        // Front-sized blocks always fit the minimum cache budget. Keep their local frees
        // independent of the live-byte counter shared by all allocating threads.
        if committed <= AllocatorBlockFrontMaxBytes
        {
            let heap = .ownThreadHeap()
            if heap and heap.frontCount < AllocatorBlockFrontCount
            {
                heap.front[heap.frontCount] = {region, stamp: 0, freedAt: __hostMonotonicTicks()}
                heap.frontCount += 1
                return
            }
        }

        // A program cycling one buffer bigger than everything else it holds, a decoder with its
        // frame for instance, would otherwise reserve, fault in and release that buffer on every
        // cycle: one block above the budget may wait in the cache alone.
        let budget = .blockCacheBudget()
        if committed > budget and atomicGet(ref .cachedBlockCount) != 0
        {
            .osFree(region)
            return
        }

        // Read before taking the lock, which every thread cycling large blocks contends for.
        let now = __hostMonotonicTicks()
        .mutex.lock()
        var count = atomicGet(ref .cachedBlockCount)
        while count != 0 and .cachedBlockBytes + committed > budget
        {
            var oldest = unwrap .cachedBlocks
            var scan = oldest.next
            while scan
            {
                if scan.stamp < oldest.stamp
                {
                    oldest = scan
                }

                scan = scan.next
            }

            let evictedRegion = oldest.region
            .removeCachedBlock(oldest)
            .osFree(evictedRegion)
            .recycleCachedBlock(oldest)
            count = atomicGet(ref .cachedBlockCount)
        }

        let reused = .cachedBlockSpare
        var block: *AllocatorCachedBlock
        if reused
        {
            block = reused
            .cachedBlockSpare = reused.next
        }
        else
        {
            let created = __bootstrapAlloc(#sizeof(AllocatorCachedBlock))
            if not created
            {
                .mutex.unlock()
                .osFree(region)
                return
            }

            block = cast(*AllocatorCachedBlock, created)
        }

        .cachedBlockStamp += 1
        block.region  = region
        block.stamp   = .cachedBlockStamp
        block.freedAt = now
        block.prev    = null
        block.next    = .cachedBlocks
        let head = .cachedBlocks
        if head
        {
            head.prev = block
        }

        .cachedBlocks = block
        .cachedBlockBytes += committed
        atomicAddU64(ref .cachedBlockCount, 1)
        .mutex.unlock()
    }

    // Takes the block of the thread's front that fits 'size' best, or returns no region when none fits.
    mtd popFrontBlock(heap: *AllocatorThreadHeap, size: u64)->AllocatorRegion
    {
        let best = bestCachedBlock(Swag.makeSlice(ref heap.front[0], heap.frontCount), size)
        if best == heap.frontCount
        {
            return {}
        }

        let region = heap.front[best].region
        heap.frontCount  -= 1
        heap.front[best] = heap.front[heap.frontCount]
        return region
    }

    // Returns old front-cache blocks to the operating system.
    //
    // Blocks freed before 'before' are returned; the largest tick selects every block.
    mtd purgeFront(heap: *AllocatorThreadHeap, before: u64)
    {
        var i = 0_u32
        while i < heap.frontCount
        {
            let entry = heap.front[i]
            if entry.freedAt >= before
            {
                i += 1
                continue
            }

            heap.frontCount -= 1
            heap.front[i]   = heap.front[heap.frontCount]
            .osFree(entry.region)
        }
    }

    // Gives every cached block back to the operating system. The caller holds the mutex.
    mtd drainBlockCache()
    {
        var scan = .cachedBlocks
        while scan
        {
            let next = scan.next
            .osFree(scan.region)
            __bootstrapFree(cast([*] void, scan))
            scan = next
        }

        scan = .cachedBlockSpare
        while scan
        {
            let next = scan.next
            __bootstrapFree(cast([*] void, scan))
            scan = next
        }

        .cachedBlocks = null
        .cachedBlockSpare = null
        .cachedBlockBytes = 0
        Swag.atomicStore(ref .cachedBlockCount, 0)
    }

    // Takes a region with 'needed' committed bytes for the header path, or returns no region when
    // the system refuses one.
    mtd acquireRegion(needed: u64)->AllocatorRegion
    {
        if AllocatorHasDiagnostics and .electricMode
        {
            return {cast(u64, .osAllocGuarded(needed)), needed + AllocatorCommitGranularity, needed}
        }

        if .diagnosticMode()
        {
            return {cast(u64, .osAlloc(needed)), needed, needed}
        }

        // The reservation is rounded so blocks of neighbouring sizes can share it, but only the
        // pages the request reaches are committed; a cached block that committed fewer gets the
        // missing pages committed here.
        let size   = largeBlockSize(needed)
        let heap   = .ownThreadHeap()
        var region = heap ? .popFrontBlock(heap, size) : AllocatorRegion{}
        if region.address == 0
        {
            region = .popCachedBlock(size)
        }

        if region.address != 0
        {
            if region.committed >= needed
            {
                return region
            }

            if allocatorOsCommit(region.address + region.committed, needed - region.committed)
            {
                region.committed = needed
                return region
            }

            .cacheFreedBlock(region)
        }

        return {cast(u64, .osAllocPartial(size, needed)), size, needed}
    }

    // Fills the tracking record of a new block, when a diagnostic mode keeps one. Never inlined: the
    // captured stack skips its frame.
    #[Swag.NoInline]
    mtd recordTracking(header: *AllocatorHeader, request: *AllocatorRequest)
    {
        #static if AllocatorHasDiagnostics
        {
            let tracking = header.tracking
            if not tracking
            {
                return
            }

            tracking.loc        = request.callerLoc
            tracking.hint       = request.hint
            tracking.stackCount = .captureAllocStack ? __captureStack(3, Swag.makeSlice(ref tracking.stack[0], tracking.stack.count)) : 0
            tracking.allocId    = Swag.atomicAdd(ref .nextId, 1_u32) + 1_u32
            #[Swag.Safety(.Assert, true)]
            {
                if tracking.allocId == .breakOnAllocId
                {
                    Swag.assert(false)
                }
            }
        }
    }

    mtd allocateHeaderBlock(request: *AllocatorRequest, classIndex: u32)
    {
        let alignment    = Swag.max(request.alignment, AllocatorPagePathAlignment)
        let trackingSize = .diagnosticMode() ? cast(u64, #sizeof(AllocatorTracking)) : 0_u64

        // An electric header takes a page of its own in front of the payload pages, so that it stays
        // readable once they are gone.
        let prefixAlign = (AllocatorHasDiagnostics and .electricMode) ? Swag.max(alignment, cast(u32, AllocatorCommitGranularity)) : alignment
        let prefix      = memAlign(trackingSize + #sizeof(AllocatorHeader), prefixAlign)
        let blockSize   = classIndex == AllocatorInvalidClass ? request.size : classSize(classIndex)
        let payloadSize = (AllocatorHasDiagnostics and .electricMode) ? request.size : blockSize
        let overhead    = prefix + cast(u64, alignment) + ((AllocatorHasDiagnostics and .electricMode) ? 0_u64 : AllocatorFooterSize)
        if payloadSize > Swag.U64.Max - overhead
        {
            request.address = null
            return
        }

        let needed = memAlign(overhead + payloadSize, cast(u32, AllocatorCommitGranularity))
        if needed == 0
        {
            request.address = null
            return
        }

        let region = .acquireRegion(needed)
        if region.address == 0
        {
            request.address = null
            return
        }

        // An electric payload ends at the guard page: rounding its address down keeps the alignment
        // without entering the guard.
        let base     = region.address
        let userAddr = (AllocatorHasDiagnostics and .electricMode) ?
                       (base + needed - request.size) & ~(cast(u64, alignment) - 1_u64) :
                       memAlign(base + prefix, alignment)

        let header = (AllocatorHasDiagnostics and .electricMode) ? cast(*AllocatorHeader, (base + trackingSize)) : adjacentHeaderOf(userAddr)
        header.allocAddr  = cast([*] void, base)
        header.allocSize  = region.reserved
        header.commitSize = region.committed
        header.userAddr   = userAddr
        header.userSize   = request.size
        header.blockSize  = blockSize
        header.alignment  = alignment
        header.prev       = null
        header.next       = null

        #static if AllocatorHasDiagnostics
        {
            header.tracking   = .diagnosticMode() ? cast(*AllocatorTracking, base) : null
            header.isTracked  = .trackAllocations
            header.isElectric = .electricMode
        }

        #static if AllocatorHasSafety or AllocatorHasDiagnostics
        {
            header.magic = MagicAlloc
            .setFooterMagic(header, MagicAlloc)
        }

        // The slack between an electric payload and its guard page holds a pattern the free checks.
        if AllocatorHasDiagnostics and .electricMode
        {
            let slackStart = userAddr + request.size
            Swag.memset(cast(*void, slackStart), SlackByte, base + needed - slackStart)
            .hasElectricBlocks = true
        }

        if AllocatorHasDiagnostics and .fillAlloc
        {
            Swag.memset(cast(*void, userAddr), AllocByte, request.size)
        }

        .recordTracking(header, request)

        // Outside the diagnostic modes the whole committed block past the header is usable, so
        // a later reallocation that still fits only moves the footer.
        if not .diagnosticMode()
        {
            header.blockSize = base + region.committed - AllocatorFooterSize - userAddr
        }

        atomicAddU64(ref .headerBytes, header.blockSize)
        .linkAllocated(header)

        request.address = cast(*void, userAddr)
    }

    // Commits enough of the block's reservation for 'size' bytes of payload, when it has room.
    //
    // On failure the block is left as it was and the caller moves the data.
    mtd growHeaderBlock(header: *AllocatorHeader, size: u64)
    {
        let base     = cast(u64, header.allocAddr)
        let userAddr = cast(u64, .userAddress(header))
        let room     = base + header.allocSize - userAddr
        if size > room
        {
            return
        }

        #static if AllocatorFooterSize != 0
        {
            if room - size < AllocatorFooterSize
            {
                return
            }
        }

        let commitEnd = memAlign(userAddr + size + AllocatorFooterSize - base, cast(u32, AllocatorCommitGranularity))
        if commitEnd <= header.commitSize
        {
            return
        }

        if not allocatorOsCommit(base + header.commitSize, commitEnd - header.commitSize)
        {
            return
        }

        let blockSize = base + commitEnd - AllocatorFooterSize - userAddr
        atomicAddU64(ref .headerBytes, blockSize - header.blockSize)
        header.commitSize = commitEnd
        header.blockSize  = blockSize
    }

    mtd freeHeaderBlock(address: u64, callerLoc: SourceCodeLocation)
    {
        let header = .headerOf(address)

        // Compiled diagnostic modes diagnose a misuse; ordinary checks need allocator safety.
        if .diagnosticMode() or AllocatorHasSafety
        {
            .checkAllocated(header, callerLoc)
        }

        if AllocatorHasDiagnostics and header.isElectric
        {
            .checkSlack(header, callerLoc)
        }

        #static if AllocatorHasSafety
        {
            __valueBorrowWrite(cast(*void, address), header.userSize, ref callerLoc)
        }

        .unlinkAllocated(header)

        atomicSubU64(ref .headerBytes, header.blockSize)

        if AllocatorHasDiagnostics and .fillFree
        {
            Swag.memset(cast(*void, address), FreeByte, header.userSize)
        }

        #static if AllocatorHasSafety or AllocatorHasDiagnostics
        {
            header.magic = MagicFree
            .setFooterMagic(header, MagicFree)
        }

        #static if AllocatorHasDiagnostics
        {
            if header.tracking
            {
                header.tracking.loc = callerLoc
            }
        }

        // An electric block is never reused, whatever the mode at the time of its free.
        if AllocatorHasDiagnostics and header.isElectric
        {
            .retireElectricPayload(header)
            .quarantine(header)
        }
        else if .diagnosticMode()
        {
            .quarantine(header)
        }
        else
        {
            .cacheFreedBlock(header.region())
            .maybePurge()
        }
    }

    // ###################################################################################
    // Public operations
    // ###################################################################################

    // Serves the common allocation, or returns zero.
    //
    // The common allocation has a default alignment, a size a page class carries, and a block ready on the
    // calling thread's current page for that class. Returns zero whenever anything else has to happen; the
    // general path then repeats every check and handles it. Diagnostic and memory-filling modes also return
    // zero so the general path can record or initialize the block. A zero size wraps to the largest value, so one
    // comparison rejects it with the sizes no class carries. Every class but the 8-byte one is 16-byte
    // aligned, so an alignment up to 16 only moves the smallest requests one class up.
    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd allocateFast(size: u64, alignment: u32)->u64
    {
        if AllocatorHasDiagnostics and .slowPath
        {
            return 0
        }

        if size - 1_u64 >= AllocatorMaxClassSize
        {
            return 0
        }

        var classIndex = sizeClass(size)
        if alignment > 8
        {
            if alignment != AllocatorPagePathAlignment
            {
                return 0
            }

            if classIndex == 0
            {
                classIndex = 1
            }
        }
        else if alignment & (alignment - 1)
        {
            return 0
        }

        let heap = fastThreadHeap()
        if not heap
        {
            return 0
        }

        if heap.allocator != me
        {
            return 0
        }

        let page = heap.classes[classIndex].page
        if not page
        {
            return 0
        }

        return page.acquireBlock()
    }

    // Serves the common free and reports whether it did.
    //
    // A page block goes back on the page's own list when the calling thread owns the page, and on its remote
    // list otherwise. Returns false, having changed nothing, for a header-path block, a
    // null address, or a page without an owner. Under memory safety, a bogus block address or an apparent
    // double free also returns false. The general path then handles or diagnoses the rejected request.
    #[Swag.Inline]
    mtd freeFast(address: u64)->bool
    {
        let page = allocatorPageOf(address)
        if not page
        {
            return false
        }

        // Under memory safety, an address that starts no block, or a block that reads as free,
        // goes to the general path, which diagnoses it. Every free block reads as one, so a block
        // that does not cannot be a double free; one that does may still be live, and the general
        // path walks the lists to tell.
        #static if AllocatorHasSafety
        {
            if not page.isBlockAddress(address)
            {
                return false
            }

            if page.looksFree(address)
            {
                return false
            }

            let location = #curlocation
            __valueBorrowWrite(cast(*void, address), page.blockSize, ref location)
        }

        let heap  = fastThreadHeap()
        let owner = page.ownerHeap
        if owner == heap
        {
            if not heap
            {
                return false
            }

            if page.inFull
            {
                .unparkFullPage(heap, page)
            }

            page.releaseBlock(address)
            if page.used == 0 and heap.classes[page.classIndex].page != page
            {
                .retirePage(heap, page)
            }

            return true
        }

        // Another thread's page takes the block on its remote list. A page with no owner is
        // abandoned or free, and the general path tells the two apart.
        if not owner
        {
            return false
        }

        page.pushRemote(address)
        return true
    }

    // Reports whether a request needs the header path.
    //
    // A page-path block needs no header, so a request only leaves that path when it asks for more than a page
    // can carve, for an alignment beyond a cache line, or while a diagnostic mode is recording.
    #[Swag.Inline]
    mtd usesHeaderPath(request: *AllocatorRequest, classIndex: u32)->bool
    {
        if .diagnosticMode()
        {
            return true
        }

        if classIndex == AllocatorInvalidClass
        {
            return true
        }

        return request.alignment > AllocatorPageAlignmentMax
    }

    mtd allocate(request: *AllocatorRequest)
    {
        if not isAllocatorAlignment(request.alignment)
        {
            request.address = null
            return
        }

        // A zero-size reallocation with a live address never reaches this point:
        // 'reallocate' frees it before delegating.
        if request.size == 0
        {
            request.address = null
            return
        }

        var classIndex = sizeClass(request.size)

        // The 8-byte class is the only one that is not 16-byte aligned.
        if classIndex == 0 and request.alignment > 8
        {
            classIndex = 1
        }

        if request.alignment > AllocatorPagePathAlignment and
           request.alignment <= AllocatorPageAlignmentMax and
           classIndex != AllocatorInvalidClass
        {
            classIndex = alignedClass(classIndex, request.alignment)
        }

        if .usesHeaderPath(request, classIndex)
        {
            .allocateHeaderBlock(request, classIndex)
            return
        }

        let heap = .threadHeap()
        if not heap
        {
            request.address = null
            return
        }

        let block = .acquireBlock(heap, classIndex)
        if block == 0
        {
            request.address = null
            return
        }

        // Fill the whole block, not only the request: the page path keeps no user size, so a later
        // reallocation inside the same class must find the pattern everywhere it can now reach.
        if AllocatorHasDiagnostics and .fillAlloc
        {
            Swag.memset(cast(*void, block), AllocByte, classSize(classIndex))
        }

        request.address = cast(*void, block)
    }

    mtd reallocate(request: *AllocatorRequest)
    {
        if not isAllocatorAlignment(request.alignment)
        {
            request.address = null
            return
        }

        if not request.address
        {
            .allocate(request)
            return
        }

        if request.size == 0
        {
            .freeBlock(request)
            return
        }

        let oldAddress = cast(u64, request.address)
        let oldPage    = allocatorPageOf(oldAddress)

        var oldBlockSize: u64
        var oldCopySize:  u64
        if oldPage
        {
            #static if AllocatorHasSafety
            {
                .checkPageAddress(oldPage, oldAddress, request.callerLoc)
            }

            oldBlockSize = oldPage.blockSize
            oldCopySize  = oldBlockSize
        }
        else
        {
            let oldHeader = .headerOf(oldAddress)
            #static if AllocatorHasSafety
            {
                .checkAllocated(oldHeader, request.callerLoc)
            }

            oldBlockSize = oldHeader.blockSize
            oldCopySize  = oldHeader.userSize

            // Growing past the committed end of a block whose reservation still covers the request
            // commits the next pages in place instead of moving the data.
            if request.size > oldHeader.blockSize and
               request.alignment <= oldHeader.alignment and
               not .diagnosticMode() and
               not (AllocatorHasDiagnostics and oldHeader.isElectric)
            {
                .growHeaderBlock(oldHeader, request.size)
            }

            // Growing inside the block the header already covers only moves the footer.
            if request.size <= oldHeader.blockSize and
               request.alignment <= oldHeader.alignment and
               not (AllocatorHasDiagnostics and oldHeader.isElectric)
            {
                let oldSize = oldHeader.userSize
                #static if AllocatorHasSafety
                {
                    if request.size < oldSize
                    {
                        __valueBorrowWrite(cast(*void, oldAddress + request.size), oldSize - request.size, ref request.callerLoc)
                    }
                }

                .setFooterMagic(oldHeader, 0)
                oldHeader.userSize = request.size
                .setFooterMagic(oldHeader, MagicAlloc)

                if (AllocatorHasDiagnostics and .fillAlloc) and oldSize < request.size
                {
                    Swag.memset(.userAddress(oldHeader) + oldSize, AllocByte, request.size - oldSize)
                }

                return
            }
        }

        // A page block keeps its address whenever the request still fits its class, which is what
        // makes a growing buffer stop calling the operating system.
        if oldPage and
           request.size <= oldBlockSize and
           request.alignment <= AllocatorPageAlignmentMax and
           (request.alignment == 0 or (oldAddress & (cast(u64, request.alignment) - 1_u64)) == 0) and
           not .diagnosticMode()
        {
            #static if AllocatorHasSafety
            {
                if request.size < oldBlockSize
                {
                    __valueBorrowWrite(cast(*void, oldAddress + request.size), oldBlockSize - request.size, ref request.callerLoc)
                }
            }

            request.address = cast(*void, oldAddress)
            return
        }

        #static if AllocatorHasSafety
        {
            __valueBorrowWrite(cast(*void, oldAddress), oldCopySize, ref request.callerLoc)
        }

        var allocReq = deref request
        allocReq.address = null
        .allocate(ref allocReq)
        if not allocReq.address
        {
            request.address = null
            return
        }

        Swag.memcpy(allocReq.address, cast(*void, oldAddress), Swag.min(oldCopySize, request.size))

        var freeReq = deref request
        freeReq.address = cast(*void, oldAddress)
        .freeBlock(ref freeReq)

        request.address = allocReq.address
    }

    // Rejects an address that starts no block of a live page.
    //
    // It covers an interior pointer and a pointer into a page that has already gone back to its segment.
    // A freed block of a live page passes: only the free lists tell it from a live one.
    #[Swag.Inline]
    mtd checkPageAddress(page: *AllocatorPage, address: u64, callerLoc: SourceCodeLocation)
    {
        #static if (AllocatorHasSafety or AllocatorHasDiagnostics)
        {
            if page.state == AllocatorPageState.Free
            {
                Swag.panic("memory block is not allocated", callerLoc)
            }

            if not page.isBlockAddress(address)
            {
                Swag.panic("memory block address is not the start of an allocation", callerLoc)
            }
        }
    }

    mtd freeBlock(request: *AllocatorRequest)
    {
        if not request.address
        {
            return
        }

        let address = cast(u64, request.address)
        request.address = null

        let page = allocatorPageOf(address)
        if not page
        {
            .freeHeaderBlock(address, request.callerLoc)
            return
        }

        // Only the owning thread may touch the page's own free list; anyone else hands the block
        // over through the page's atomic list, which the owner drains when it runs dry. Under
        // memory safety, a block whose first word reads as a free-list link is looked up in the
        // lists the caller may walk: the owner sees both, another thread only the remote list.
        let heap  = currentAllocatorThreadHeap()
        let owned = heap != null and page.ownerHeap == heap
        #static if AllocatorHasSafety
        {
            .checkPageAddress(page, address, request.callerLoc)
            if page.looksFree(address) and ((owned and page.holdsOwnFreeBlock(address)) or page.holdsRemoteFreeBlock(address))
            {
                Swag.panic("memory block is freed twice", request.callerLoc)
            }

            __valueBorrowWrite(cast(*void, address), page.blockSize, ref request.callerLoc)
        }

        if AllocatorHasDiagnostics and .fillFree
        {
            Swag.memset(cast(*void, address), FreeByte, page.blockSize)
        }

        if owned
        {
            if page.inFull
            {
                .unparkFullPage(unwrap heap, page)
            }

            page.releaseBlock(address)
            if page.used == 0
            {
                .retirePage(unwrap heap, page)
            }
        }
        else
        {
            page.pushRemote(address)
        }
    }

    mtd assertIsAllocated(addr: maybe *void, callerLoc = #callerlocation)
    {
        #static if (AllocatorHasSafety or AllocatorHasDiagnostics)
        {
            if not addr
            {
                return
            }

            let address = cast(u64, addr)
            let page    = allocatorPageOf(address)
            if page
            {
                .checkPageAddress(page, address, callerLoc)

                // Being a block of the page is not enough: a freed block still looks like one. Walking
                // the free list is what separates the two, and only a caller that asked for the check
                // pays for it.
                if page.holdsFreeBlock(address, currentAllocatorThreadHeap())
                {
                    Swag.panic("memory block is not allocated", callerLoc)
                }

                return
            }

            .checkAllocated(.headerOf(address), callerLoc)
        }
    }

    // ###################################################################################
    // Statistics and teardown
    // ###################################################################################

    // Counts the live header-path blocks, tracked and ordinary, under their list locks.
    mtd liveHeaderCount()->u64
    {
        var count = 0_u64
        #static if AllocatorHasDiagnostics
        {
            .headerMutex.lock()
            var tracked = .firstAlloc
            while tracked
            {
                count   += 1
                tracked = tracked.next
            }

            .headerMutex.unlock()
        }

        for ref shard in .shards
        {
            shard.mutex.lock()
            var scan = shard.first
            while scan
            {
                count += 1
                scan  = scan.next
            }

            shard.mutex.unlock()
        }

        return count
    }

    // Returns the allocator's current memory usage.
    //
    // Counts are exact when no other thread modifies the allocator. Concurrent activity can make
    // different counters reflect different instants.
    mtd stats()->AllocatorStats
    {
        var result: #returntype

        .segmentMutex.lock()
        defer .segmentMutex.unlock()

        var segment: maybe *AllocatorSegment = .firstSegment
        while segment
        {
            result.countSegment += 1
            for i in segment.pageCount
            {
                let page = ref segment.pages[i]
                if page.state == AllocatorPageState.Free
                {
                    continue
                }

                // Page retirement can reset the carved extent while statistics are read.
                // Bound one live sample by one carved sample before subtracting them.
                let carved = (atomicGet(ref page.carved) - page.areaStart) / page.blockSize
                let live   = Swag.min(cast(u64, page.liveCount()), carved)
                result.countPage  += 1
                result.countAlloc += live
                result.sizeAlloc  += live * page.blockSize
                result.countFree  += carved - live
                result.sizeCached += page.capacityBytes() - live * page.blockSize
            }

            segment = segment.nextSegment
        }

        result.countAlloc += .liveHeaderCount()
        result.sizeAlloc  += atomicGet(ref .headerBytes)
        #static if AllocatorHasDiagnostics
        {
            result.countFree  += .quarantineCount
            result.sizeCached += .quarantineBytes
        }

        result.sizeCommitted   = atomicGet(ref g_AllocatorCommittedBytes)
        result.countOsCommit   = atomicGet(ref g_AllocatorOsCommitCount)
        result.countOsDecommit = atomicGet(ref g_AllocatorOsDecommitCount)
        result.countOsReserve  = atomicGet(ref g_AllocatorOsReserveCount)
        return result
    }

    // Gives idle memory back to the system.
    //
    // Empty pages of the calling heap, except its current page in each size class, and empty abandoned pages
    // are decommitted. Segments left without a page and cached large blocks are released.
    mtd trim()
    {
        let heap = currentAllocatorThreadHeap()
        if heap and heap.allocator == me
        {
            .reviveFullPages(heap)
            for i in AllocatorClassCount
            {
                let cls = ref heap.classes[i]
                for list in [cls.first, cls.full]
                {
                    var scan = list
                    while scan
                    {
                        let next = scan.nextPage
                        scan.collectRemote()
                        if scan.used == 0 and scan != cls.page
                        {
                            if cls.spare == scan
                            {
                                cls.spare = null
                            }

                            .unlinkPage(heap, scan)
                            discard Swag.atomicExchange(ref scan.inFull, 0)
                            allocatorSegmentOf(scan).releasePage(scan)
                        }

                        scan = next
                    }
                }
            }
        }

        .collectAbandoned()
        .segmentMutex.lock()

        // Emptied pages may have stayed committed as idle pages, in segments that still carry
        // live ones too.
        var segment: maybe *AllocatorSegment = .firstSegment
        while segment
        {
            segment.decommitIdlePages()
            segment = segment.nextSegment
        }

        .releaseEmptySegments()
        .segmentMutex.unlock()

        if not .diagnosticMode()
        {
            if heap and heap.allocator == me
            {
                .purgeFront(heap, Swag.U64.Max)
            }

            .mutex.lock()
            .drainBlockCache()
            .mutex.unlock()
        }
    }

    // Returns every segment without a live page. The caller holds the segment mutex.
    mtd releaseEmptySegments()
    {
        var segment: maybe *AllocatorSegment = .firstSegment
        while segment
        {
            let next = segment.nextSegment
            if segment.isEmpty()
            {
                if segment.prevSegment
                {
                    segment.prevSegment.nextSegment = next
                }
                else
                {
                    .firstSegment = next
                }

                if next
                {
                    next.prevSegment = segment.prevSegment
                }

                allocatorReleaseSegment(segment)
            }

            segment = next
        }
    }

    mtd releaseAll()
    {
        let heap = currentAllocatorThreadHeap()
        if heap and heap.allocator == me
        {
            setCurrentAllocatorThreadHeap(null)
            .retireThreadHeap(heap)
        }

        .segmentMutex.lock()

        // Any heap still registered belongs to a thread that never came back. Its pages and the
        // blocks of its front go with it.
        while .firstHeap
        {
            let other = .firstHeap
            .unlinkHeap(other)
            .purgeFront(other, Swag.U64.Max)
            .osFree(other, #sizeof(AllocatorThreadHeap), #sizeof(AllocatorThreadHeap))
        }

        var revisit = Swag.atomicExchange(ref .revisitPages, 0)
        while revisit
        {
            let page = cast(*AllocatorPage, revisit)
            revisit = page.revisitNext
            discard Swag.atomicExchange(ref page.revisitQueued, 0)
        }

        var segment: maybe *AllocatorSegment = .firstSegment
        while segment
        {
            let next = segment.nextSegment
            for i in segment.pageCount
            {
                let page = ref segment.pages[i]
                if page.state != AllocatorPageState.Free
                {
                    page.used = 0
                    segment.releasePage(page)
                }
            }

            allocatorReleaseSegment(segment)
            segment = next
        }

        .firstSegment   = null
        .abandonedCount = 0
        for ref list in .abandoned
        {
            deref list = {}
        }

        .segmentMutex.unlock()

        #static if AllocatorHasDiagnostics
        {
            while .firstQuarantine
            {
                let header = .firstQuarantine
                .firstQuarantine = header.next
                .osFree(header.region())
            }

            .lastQuarantine  = null
            .quarantineBytes = 0
            .quarantineCount = 0

            while .firstAlloc
            {
                let header = .firstAlloc
                .unlinkAllocated(header)
                .osFree(header.region())
            }
        }

        for ref shard in .shards
        {
            while shard.first
            {
                let header = shard.first
                .unlinkAllocated(header)
                .osFree(header.region())
            }
        }

        #static if AllocatorHasDiagnostics
        {
            .hasElectricBlocks = false
        }

        // Every other user has stopped by contract, so the cache needs no lock whatever the caller holds.
        .drainBlockCache()

        atomicSubU64(ref .headerBytes, atomicGet(ref .headerBytes))
    }

    mtd checkAllMemory()
    {
        #static if AllocatorHasDiagnostics
        {
            var header = .firstAlloc
            while header
            {
                .checkAllocated(header)
                header = header.next
            }

            header = .firstQuarantine
            while header
            {
                .checkFree(header)
                header = header.next
            }
        }
    }

    mtd printLeaks()
    {
        #static if AllocatorHasDiagnostics
        {
            if not .detectLeaks
            {
                return
            }

            let snapshot = .stats()
            let live     = snapshot.countAlloc
            if live == 0
            {
                return
            }

            Swag.print("\nSwag allocator: memory remains allocated\n")
            Swag.print("---------------------------------------\n")
            Swag.print(live)
            if live == 1
            {
                Swag.print(" allocation, totaling ")
            }
            else
            {
                Swag.print(" allocations, totaling ")
            }

            printDisplaySize(snapshot.sizeAlloc)
            Swag.print("\n")
            Swag.print("---------------------------------------\n")

            var scan = .firstAlloc
            var cpt  = 0
            while scan
            {
                .checkAllocated(scan)
                let tracking = unwrap scan.tracking

                Swag.print("allocation #", tracking.allocId, ": size ")
                printDisplaySize(scan.userSize)
                if tracking.hint
                {
                    Swag.print(", hint ", tracking.hint)
                }

                Swag.print("\nsource: ")
                Swag.print(tracking.loc.fileName, ":", tracking.loc.lineStart, "\n")
                if tracking.stackCount
                {
                    __logStackTrace(Swag.makeSlice(ref tracking.stack[0], tracking.stackCount), ref tracking.loc, false)
                }

                Swag.print("---------------------------------------\n")

                scan = scan.next
                cpt  += 1
                if .showMaxLeaks and cpt >= .showMaxLeaks
                {
                    Swag.print("remaining allocation details omitted\n")
                    break
                }
            }
        }
    }

    mtd release()
    {
        if not .installed()
        {
            return
        }

        .mutex.lock()
        #static if AllocatorHasDiagnostics
        {
            .printLeaks()
        }

        .releaseAll()
        .mutex.unlock()

        Swag.init(me, 1)
    }

    mtd opDrop()
    {
        if not .installed()
        {
            return
        }

        if me == defaultAllocator()
        {
            return
        }

        .mutex.lock()
        defer .mutex.unlock()

        #static if AllocatorHasDiagnostics
        {
            .printLeaks()
        }

        .releaseAll()
    }
}

impl IAllocator for Allocator
{
    // The diagnostic modes (leak tracking, electric mode, ...) mutate shared state:
    // every operation takes the mutex when one of them is active.
    #[Swag.Inline]
    mtd lockDiagnostic()->bool
    {
        Swag.assert(.installed())
        let useDiagnosticLock = .diagnosticMode()
        if useDiagnosticLock
        {
            .mutex.lock()
        }

        return useDiagnosticLock
    }

    #[Swag.Inline]
    mtd unlockDiagnostic(locked: bool)
    {
        if locked
        {
            .mutex.unlock()
        }
    }

    mtd impl alloc(request: *AllocatorRequest)
    {
        let block = .allocateFast(request.size, request.alignment)
        if block != 0
        {
            request.address = cast(*void, block)
            return
        }

        .allocateGeneral(request)
    }

    #[Swag.NoInline]
    mtd allocateGeneral(request: *AllocatorRequest)
    {
        let locked = .lockDiagnostic()
        defer .unlockDiagnostic(locked)
        request.address = null
        .allocate(request)
    }

    mtd impl realloc(request: *AllocatorRequest)
    {
        // The first buffer of a container has nothing to keep.
        if not request.address
        {
            let block = .allocateFast(request.size, request.alignment)
            if block != 0
            {
                request.address = cast(*void, block)
                return
            }
        }

        .reallocateGeneral(request)
    }

    #[Swag.NoInline]
    mtd reallocateGeneral(request: *AllocatorRequest)
    {
        let locked = .lockDiagnostic()
        defer .unlockDiagnostic(locked)
        .reallocate(request)
    }

    mtd impl free(request: *AllocatorRequest)
    {
        if not (AllocatorHasDiagnostics and .slowPath) and .freeFast(cast(u64, request.address))
        {
            request.address = null
            return
        }

        .freeGeneral(request)
    }

    #[Swag.NoInline]
    mtd freeGeneral(request: *AllocatorRequest)
    {
        let locked = .lockDiagnostic()
        defer .unlockDiagnostic(locked)
        .freeBlock(request)
    }

    mtd impl freeAll(request: *AllocatorRequest)
    {
        let locked = .lockDiagnostic()
        defer .unlockDiagnostic(locked)
        .releaseAll()
        request.address = null
    }

    mtd impl assertAllocated(request: *AllocatorRequest)
    {
        let locked = .lockDiagnostic()
        defer .unlockDiagnostic(locked)
        .assertIsAllocated(request.address, request.callerLoc)
    }

    // Gives the calling thread's heap up when the thread is idle, or when the heap is large and claimed no page
    // for the purge delay.
    //
    // A pool worker is woken for microseconds by every repaint, so the time since its last unit says nothing
    // about the memory an earlier one left on it. Live blocks stay valid: their pages become adoptable, and any
    // later purge releases the ones emptied since.
    mtd impl restThread(idle: bool)->bool
    {
        let heap = .ownThreadHeap()
        if not heap
        {
            return true
        }

        let now = __hostMonotonicTicks()
        if not idle
        {
            if heap.claimedPages < AllocatorRestPages
            {
                return false
            }

            if heap.claimedPages != heap.restPages
            {
                heap.restPages = heap.claimedPages
                heap.restSince = now
                return false
            }

            if now - heap.restSince < allocatorPurgeDelay()
            {
                return false
            }
        }

        releaseAllocatorThreadCache()
        .purgeShared(now, allocatorPurgeDelay())
        return true
    }
}

func defaultAllocator()->*Allocator => ref g_DefaultAllocator

// A job can borrow a short-lived allocator. Drop its thread cache before the caller can
// observe completion and release that allocator. The process allocator stays cached.
#[Swag.Inline]
internal func releaseWorkAllocatorThreadCache()
{
    let heap = currentAllocatorThreadHeap()
    if heap and heap.allocator != defaultAllocator()
    {
        releaseAllocatorThreadCache()
    }
}

// Gives the calling thread's pages back without waiting for the thread to exit.
func releaseAllocatorThreadCache()
{
    let heap = currentAllocatorThreadHeap()
    if not heap
    {
        return
    }

    setCurrentAllocatorThreadHeap(null)

    let alloc = cast(maybe *Allocator, heap.allocator)
    alloc?.retireThreadHeap(heap)
}

// Configures the runtime allocator and, by default, installs it in the current context.
//
// Diagnostic options need compiler tag 'Swag.AllocatorDiagnostics', fixed before module setup.
// Requesting a diagnostic mode without that tag panics. Leak detection defaults to whether
// the tag is present; a default release allocator has no diagnostic mode.
//
// 'electricMode' gives every block its own region ending at a guard page and makes a freed payload
// inaccessible, so an access past the alignment slack and any access to a freed block fault at the
// access; a write into the slack is reported at the free, and freed addresses are never reused.
// 'detectLeaks' reports the blocks still live at release; 'captureStack' records where each was
// allocated for that report, and 'trackAllocations' its source location and hint. 'fillMemory'
// fills new blocks with one pattern and freed ones with another, and reports a write into a freed
// header-path payload when the block leaves the diagnostic quarantine. Every mode but 'detectLeaks'
// and 'fillMemory' sends all allocations through the header path and its quarantine. An electric
// allocation and free pair costs a reservation, a commit, a decommit and two host queries, about
// eight microseconds against four before freed payloads were made inaccessible.
func installAllocator(electricMode: bool = false,
                      detectLeaks:      bool = #hastag("Swag.AllocatorDiagnostics"),
                      captureStack:     bool = false,
                      trackAllocations: bool = false,
                      fillMemory:       bool = false,
                      installInContext: bool = true)->*Allocator
{
    let cxt = Swag.getContext()

    let alloc = ref g_DefaultAllocator
    if not alloc.installed()
    {
        alloc.setup()
    }

    alloc.configure(electricMode, detectLeaks, captureStack, trackAllocations, fillMemory)

    if installInContext
    {
        cxt.allocator        = Swag.makeInterface(alloc, #typeof(deref alloc), IAllocator)
        cxt.defaultAllocator = cxt.allocator
    }

    return alloc
}
