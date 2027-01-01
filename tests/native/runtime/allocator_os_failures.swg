#global private

using Swag

// The host refusing a reservation or a commit must fail the request cleanly: no half-built page,
// segment, or heap record, masks and lists consistent, and the same request served once the host
// cooperates again. The seam in allocator.testing.swg refuses the calling thread's calls on demand.

struct FailureIsolationResult
{
    arenasFull: bool
    refused:    bool
}

#[Swag.CallingConvention(.C)]
func failureIsolationWorker(param: maybe *void)->u32
{
    let result = cast(*FailureIsolationResult, unwrap param)
    result.arenasFull = allocatorArenasForcedFull()
    result.refused    = allocatorInjectOsFailure(ref g_AllocatorOsFailures.reserve)
    return 0
}

// An armed seam affects only its owner, including the forced-full arena condition.
#test
{
    if Swag.jit()
    {
        return
    }

    defer allocatorClearOsFailures()
    allocatorFillArenas()
    allocatorFailOsReserve()
    var result: FailureIsolationResult
    Swag.testRunThread(ref failureIsolationWorker, ref result)
    Swag.require(not result.arenasFull and not result.refused)
    Swag.require(g_AllocatorOsFailures.reserve.failures == 0)
    Swag.require(allocatorArenasForcedFull())
    Swag.require(allocatorInjectOsFailure(ref g_AllocatorOsFailures.reserve))
}

func failureAllocator(allocator: *Allocator, electric = false)->IAllocator
{
    allocator.setup()
    allocator.configure(electric, false, false, false, false)
    return Swag.makeInterface(allocator, #typeof(deref allocator), IAllocator)
}

func allocOne(itf: IAllocator, size: u64)->maybe *void
{
    var request: AllocatorRequest
    request.size = size
    itf.alloc(ref request)
    return request.address
}

func freeOne(itf: IAllocator, address: maybe *void)
{
    var request: AllocatorRequest
    request.address = address
    itf.free(ref request)
}

// A page bit marks exactly the pages carrying blocks, an idle bit only a free page, and no bit lies
// outside the pages the segment can hand out.
func checkSegments(allocator: *Allocator)
{
    var segment = allocator.firstSegment
    while segment
    {
        let pageMask = atomicGet(ref segment.pageMask)
        let idleMask = atomicGet(ref segment.idleMask)
        Swag.assert((pageMask & idleMask) == 0)
        Swag.assert((pageMask & ~segment.usableMask) == 0)
        Swag.assert((idleMask & ~segment.usableMask) == 0)
        for i in segment.pageCount
        {
            let carrying = (pageMask & (1_u64 << i)) != 0
            Swag.assert(carrying == (segment.pages[i].state != AllocatorPageState.Free))
        }

        segment = segment.nextSegment
    }
}

// Serves and frees one block, then checks that the allocator is whole and gives everything back.
func checkRecovers(allocator: *Allocator, itf: IAllocator)
{
    let again = allocOne(itf, 64)
    Swag.assert(again != null)
    let allocated = allocator.stats()
    Swag.assert(allocated.countAlloc == 1)
    checkSegments(allocator)
    freeOne(itf, again)
    let freed = allocator.stats()
    Swag.assert(freed.countAlloc == 0)
    Swag.assert(allocator.abandonedCount == 0)

    allocator.releaseAll()
    let after = allocator.stats()
    Swag.assert(after.countSegment == 0 and after.countPage == 0 and after.countAlloc == 0)
}

// The first page allocation of a fresh allocator reserves and commits a heap record, commits a
// segment header, and commits a page; a pooled segment skips the header. Refusing every commit from
// the n-th one on fails the request whichever step it stops at, and the allocator stays whole.
#test
{
    for after in 0 until 4
    {
        var allocator: Allocator
        let itf = failureAllocator(ref allocator)
        allocatorFailOsCommit(after, sticky: true)
        let address = allocOne(itf, 64)
        let refused = g_AllocatorOsFailures.commit.failures
        allocatorClearOsFailures()

        checkSegments(ref allocator)
        if refused != 0
        {
            Swag.require(address == null)
            Swag.require(allocator.stats().countAlloc == 0)
            Swag.require(allocator.stats().countPage == 0)
        }
        else
        {
            Swag.require(address != null)
            freeOne(itf, address)
        }

        checkRecovers(ref allocator, itf)
    }
}

// Refusing exactly one commit lets the allocator fall back where it can: a refused page commit
// in a segment with free pages is answered from another segment, while a refused heap record or
// segment header fails the request. Either way nothing half-built remains.
#test
{
    for after in 0 until 4
    {
        var allocator: Allocator
        let itf = failureAllocator(ref allocator)
        allocatorFailOsCommit(after)
        let address = allocOne(itf, 64)
        allocatorClearOsFailures()

        checkSegments(ref allocator)
        if address
        {
            Swag.require(allocator.stats().countAlloc == 1)
            freeOne(itf, address)
        }
        else
        {
            Swag.require(allocator.stats().countAlloc == 0)
        }

        checkRecovers(ref allocator, itf)
    }
}

// A refused heap record reservation leaves the thread without a heap and the request unserved;
// the next request installs the heap.
#test
{
    var allocator: Allocator
    let itf = failureAllocator(ref allocator)
    allocatorFailOsReserve()
    Swag.require(allocOne(itf, 64) == null)
    Swag.require(g_AllocatorOsFailures.reserve.failures == 1)
    allocatorClearOsFailures()
    Swag.require(allocator.firstHeap == null)
    Swag.require(allocator.stats().countAlloc == 0)
    checkRecovers(ref allocator, itf)
}

// When the current page is exhausted, a refused page commit releases the page bit it had claimed
// and the request is served from another segment, or fails when every commit is refused.
#test
{
    var allocator: Allocator
    let itf   = failureAllocator(ref allocator)
    let first = unwrap allocOne(itf, 64)
    let page  = unwrap allocatorPageOf(cast(u64, first))
    let fill  = cast(u64, page.capacityBytes() / page.blockSize) - 1
    var held:      [1024] maybe *void
    Swag.require(fill <= held.count)
    for i in fill
    {
        held[i] = allocOne(itf, 64)
    }
    Swag.require(allocator.stats().countPage == 1)
    let segment = allocatorSegmentOf(page)

    allocatorFailOsCommit(sticky: true)
    Swag.require(allocOne(itf, 64) == null)
    Swag.require(g_AllocatorOsFailures.commit.failures >= 1)
    allocatorClearOsFailures()
    Swag.require(allocator.stats().countPage == 1)
    Swag.require(Swag.countOnes(atomicGet(ref segment.pageMask)) == 1)
    checkSegments(ref allocator)

    allocatorFailOsCommit()
    let served = allocOne(itf, 64)
    allocatorClearOsFailures()
    Swag.require(served != null)
    Swag.require(allocatorSegmentOf(unwrap allocatorPageOf(cast(u64, served))) != segment)
    checkSegments(ref allocator)

    freeOne(itf, served)
    for i in fill
    {
        freeOne(itf, held[i])
    }
    freeOne(itf, first)
    checkRecovers(ref allocator, itf)
}

// With every arena reported full, a segment needs a new reservation. Refused, no segment comes and
// no arena is added; granted, one arena is added and the segment comes from it.
#test
{
    defer allocatorClearOsFailures()
    let owner = defaultAllocator()

    // Take every pooled segment of the shape first, so the acquisitions under test must create one.
    var held: [256] maybe *AllocatorSegment
    let pooled = allocatorPooledSegmentCount(AllocatorSmallUnitShift)
    Swag.require(pooled <= held.count)
    for i in pooled
    {
        held[i] = allocatorAcquireSegment(owner, AllocatorSmallUnitShift)
        Swag.require(held[i] != null)
    }
    Swag.require(allocatorPooledSegmentCount(AllocatorSmallUnitShift) == 0)

    let reserves = atomicGet(ref g_AllocatorOsReserveCount)
    allocatorFillArenas()
    allocatorFailOsReserve()
    Swag.require(allocatorAcquireSegment(owner, AllocatorSmallUnitShift) == null)
    Swag.require(g_AllocatorOsFailures.reserve.failures == 1)
    Swag.require(atomicGet(ref g_AllocatorOsReserveCount) == reserves)

    allocatorClearOsFailures()
    allocatorFillArenas()
    let fresh = allocatorAcquireSegment(owner, AllocatorSmallUnitShift)
    Swag.require(fresh != null)
    Swag.require(atomicGet(ref g_AllocatorOsReserveCount) == reserves + 1)
    allocatorClearOsFailures()

    allocatorReleaseSegment(fresh)
    for i in pooled
    {
        allocatorReleaseSegment(unwrap held[i])
    }
}

// A header-path block whose reservation or commit is refused is not allocated, commits nothing,
// and enters no list.
#test
{
    for electric in [false, true]
    {
        if electric and not #hastag("Swag.AllocatorDiagnostics")
        {
            continue
        }
        var allocator: Allocator
        let itf    = failureAllocator(ref allocator, electric)
        let before = allocator.stats()

        allocatorFailOsReserve()
        Swag.require(allocOne(itf, 200_000) == null)
        allocatorFailOsCommit()
        Swag.require(allocOne(itf, 200_000) == null)
        Swag.require(g_AllocatorOsFailures.reserve.failures == 1 and g_AllocatorOsFailures.commit.failures == 1)
        allocatorClearOsFailures()

        let after = allocator.stats()
        Swag.require(after.countAlloc == 0)
        Swag.require(after.sizeCommitted == before.sizeCommitted)
        Swag.require(after.countOsCommit == before.countOsCommit)
        Swag.require(allocator.firstAlloc == null)
        for i in AllocatorHeaderShardCount
        {
            Swag.require(allocator.shards[i].first == null)
        }
        Swag.require(allocator.cachedBlockCount == 0)

        let block = allocOne(itf, 200_000)
        Swag.require(block != null)
        freeOne(itf, block)
        allocator.releaseAll()
        Swag.require(allocator.stats().sizeCommitted == before.sizeCommitted)
    }
}

// A reallocation that cannot commit the next pages of its reservation moves the data instead.
#test
{
    var allocator: Allocator
    let itf = failureAllocator(ref allocator)

    var request: AllocatorRequest
    request.size = 66000
    itf.alloc(ref request)
    let original = unwrap request.address
    let bytes    = cast([*] u8, original)
    for i in 66000
    {
        bytes[i] = cast #wrap (u8, i)
    }

    allocatorFailOsCommit()
    request.oldSize = 66000
    request.size    = 72000
    itf.realloc(ref request)
    Swag.require(g_AllocatorOsFailures.commit.failures == 1)
    allocatorClearOsFailures()

    Swag.require(request.address != null and request.address != original)
    let moved = cast([*] u8, request.address)
    for i in 66000
    {
        Swag.require(moved[i] == cast #wrap (u8, i))
    }
    Swag.require(allocator.stats().countAlloc == 1)
    Swag.require(allocator.cachedBlockCount == 1)

    itf.free(ref request)
    allocator.releaseAll()
}

// A cached block that committed less than the request needs goes back to the cache when the
// missing pages are refused, and the request is served from a new reservation.
#test
{
    var allocator: Allocator
    let itf = failureAllocator(ref allocator)

    let first  = unwrap allocOne(itf, 66000)
    let region = allocator.headerOf(cast(u64, first)).allocAddr
    freeOne(itf, first)
    Swag.require(allocator.cachedBlockCount == 1)
    Swag.require(Swag.testAllocatorCachedBlockAt(ref allocator, 0).address == cast(u64, region))
    Swag.require(Swag.testAllocatorCachedBlockAt(ref allocator, 0).committed < Swag.testAllocatorCachedBlockAt(ref allocator, 0).reserved)

    allocatorFailOsCommit()
    let second = allocOne(itf, 72000)
    Swag.require(g_AllocatorOsFailures.commit.failures == 1)
    allocatorClearOsFailures()

    Swag.require(second != null and second != first)
    Swag.require(allocator.cachedBlockCount == 1)
    Swag.require(Swag.testAllocatorCachedBlockAt(ref allocator, 0).address == cast(u64, region))
    Swag.require(allocator.stats().countAlloc == 1)

    freeOne(itf, second)
    allocator.releaseAll()
}
