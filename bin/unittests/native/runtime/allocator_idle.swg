#global private

using Swag

// Idle memory: an emptied page stays committed under the process-wide budget and any class reuses
// it without a system call; a purge check gives it back once the delay has passed; a block freed
// into a page whose owner is idle waits for that owner. The bounds are the constants at the top of
// allocator.pages.swg and allocator.swg: the idle budget, the purge delay and the block cache.

func idleAllocator(allocator: *Allocator)->IAllocator
{
    allocator.setup()
    allocator.configure(false, false, false, false, false)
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

const HeldCount = 2100

// Fills the first two pages of the 64-byte class and one block past them, so that the third page
// is the current one and freeing everything keeps the first as the class's spare and retires the
// second. Returns the second page.
func fillFirstPages(itf: IAllocator, held: *[HeldCount] maybe *void)->*AllocatorPage
{
    // The first page of a segment holds fewer blocks than the next, so each page is filled by
    // its own capacity; the block past a full page opens the next one.
    (deref held)[0] = allocOne(itf, 64)
    var count = 1_u64
    let first = unwrap allocatorPageOf(cast(u64, (deref held)[0]))
    for first.capacityBytes() / first.blockSize
    {
        (deref held)[count] = allocOne(itf, 64)
        count         += 1
    }

    let second = unwrap allocatorPageOf(cast(u64, (deref held)[count - 1]))
    Swag.assert(second != first)
    for second.capacityBytes() / second.blockSize
    {
        Swag.assert(count < HeldCount)
        (deref held)[count] = allocOne(itf, 64)
        count         += 1
    }

    Swag.assert(allocatorPageOf(cast(u64, (deref held)[count - 1])) != second)
    return second
}

// An emptied page stays committed and idle, and the next page any class needs takes it back
// without a system call.
#test
{
    var allocator: Allocator
    let itf = idleAllocator(ref allocator)
    defer allocator.releaseAll()

    var held: [HeldCount] maybe *void
    let page    = fillFirstPages(itf, ref held)
    let segment = allocatorSegmentOf(page)
    let bit     = 1_u64 << (page.unitIndex >> segment.unitShift)
    let filled  = allocator.stats()
    Swag.require(filled.countPage == 3)

    for block in held where block
    {
        freeOne(itf, block)
    }

    // The current page and the class's spare stay; the other emptied page is idle.
    let emptied = allocator.stats()
    Swag.require(emptied.countPage == 2)
    Swag.require(emptied.countOsDecommit == filled.countOsDecommit)
    Swag.require(atomicGet(ref segment.idleMask) & bit)
    Swag.require(allocatorIdleBytes() >= page.capacityBytes())

    let other = allocOne(itf, 200)
    Swag.require(allocatorPageOf(cast(u64, other)) == page)
    Swag.require(allocator.stats().countOsCommit == emptied.countOsCommit)
    Swag.require((atomicGet(ref segment.idleMask) & bit) == 0)
    freeOne(itf, other)
}

// Once idle memory has outlived the purge delay, the next purge check decommits it. The first
// check arms the deadline and a check before it does nothing.
#test
{
    var allocator: Allocator
    let itf = idleAllocator(ref allocator)
    defer allocator.releaseAll()

    var held: [HeldCount] maybe *void
    let page    = fillFirstPages(itf, ref held)
    let segment = allocatorSegmentOf(page)
    let bit     = 1_u64 << (page.unitIndex >> segment.unitShift)
    for block in held where block
    {
        freeOne(itf, block)
    }
    Swag.require(atomicGet(ref segment.idleMask) & bit)

    allocator.purgeDeadline = 0
    allocator.maybePurge()
    Swag.require(allocator.purgeDeadline != 0)

    let decommits = allocator.stats().countOsDecommit
    allocator.maybePurge()
    Swag.require(allocator.stats().countOsDecommit == decommits)
    Swag.require(atomicGet(ref segment.idleMask) & bit)

    allocator.purgeDeadline = 1
    allocator.maybePurge()
    Swag.require(allocator.stats().countOsDecommit > decommits)
    Swag.require((atomicGet(ref segment.idleMask) & bit) == 0)
    Swag.require(allocator.purgeDeadline == 0)
}

#static if #os == Swag.TargetOs.Windows
{
    namespace Th
    {
        alias HANDLE = *void
        alias DWORD  = u32
        alias SIZE_T = u64
        #[Swag.CallingConvention(.C)]
        alias LPTHREAD_START_ROUTINE = func(*void)->DWORD

        const INFINITE = 0xFFFF_FFFF_u32

        #[Swag.Foreign("kernel32", callconv: Swag.CallConv.C)]
        {
            func CreateThread(lpThreadAttributes: maybe *void, dwStackSize: SIZE_T, lpStartAddress: LPTHREAD_START_ROUTINE, lpParameter: *void, dwCreationFlags: DWORD, lpThreadId: *DWORD)->HANDLE
            func WaitForSingleObject(hHandle: HANDLE, dwMilliseconds: DWORD)->DWORD
            func CloseHandle(handle: HANDLE)
        }
    }

    struct IdleOwner
    {
        itf:       maybe IAllocator
        blocks:    [8] maybe *void
        allocated: s32
        release:   s32
    }

    // Allocates a few blocks, then stays idle until told to retire its heap.
    #[Swag.CallingConvention(.C)]
    func idleOwnerThread(param: *void)->Th.DWORD
    {
        let owner = cast(*IdleOwner, param)
        for i in owner.blocks.count
        {
            owner.blocks[i] = allocOne(unwrap owner.itf, 64)
        }
        discard Swag.atomicExchange(ref owner.allocated, 1)
        while Swag.atomicCompareExchange(ref owner.release, 0, 0) == 0 {}

        releaseAllocatorThreadCache()
        return 0
    }

    // Blocks freed by another thread wait on their page's remote list: the statistics already count
    // them as free, but the page stays for its idle owner, whom no other thread's trim can stand in
    // for, until that owner allocates, trims, or retires.
    #test
    {
        var allocator: Allocator
        let itf = idleAllocator(ref allocator)
        defer allocator.releaseAll()

        var owner: IdleOwner
        owner.itf = itf
        var tid: Th.DWORD
        let thread = Th.CreateThread(null, 0, ref idleOwnerThread, ref owner, 0, ref tid)
        Swag.require(thread != null)
        while Swag.atomicCompareExchange(ref owner.allocated, 0, 0) == 0 {}
        Swag.require(allocator.stats().countAlloc == owner.blocks.count)

        for block in owner.blocks
        {
            freeOne(itf, block)
        }
        let page = unwrap allocatorPageOf(cast(u64, owner.blocks[0]))
        Swag.require(page.remoteCount() == owner.blocks.count)
        Swag.require(allocator.stats().countAlloc == 0)
        Swag.require(allocator.stats().countPage == 1)

        allocator.trim()
        Swag.require(allocator.stats().countPage == 1)

        discard Swag.atomicExchange(ref owner.release, 1)
        discard Th.WaitForSingleObject(thread, Th.INFINITE)
        Th.CloseHandle(thread)
        Swag.require(allocator.stats().countPage == 0)
    }
}
