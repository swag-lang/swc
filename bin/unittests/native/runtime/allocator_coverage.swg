#global private

using Swag

func makeAllocator(alloc: *Allocator, electricMode: bool = false, detectLeaks: bool = false, captureStack: bool = false, trackAllocations: bool = false, fillMemory: bool = false)->IAllocator
{
    alloc.setup()
    alloc.configure(electricMode, detectLeaks, captureStack, trackAllocations, fillMemory)
    return Swag.makeInterface(alloc, #typeof(deref alloc), IAllocator)
}

func allocOne(itf: IAllocator, size: u64, alignment: u32 = 0)->maybe *void
{
    var req: AllocatorRequest
    req.size      = size
    req.alignment = alignment
    itf.alloc(ref req)
    return req.address
}

func freeOne(itf: IAllocator, address: maybe *void)
{
    var req: AllocatorRequest
    req.address = address
    itf.free(ref req)
}

// A joined job can leave live blocks, but must return its cache before the allocator can go away.
#test
{
    var allocator: Allocator
    let backing = makeAllocator(ref allocator)
    var block:     maybe *void
    var task:      Task
    task.submit(func|backing, ref block|()
    {
        block = allocOne(backing, 32)
    })
    task.wait()

    Swag.require(block != null)
    Swag.require(allocator.firstHeap == null)
    freeOne(backing, block)
    Swag.require(allocator.stats().countAlloc == 0)
}

// ----------------------------------------------------------------------------
// Pure size-class mapping: classSize() must be strictly increasing and
// sizeClass() must invert it on the boundaries.
// ----------------------------------------------------------------------------
#test
{
    var prev = 0_u64
    for i in AllocatorClassCount
    {
        let sz = Allocator.classSize(cast(u32, i))
        Swag.require(sz > prev)
        prev = sz

        // The exact class size maps back to that class...
        Swag.require(Allocator.sizeClass(sz) == cast(u32, i))
    }

    // ...and one byte past a class spills into the next one.
    for i in AllocatorClassCount - 1
    {
        let sz = Allocator.classSize(cast(u32, i))
        Swag.require(Allocator.sizeClass(sz + 1) == cast(u32, i) + 1)
    }

    Swag.require(Allocator.sizeClass(1) == 0)
    Swag.require(Allocator.classSize(AllocatorClassCount - 1) == AllocatorMaxClassSize)

    // Anything bigger than the largest class has no class and takes the header path.
    Swag.require(Allocator.sizeClass(AllocatorMaxClassSize + 1) == AllocatorInvalidClass)

    // Every class above the first is a multiple of 16, which is what lets the page path
    // satisfy a 16-byte alignment with no extra work.
    for i in 1 until AllocatorClassCount
    {
        Swag.require(Allocator.classSize(cast(u32, i)) % 16 == 0)
    }

    // Splitting each power of two into four bounds the step at a fifth of the class it lands in,
    // which is the most of a block a request can leave unused.
    for i in 9 until AllocatorClassCount
    {
        let sz     = Allocator.classSize(cast(u32, i))
        let prevSz = Allocator.classSize(cast(u32, i) - 1)
        Swag.require(sz - prevSz <= sz / 5)
    }
}

// ----------------------------------------------------------------------------
// Small blocks are carved from segment pages. A large live set must not turn
// into one operating-system region per block.
// ----------------------------------------------------------------------------
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    const Count = 40_000
    var addresses: [Count] maybe *void
    for i in Count
    {
        addresses[i] = allocOne(itf, 32)
        Swag.require(addresses[i] != null)
    }

    let live = alloc.stats()
    Swag.require(live.countAlloc == Count)
    Swag.require(live.sizeAlloc == Count * 32)
    Swag.require(live.countPage < 64)
    Swag.require(live.countSegment <= 2)

    for i in Count
    {
        freeOne(itf, addresses[i])
    }

    Swag.require(alloc.stats().countAlloc == 0)

    alloc.releaseAll()
    let after = alloc.stats()
    Swag.require(after.countPage == 0)
    Swag.require(after.countSegment == 0)
}

// ----------------------------------------------------------------------------
// memAlign() rounds up to the requested power-of-two, defaulting to pointer
// size when the alignment is 0.
// ----------------------------------------------------------------------------
#test
{
    Swag.require(Allocator.memAlign(0, 8) == 0)
    Swag.require(Allocator.memAlign(1, 8) == 8)
    Swag.require(Allocator.memAlign(8, 8) == 8)
    Swag.require(Allocator.memAlign(9, 8) == 16)
    Swag.require(Allocator.memAlign(13, 16) == 16)
    Swag.require(Allocator.memAlign(16, 16) == 16)
    Swag.require(Allocator.memAlign(17, 16) == 32)
    Swag.require(Allocator.memAlign(100, 64) == 128)
    Swag.require(Allocator.memAlign(1, 0) == cast(u64, #sizeof(*void)))
}

// ----------------------------------------------------------------------------
// One block in every size class: the page recovered from the address must carry
// the class the request mapped to, and the block must start where the page says.
// ----------------------------------------------------------------------------
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    for i in AllocatorClassCount
    {
        let expected = Allocator.classSize(cast(u32, i))
        let address  = allocOne(itf, expected)
        Swag.require(address != null)
        Swag.require(cast(u64, address) % 16 == 0 or i == 0)

        let page = unwrap allocatorPageOf(cast(u64, address))
        Swag.require(page.classIndex == cast(u32, i))
        Swag.require(page.blockSize == expected)
        Swag.require(page.isBlockAddress(cast(u64, address)))
        Swag.require(page.state == AllocatorPageState.Owned)

        // Medium classes take a page eight units wide so that they still hold several blocks,
        // committed one unit at a time: the first block of a class commits no more than a unit.
        let expectedShift = i >= AllocatorMediumFirstClass ? AllocatorMediumUnitShift : AllocatorSmallUnitShift
        let segment       = allocatorSegmentOf(page)
        Swag.require(segment.unitShift == expectedShift)
        Swag.require((AllocatorPageSize << segment.unitShift) / page.blockSize >= 4)
        Swag.require(page.committed <= 2 * AllocatorPageSize)

        freeOne(itf, address)
    }

    alloc.releaseAll()
}

// ----------------------------------------------------------------------------
// A block bigger than any class takes the header path: no page carries it. Its
// header covers the whole rounded block, and freeing it keeps the block cached, so
// a later request of a neighbouring size reuses it without calling the system.
// ----------------------------------------------------------------------------
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    let big     = AllocatorMaxClassSize + 4096
    let address = allocOne(itf, big)
    Swag.require(address != null)
    Swag.require(allocatorPageOf(cast(u64, address)) == null)

    let header = cast(*AllocatorHeader, (cast([*] u8, address) - #sizeof(AllocatorHeader)))
    Swag.require(header.blockSize >= big)
    #static if #hastag("Swag.AllocatorSafety") or #hastag("Swag.AllocatorDiagnostics")
    {
        Swag.require(header.magic == Allocator.MagicAlloc)
    }
    Swag.require(alloc.stats().countAlloc == 1)

    freeOne(itf, address)
    let after = alloc.stats()
    Swag.require(after.countAlloc == 0)
    Swag.require(after.countPage == 0)
    Swag.require(after.sizeCached == 0)

    let reused = allocOne(itf, big - 2048)
    Swag.require(reused == address)
    Swag.require(alloc.stats().countOsCommit == after.countOsCommit)
    freeOne(itf, reused)

    // Trimming gives the cached block back to the system.
    let committed = alloc.stats().sizeCommitted
    alloc.trim()
    Swag.require(alloc.stats().sizeCommitted < committed)

    alloc.releaseAll()
}

// ----------------------------------------------------------------------------
// An interior pointer is not a block start, which is what the free path checks
// before it touches any list.
// ----------------------------------------------------------------------------
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    let address = unwrap allocOne(itf, 64)
    let page    = unwrap allocatorPageOf(cast(u64, address))
    Swag.require(page.isBlockAddress(cast(u64, address)))
    Swag.require(not page.isBlockAddress(cast(u64, address) + 1))
    Swag.require(not page.isBlockAddress(cast(u64, address) + 8))
    Swag.require(not page.isBlockAddress(cast(u64, address) + page.blockSize - 8))
    Swag.require(page.isBlockAddress(cast(u64, address) + page.blockSize))
    Swag.require(not page.isBlockAddress(page.areaStart - 8))
    Swag.require(not page.isBlockAddress(page.areaEnd))

    freeOne(itf, address)
    alloc.releaseAll()
}

// ----------------------------------------------------------------------------
// A block that came back is still a block of its page, so recognizing it as free
// takes the free lists rather than the address alone.
// ----------------------------------------------------------------------------
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    let live = unwrap allocOne(itf, 96)
    let gone = unwrap allocOne(itf, 96)
    let page = unwrap allocatorPageOf(cast(u64, live))

    Swag.require(not page.holdsFreeBlock(cast(u64, live), currentAllocatorThreadHeap()))
    Swag.require(not page.holdsFreeBlock(cast(u64, gone), currentAllocatorThreadHeap()))

    freeOne(itf, gone)
    Swag.require(page.holdsFreeBlock(cast(u64, gone), currentAllocatorThreadHeap()))
    Swag.require(not page.holdsFreeBlock(cast(u64, live), currentAllocatorThreadHeap()))
    Swag.require(page.isBlockAddress(cast(u64, gone)))

    // Handing it back out takes it off the list again.
    let again = unwrap allocOne(itf, 96)
    Swag.require(again == gone)
    Swag.require(not page.holdsFreeBlock(cast(u64, again), currentAllocatorThreadHeap()))

    freeOne(itf, live)
    freeOne(itf, again)
    alloc.releaseAll()
}

// ----------------------------------------------------------------------------
// A freed block's first word holds an obfuscated link, never the raw address of
// the next free block: a stray write cannot aim the free list at chosen memory.
//
// Reading a released block is the whole point here, so the lifecycle proof is
// turned off for this one test rather than worked around.
// ----------------------------------------------------------------------------
#[Swag.Sanity(.Lifecycle, false)]
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    let first  = unwrap allocOne(itf, 64)
    let second = unwrap allocOne(itf, 64)
    let page   = unwrap allocatorPageOf(cast(u64, first))
    Swag.require(page.key % 2 == cast(u64, #hastag("Swag.AllocatorSafety")))

    freeOne(itf, first)
    freeOne(itf, second)

    // 'second' is now the head and its stored link must decode to 'first'.
    Swag.require(page.freeList == cast(u64, second))
    let storedLink = deref cast(*const u64, second)
    Swag.require((storedLink != cast(u64, first)) == #hastag("Swag.AllocatorSafety"))
    Swag.require(page.decode(storedLink) == cast(u64, first))

    alloc.releaseAll()
}

// ----------------------------------------------------------------------------
// trim() gives idle pages and the segments left without one back, while the page
// the fast path is serving from stays so a hot loop never calls the kernel.
// ----------------------------------------------------------------------------
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    let committedBefore = alloc.stats().sizeCommitted
    const Count = 8192
    var addresses: [Count] maybe *void
    for i in Count
    {
        addresses[i] = allocOne(itf, 64)
        Swag.require(addresses[i] != null)
    }

    let live = alloc.stats()
    Swag.require(live.countPage >= 8)

    for i in Count
    {
        freeOne(itf, addresses[i])
    }

    alloc.trim()
    let trimmed = alloc.stats()
    Swag.require(trimmed.countAlloc == 0)
    Swag.require(trimmed.countPage <= 1)
    // What stays committed is the current page and the segment header, not the emptied pages.
    Swag.require(trimmed.sizeCommitted <= committedBefore + 128 * 1024)

    alloc.releaseAll()
    Swag.require(alloc.stats().countSegment == 0)
}

// ----------------------------------------------------------------------------
// The diagnostic quarantine keeps freed blocks so a later double free is
// reported, and stays inside its byte budget.
// ----------------------------------------------------------------------------
#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, trackAllocations: true)
        alloc.maxQuarantineBytes = 32 * 1024

        const Count = 64
        var addresses: [Count] maybe *void
        for i in Count
        {
            addresses[i] = allocOne(itf, 128)
            Swag.require(addresses[i] != null)
        }

        for i in Count
        {
            freeOne(itf, addresses[i])
        }

        Swag.require(alloc.quarantineBytes <= alloc.maxQuarantineBytes)
        Swag.require(alloc.firstQuarantine != null)
        alloc.checkAllMemory()
        alloc.releaseAll()
        Swag.require(alloc.firstQuarantine == null)
    }
}

// ----------------------------------------------------------------------------
// A freed block comes back for the next request of the same class, which is what
// makes an allocate/free loop stay on one page.
// ----------------------------------------------------------------------------
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    let first = allocOne(itf, 100)
    Swag.require(first != null)
    freeOne(itf, first)

    // 110 lands in the same class as 100, so the block is handed straight back.
    let second = allocOne(itf, 110)
    Swag.require(second == first)

    freeOne(itf, second)
    alloc.releaseAll()
}

// ----------------------------------------------------------------------------
// reallocate(): a null address behaves like an allocation, a request that still
// fits its class keeps its address, and a stronger alignment forces a move.
// ----------------------------------------------------------------------------
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    var req: AllocatorRequest
    req.address = null
    req.size    = 64
    itf.realloc(ref req)
    Swag.require(req.address != null)

    let p = cast([*] u8, req.address)
    for i in 64
    {
        p[i] = cast(u8, (i + 1))
    }

    // 64 and 80 share no class, but 60 and 64 do, so only the second call moves.
    let stable = req.address
    req.size = 60
    itf.realloc(ref req)
    Swag.require(req.address == stable)

    req.size      = 64
    req.alignment = 128
    itf.realloc(ref req)
    Swag.require(req.address != null)
    Swag.require(cast(u64, req.address) % 128 == 0)

    let moved = cast([*] u8, req.address)
    for i in 60
    {
        Swag.require(moved[i] == cast(u8, (i + 1)))
    }

    itf.free(ref req)
    alloc.releaseAll()
}

// ----------------------------------------------------------------------------
// A growing buffer that outgrows its class keeps its contents across the move.
// ----------------------------------------------------------------------------
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    var req: AllocatorRequest
    req.size = 24
    itf.alloc(ref req)
    Swag.require(req.address != null)

    let seed = cast([*] u8, req.address)
    for i in 24
    {
        seed[i] = cast(u8, (i * 3 + 7))
    }

    var size = 24_u64
    while size < 300_000
    {
        size     *= 3
        req.size = size
        itf.realloc(ref req)
        Swag.require(req.address != null)

        let grown = cast([*] u8, req.address)
        for i in 24
        {
            Swag.require(grown[i] == cast(u8, (i * 3 + 7)))
        }
    }

    itf.free(ref req)
    alloc.releaseAll()
}

// ----------------------------------------------------------------------------
// Allocation checks on blocks owned by another thread.
// ----------------------------------------------------------------------------
#static if #hastag("Swag.AllocatorSafety")
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc)

        let live    = unwrap allocOne(itf, 64)
        let sibling = unwrap allocOne(itf, 64)
        Swag.require(allocatorPageOf(cast(u64, live)) == allocatorPageOf(cast(u64, sibling)))
        freeOne(itf, sibling)

        // A remote check of a live block races with the owner's reuse of blocks on the same page.
        var checking: u32
        var task:     Task
        task.submit(func|itf, live, ref checking|()
        {
            Swag.atomicStore(ref checking, 1)
            defer Swag.atomicStore(ref checking, 2)

            var request: AllocatorRequest
            request.address = live
            request.size    = 64
            for 50_000
            {
                itf.assertAllocated(ref request)
            }
        })

        while Swag.atomicLoad(ref checking) == 0 {}

        while Swag.atomicLoad(ref checking) == 1
        {
            let block = unwrap allocOne(itf, 64)
            deref cast(*u64, block) = 1
            freeOne(itf, block)
        }

        task.wait()
        freeOne(itf, live)
        alloc.releaseAll()
    }
}

// ----------------------------------------------------------------------------
// AssertIsAllocated on a null address is a no-op (must not panic).
// ----------------------------------------------------------------------------
#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, trackAllocations: true)

        var req: AllocatorRequest
        req.address = null
        itf.assertAllocated(ref req)

        alloc.releaseAll()
    }
}

// ----------------------------------------------------------------------------
// freeAll() gives every page and every segment back.
// ----------------------------------------------------------------------------
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    var addresses: [16] maybe *void
    for i in 16
    {
        addresses[i] = allocOne(itf, 48)
        Swag.require(addresses[i] != null)
    }
    for i in 16
    {
        freeOne(itf, addresses[i])
    }

    let cached = alloc.stats()
    Swag.require(cached.countFree > 0)
    Swag.require(cached.sizeCached > 0)

    var freeAll: AllocatorRequest
    itf.freeAll(ref freeAll)

    let after = alloc.stats()
    Swag.require(after.countAlloc == 0)
    Swag.require(after.countFree == 0)
    Swag.require(after.sizeCached == 0)
    Swag.require(after.sizeAlloc == 0)
    Swag.require(after.countSegment == 0)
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

    struct AllocRetirePayload
    {
        allocator: IAllocator
        out:       *maybe *void
        size:      u64
        done:      *s32
    }

    const FullPageRetireCount = 15

    struct FullPageRetirePayload
    {
        allocator: IAllocator
        out:       *[FullPageRetireCount] maybe *void
    }

    // Allocates a block, then gives this thread's heap back while the block is still live, so the
    // page it came from is left abandoned rather than released.
    #[Swag.CallingConvention(.C)]
    func allocAndRetireThread(param: *void)->Th.DWORD
    {
        let p = cast(*AllocRetirePayload, param)

        var req: AllocatorRequest
        req.size = p.size
        p.allocator.alloc(ref req)
        deref p.out = req.address

        releaseAllocatorThreadCache()
        Swag.atomicAdd(p.done, 1)
        return 0
    }

    // Fills two medium pages before retiring their owner. The first page shares its first unit
    // with the segment header and holds seven 64 KiB blocks; the second holds eight.
    #[Swag.CallingConvention(.C)]
    func fillPagesAndRetireThread(param: *void)->Th.DWORD
    {
        let p = cast(*FullPageRetirePayload, param)
        for i in FullPageRetireCount
        {
            (deref p.out)[i] = allocOne(p.allocator, AllocatorMaxClassSize)
        }

        releaseAllocatorThreadCache()
        return 0
    }

    // A block whose owning heap is gone must still be freeable from another thread. The page
    // outlives every heap that ever owned it, which is what makes that safe with no reference
    // count on the heap at all.
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc)

        var blockAddr: maybe *void = null
        var done:      s32         = 0
        var payload:   AllocRetirePayload
        payload.allocator = itf
        payload.out       = ref blockAddr
        payload.size      = 64
        payload.done      = ref done

        var tid: Th.DWORD
        let h = Th.CreateThread(null, 0, ref allocAndRetireThread, ref payload, 0, ref tid)
        Swag.require(h != null)
        discard Th.WaitForSingleObject(h, Th.INFINITE)
        Th.CloseHandle(h)

        Swag.require(Swag.atomicCompareExchange(ref done, 0, 0) == 1)
        Swag.require(blockAddr != null)
        Swag.require(alloc.stats().countAlloc == 1)
        Swag.require(alloc.firstAbandoned != null)

        let page = unwrap allocatorPageOf(cast(u64, blockAddr))
        Swag.require(page.state == AllocatorPageState.Abandoned)
        Swag.require(page.ownerHeap == null)

        freeOne(itf, blockAddr)
        Swag.require(alloc.stats().countAlloc == 0)

        // The page is only known to be empty once someone collects what was freed remotely.
        alloc.trim()
        Swag.require(alloc.firstAbandoned == null)
        Swag.require(alloc.stats().countPage == 0)

        alloc.releaseAll()
    }

    // An abandoned page that still holds live blocks is adopted by the next thread that needs one
    // of its class, instead of being stranded until the allocator goes away.
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc)

        var blockAddr: maybe *void = null
        var done:      s32         = 0
        var payload:   AllocRetirePayload
        payload.allocator = itf
        payload.out       = ref blockAddr
        payload.size      = 64
        payload.done      = ref done

        var tid: Th.DWORD
        let h = Th.CreateThread(null, 0, ref allocAndRetireThread, ref payload, 0, ref tid)
        discard Th.WaitForSingleObject(h, Th.INFINITE)
        Th.CloseHandle(h)
        Swag.require(blockAddr != null)
        Swag.require(alloc.firstAbandoned != null)

        let abandoned = unwrap allocatorPageOf(cast(u64, blockAddr))
        let adopted   = unwrap allocOne(itf, 64)
        Swag.require(allocatorPageOf(cast(u64, adopted)) == abandoned)
        Swag.require(abandoned.state == AllocatorPageState.Owned)
        Swag.require(alloc.firstAbandoned == null)

        freeOne(itf, blockAddr)
        freeOne(itf, adopted)
        alloc.releaseAll()
    }

    // A completely full abandoned page is retained for its live blocks but cannot satisfy the
    // allocation that found it. Adoption continues until a page with room is available.
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc)

        var addresses: [FullPageRetireCount] maybe *void
        var payload:   FullPageRetirePayload
        payload.allocator = itf
        payload.out       = ref addresses

        var tid: Th.DWORD
        let h = Th.CreateThread(null, 0, ref fillPagesAndRetireThread, ref payload, 0, ref tid)
        Swag.require(h != null)
        discard Th.WaitForSingleObject(h, Th.INFINITE)
        Th.CloseHandle(h)

        for address in addresses
        {
            Swag.require(address != null)
        }
        Swag.require(alloc.stats().countAlloc == FullPageRetireCount)
        Swag.require(alloc.firstAbandoned != null)

        let extra = allocOne(itf, AllocatorMaxClassSize)
        Swag.require(extra != null)
        Swag.require(alloc.stats().countAlloc == FullPageRetireCount + 1)

        for address in addresses
        {
            freeOne(itf, address)
        }
        freeOne(itf, extra)
        alloc.releaseAll()
    }

    const PageThreadCount      = 4
    const PageThreadAllocCount = 512

    struct PageThreadShared
    {
        itf:   maybe IAllocator
        ready: s32
        start: s32
    }

    #[Swag.CallingConvention(.C)]
    func pageThread(param: *void)->Th.DWORD
    {
        let shared = cast(*PageThreadShared, param)
        let itf    = unwrap shared.itf
        var addresses: [PageThreadAllocCount] maybe *void

        Swag.atomicAdd(ref shared.ready, 1)
        while Swag.atomicCompareExchange(ref shared.start, 0, 0) == 0 {}

        for i in PageThreadAllocCount
        {
            addresses[i] = allocOne(itf, 32)
            Swag.assert(addresses[i] != null)
        }

        for i in PageThreadAllocCount
        {
            freeOne(itf, addresses[i])
        }

        // Deliberately omit releaseAllocatorThreadCache(): the FLS destructor
        // must retire this heap when the foreign OS thread exits.
        return 0
    }

    // Concurrent foreign threads keep independent heaps, carve from shared segments, and give
    // everything back through the FLS destructor when they exit.
    #test
    {
        var alloc:  Allocator
        var shared: PageThreadShared
        let itf = makeAllocator(ref alloc)
        shared.itf = itf

        var handles: [PageThreadCount] maybe Th.HANDLE = cast(maybe Th.HANDLE, null)
        for i in PageThreadCount
        {
            var tid: Th.DWORD
            handles[i] = Th.CreateThread(null, 0, ref pageThread, ref shared, 0, ref tid)
            Swag.require(handles[i] != null)
        }

        while Swag.atomicCompareExchange(ref shared.ready, 0, 0) != PageThreadCount {}
        discard Swag.atomicExchange(ref shared.start, 1)

        for i in PageThreadCount
        {
            discard Th.WaitForSingleObject(unwrap handles[i], Th.INFINITE)
            Th.CloseHandle(unwrap handles[i])
        }

        let after = alloc.stats()
        Swag.require(after.countAlloc == 0)
        Swag.require(after.countPage == 0)
        Swag.require(after.countSegment <= 2)
        Swag.require(alloc.firstAbandoned == null)

        alloc.releaseAll()
        Swag.require(alloc.stats().countSegment == 0)
    }

    const StressCount = 32

    struct StressShared
    {
        itf:       maybe IAllocator
        alloc:     maybe *Allocator
        slots:     [StressCount] maybe *void
        index:     s32
        freerDone: s32
    }

    #[Swag.CallingConvention(.C)]
    func stressAllocRetireThread(param: *void)->Th.DWORD
    {
        let s    = cast(*StressShared, param)
        let slot = Swag.atomicAdd(ref s.index, 1)

        s.slots[slot] = allocOne(unwrap s.itf, 64)

        releaseAllocatorThreadCache()
        return 0
    }

    #[Swag.CallingConvention(.C)]
    func stressFreerThread(param: *void)->Th.DWORD
    {
        let s = cast(*StressShared, param)
        for i in StressCount
        {
            freeOne(unwrap s.itf, s.slots[i])
        }
        Swag.atomicAdd(ref s.freerDone, 1)
        return 0
    }

    #[Swag.CallingConvention(.C)]
    func stressTrimThread(param: *void)->Th.DWORD
    {
        let s = cast(*StressShared, param)
        while Swag.atomicCompareExchange(ref s.freerDone, 0, 0) == 0
        {
            s.alloc!.trim()
        }
        return 0
    }

    // Concurrency stress: many threads allocate and then abandon their pages, one thread frees
    // every block remotely, and another sweeps the abandoned list at the same time. Both sides
    // only ever touch page metadata, which no heap owns and nothing frees while blocks are live.
    #test
    {
        if Swag.jit()
        {
            return
        }

        var alloc: Allocator
        let itf = makeAllocator(ref alloc)

        var shared: StressShared
        shared.itf   = itf
        shared.alloc = ref alloc

        var handles: [StressCount] maybe Th.HANDLE = cast(maybe Th.HANDLE, null)
        for i in StressCount
        {
            var tid: Th.DWORD
            handles[i] = Th.CreateThread(null, 0, ref stressAllocRetireThread, ref shared, 0, ref tid)
            Swag.require(handles[i] != null)
        }
        for i in StressCount
        {
            discard Th.WaitForSingleObject(unwrap handles[i], Th.INFINITE)
            Th.CloseHandle(unwrap handles[i])
        }
        Swag.require(alloc.stats().countAlloc == StressCount)

        var freerTid: Th.DWORD
        var trimTid:  Th.DWORD
        let freer = Th.CreateThread(null, 0, ref stressFreerThread, ref shared, 0, ref freerTid)
        let trim  = Th.CreateThread(null, 0, ref stressTrimThread, ref shared, 0, ref trimTid)
        Swag.require(freer != null)
        Swag.require(trim != null)

        discard Th.WaitForSingleObject(freer, Th.INFINITE)
        discard Th.WaitForSingleObject(trim, Th.INFINITE)
        Th.CloseHandle(freer)
        Th.CloseHandle(trim)

        alloc.trim()
        Swag.require(alloc.stats().countAlloc == 0)
        Swag.require(alloc.firstAbandoned == null)

        alloc.releaseAll()
    }
}

// ----------------------------------------------------------------------------
// A double free is caught wherever the block sits in the page's free list, not
// only at its head: a free block reads as one from its first word, and the free
// path then walks the list to confirm. A block handed out again no longer reads
// as free, so freeing it once more is legal.
// ----------------------------------------------------------------------------
// Frees a block through its integer address, which the static analysis does not follow: the
// double frees below are the point of the test.
func freeAddress(itf: IAllocator, address: u64)
{
    freeOne(itf, cast(*void, address))
}

#test
{
    // Without memory safety the allocator does not check, and freeing a block twice or
    // writing into a freed one is undefined.
    #static if #hastag("Swag.AllocatorSafety")
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, fillMemory: false)

        let first  = allocOne(itf, 64)
        let second = allocOne(itf, 64)
        let third  = allocOne(itf, 64)
        freeOne(itf, first)
        freeOne(itf, second)
        freeOne(itf, third)

        // The check runs before the free touches the lists.
        let firstAddress  = cast(u64, first)
        let secondAddress = cast(u64, second)
        let firstAgain    = Swag.catchPanic(func|itf, firstAddress|() { freeAddress(itf, firstAddress) })
        let secondAgain   = Swag.catchPanic(func|itf, secondAddress|() { freeAddress(itf, secondAddress) })
        Swag.require(firstAgain.raised and firstAgain.message() == "memory block is freed twice")
        Swag.require(secondAgain.raised and secondAgain.message() == "memory block is freed twice")

        // The lists are intact: the three blocks come back, and each can be freed again.
        let again0 = allocOne(itf, 64)
        let again1 = allocOne(itf, 64)
        let again2 = allocOne(itf, 64)
        Swag.require(again0 == third and again1 == second and again2 == first)
        freeOne(itf, again0)
        freeOne(itf, again1)
        freeOne(itf, again2)
        Swag.require(alloc.stats().countAlloc == 0)

        alloc.releaseAll()
    }
}

// ----------------------------------------------------------------------------
// The inline path serves every power-of-two alignment up to 16: an 8-byte request
// aligned on 16 moves one class up, and anything stricter or malformed falls to
// the general path, which answers it.
// ----------------------------------------------------------------------------
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc, fillMemory: false)

    for alignment in [0_u32, 1, 2, 4, 8, 16, 32]
    {
        for size in [1_u64, 8, 9, 24, 100]
        {
            let address = allocOne(itf, size, alignment)
            Swag.require(address != null)
            Swag.require(alignment == 0 or (cast(u64, address) & (cast(u64, alignment) - 1)) == 0)
            freeOne(itf, address)
        }
    }

    Swag.require(allocOne(itf, 8, 3) == null)
    Swag.require(allocOne(itf, 0, 16) == null)
    Swag.require(alloc.stats().countAlloc == 0)
    alloc.releaseAll()
}

// ----------------------------------------------------------------------------
// A header-path block reserves a rounded size but commits only what the request
// reaches, and a reallocation that stays inside the reservation commits the next
// pages in place instead of moving the data.
// ----------------------------------------------------------------------------
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc, fillMemory: false)

    var req: AllocatorRequest
    req.size = 66000
    itf.alloc(ref req)
    let address = req.address
    Swag.require(address != null)
    cast([*] u8, address)[65999] = 7

    let header = cast(*AllocatorHeader, (cast([*] u8, address) - #sizeof(AllocatorHeader)))
    Swag.require(header.commitSize < header.allocSize)

    let committed = alloc.stats().sizeCommitted
    req.oldSize = req.size
    req.size    = 72000
    itf.realloc(ref req)
    Swag.require(req.address == address)
    Swag.require(alloc.stats().sizeCommitted > committed)
    Swag.require(cast([*] u8, address)[65999] == 7)
    cast([*] u8, address)[71999] = 9

    itf.free(ref req)
    Swag.require(alloc.stats().countAlloc == 0)
    alloc.releaseAll()
}

// ----------------------------------------------------------------------------
// The cache of freed large blocks keeps at most its entry count, evicting the
// oldest first, and trim() gives every cached block back. A live block raises
// the byte budget above what the entries hold, and the thread's front takes the
// first blocks freed.
// ----------------------------------------------------------------------------
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc, fillMemory: false)

    let anchor = allocOne(itf, 48 * 1024 * 1024)
    Swag.require(anchor != null)

    const Count = AllocatorBlockCacheMaxCount + AllocatorBlockFrontCount + 6
    var addresses: [Count] u64
    for i in Count
    {
        addresses[i] = cast(u64, allocOne(itf, 66_000))
    }
    for i in Count
    {
        freeOne(itf, cast(*void, addresses[i]))
    }

    Swag.require(alloc.cachedBlockCount == AllocatorBlockCacheMaxCount)
    for i in alloc.cachedBlockCount
    {
        Swag.require(alloc.cachedBlocks[i].stamp > 6)
    }

    alloc.trim()
    Swag.require(alloc.cachedBlockCount == 0)
    Swag.require(alloc.cachedBlockBytes == 0)
    freeOne(itf, anchor)
    alloc.releaseAll()
}

// ----------------------------------------------------------------------------
// A write through a pointer kept past its free, at the start of the block, is
// reported when the block is handed out again.
// ----------------------------------------------------------------------------
// Writes through an integer address, which the static analysis does not follow: the write
// after free is the point of the test.
func writeAt(address: u64, value: u64)
{
    deref cast(*u64, address) = value
}

#test
{
    // Without memory safety the allocator does not check, and freeing a block twice or
    // writing into a freed one is undefined.
    #static if #hastag("Swag.AllocatorSafety")
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, fillMemory: false)

        let block = allocOne(itf, 48)
        freeOne(itf, block)
        writeAt(cast(u64, block) + 8, 0x1234)

        // The check runs before the block leaves the free list, so the written block stays
        // at its head: this allocator is not used again.
        let caught = Swag.catchPanic(func|itf|() { discard allocOne(itf, 48) })
        Swag.require(caught.raised and caught.message() == "memory block was written after being freed")
        alloc.releaseAll()

        // A block written only while it is live is handed out again without a report.
        var clean: Allocator
        let cleanItf = makeAllocator(ref clean, fillMemory: false)
        let live     = allocOne(cleanItf, 48)
        cast([*] u8, unwrap live)[47] = 1
        freeOne(cleanItf, live)
        let again = allocOne(cleanItf, 48)
        Swag.require(again == live)
        freeOne(cleanItf, again)
        clean.releaseAll()
    }
}

// ----------------------------------------------------------------------------
// Alignments up to a cache line are served from pages, by a class whose size is
// a multiple of the alignment; a stricter one still takes the header path.
// ----------------------------------------------------------------------------
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc, fillMemory: false)

    for alignment in [32_u32, 64]
    {
        for size in [1_u64, 24, 33, 100, 200, 1000, 5000, 40000]
        {
            let address = allocOne(itf, size, alignment)
            Swag.require(address != null)
            Swag.require((cast(u64, address) & (cast(u64, alignment) - 1)) == 0)
            let page = allocatorPageOf(cast(u64, address))
            Swag.require(page != null)
            Swag.require(page.blockSize >= size and page.blockSize % alignment == 0)
            freeOne(itf, address)
        }
    }

    let strict = allocOne(itf, 100, 128)
    Swag.require(strict != null and (cast(u64, strict) & 127) == 0)
    Swag.require(allocatorPageOf(cast(u64, strict)) == null)
    freeOne(itf, strict)

    Swag.require(alloc.stats().countAlloc == 0)
    alloc.releaseAll()
}

// ----------------------------------------------------------------------------
// Cached large blocks left unused for the purge delay go back to the system at a
// later free of the allocator, without any call to trim(); a block freed since
// stays cached.
// ----------------------------------------------------------------------------
#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc, fillMemory: false)

    freeOne(itf, allocOne(itf, 300_000))
    Swag.require(alloc.cachedBlockCount == 1)
    Swag.require(alloc.purgeDeadline != 0)

    // Age the cached block and the armed deadline rather than wait for them.
    alloc.cachedBlocks[0].freedAt = 0
    alloc.purgeDeadline = 1

    freeOne(itf, allocOne(itf, 2_000_000))
    Swag.require(alloc.cachedBlockCount == 1)
    Swag.require(alloc.cachedBlocks[0].reserved >= 2_000_000)
    Swag.require(alloc.purgeDeadline == 0)
    alloc.releaseAll()
}
