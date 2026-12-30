#global private

using Swag

const AllocatorScratchBufSize = 4096_u64

func makeAllocator(alloc: *Allocator, electricMode: bool = false, detectLeaks: bool = false, captureStack: bool = false, trackAllocations: bool = false, fillMemory: bool = #hastag("Swag.AllocatorDiagnostics"))->IAllocator
{
    alloc.setup()
    alloc.configure(electricMode, detectLeaks, captureStack, trackAllocations, fillMemory)
    return Swag.makeInterface(alloc, #typeof(deref alloc), IAllocator)
}

func makeAllocatorScratch(scratch: *ScratchAllocator, alloc: *Allocator)->IAllocator
{
    let itf = makeAllocator(alloc, fillMemory: false)
    scratch.setCapacity(AllocatorScratchBufSize, itf)
    return Swag.makeInterface(scratch, #typeof(deref scratch), IAllocator)
}

#static if #os == Swag.TargetOs.Windows
{
    namespace AllocatorThreadTest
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

    struct AllocatorRemoteFreePayload
    {
        allocator: IAllocator
        address:   *void
        done:      *s32
    }

    // Threads exchanging blocks through a shared table, so most frees are remote. Each block
    // stores its size in its first word and a pattern derived from its address at its end and
    // middle; a block handed out twice, or overwritten by the allocator, breaks the pattern.
    const ExchangeSlots = 256_u64

    struct AllocatorExchange
    {
        allocator: IAllocator
        slots:     [ExchangeSlots] u64
        errors:    u64
    }

    struct AllocatorExchangeWorker
    {
        exchange: maybe *AllocatorExchange
        seed:     u64
    }

    #[Swag.Safety(.Overflow, false)]
    func exchangeNext(state: *u64)->u64
    {
        deref state ^= deref state << 13
        deref state ^= deref state >> 7
        deref state ^= deref state << 17
        return deref state
    }

    #[Swag.Safety(.Overflow, false)]
    func exchangeStamp(address: u64, size: u64)->u8 => cast(u8, ((address >> 4) ^ size ^ 0x5A))

    func exchangeSize(state: *u64)->u64
    {
        let r = exchangeNext(state)
        switch r % 100
        {
        case 0 until 80:  return 9 + (r >> 8) % 256
        case 80 until 97: return 256 + (r >> 8) % 20000
        }

        return 65536 + (r >> 8) % 200000
    }

    #[Swag.CallingConvention(.C)]
    func allocatorExchangeThread(param: *void)->AllocatorThreadTest.DWORD
    {
        let worker   = cast(*AllocatorExchangeWorker, param)
        let exchange = unwrap worker.exchange
        var state    = worker.seed
        for _ in 20000
        {
            let slot = exchangeNext(ref state) % ExchangeSlots
            let old  = Swag.atomicExchange(ref exchange.slots[slot], 0)
            if old
            {
                let bytes = cast([*] u8, old)
                let size  = deref cast(*const u64, old)
                if bytes[size - 1] != exchangeStamp(old, size) or (size > 16 and bytes[size / 2] != exchangeStamp(old, size))
                {
                    discard Swag.atomicAdd(ref exchange.errors, 1)
                }

                var req: AllocatorRequest
                req.address = cast(*void, old)
                req.size    = size
                if exchangeNext(ref state) % 8 == 0
                {
                    req.oldSize = size
                    req.size    = exchangeSize(ref state)
                    exchange.allocator.realloc(ref req)
                    if deref cast(*const u64, unwrap req.address) != size
                    {
                        discard Swag.atomicAdd(ref exchange.errors, 1)
                    }
                }

                exchange.allocator.free(ref req)
            }

            var req: AllocatorRequest
            req.size      = exchangeSize(ref state)
            req.alignment = exchangeNext(ref state) % 16 == 0 ? 64_u32 : 0_u32
            exchange.allocator.alloc(ref req)
            let address = cast(u64, req.address)
            if req.alignment and (address & 63) != 0
            {
                discard Swag.atomicAdd(ref exchange.errors, 1)
            }

            deref cast(*u64, address) = req.size
            let bytes = cast([*] u8, address)
            bytes[req.size - 1] = exchangeStamp(address, req.size)
            if req.size > 16
            {
                bytes[req.size / 2] = exchangeStamp(address, req.size)
            }

            let previous = Swag.atomicExchange(ref exchange.slots[slot], address)
            if previous
            {
                var free: AllocatorRequest
                free.address = cast(*void, previous)
                exchange.allocator.free(ref free)
            }
        }

        releaseAllocatorThreadCache()
        return 0
    }

    #[Swag.CallingConvention(.C)]
    func allocatorRemoteFreeThread(param: *void)->AllocatorThreadTest.DWORD
    {
        let payload = cast(*AllocatorRemoteFreePayload, param)

        var req: AllocatorRequest
        req.address = payload.address
        req.size    = 64
        payload.allocator.free(ref req)

        Swag.atomicAdd(payload.done, 1)
        return 0
    }
}

#test
{
    Swag.require(defaultAllocator().installed())

    if Swag.jit()
    {
        return
    }

    let allocator  = Swag.getContext().allocator
    let runtimeItf = cast(*const Swag.Interface, ref allocator)
    Swag.require(runtimeItf.obj == defaultAllocator())
}

#test
{
    if Swag.jit()
    {
        return
    }

    let alloc       = defaultAllocator()
    let beforeCount = alloc.stats().countAlloc
    let beforeSize  = alloc.stats().sizeAlloc

    var req: AllocatorRequest
    req.size = 80
    let allocItf = unwrap Swag.getContext().allocator
    allocItf.alloc(ref req)
    Swag.require(req.address != null)
    Swag.require(alloc.stats().countAlloc == beforeCount + 1)
    Swag.require(alloc.stats().sizeAlloc == beforeSize + 80)

    let ptr = cast([*] u8, req.address)
    for i in 80
    {
        ptr[i] = cast(u8, (i + 3))
    }

    req.oldSize = 80
    req.size    = 4096
    allocItf.realloc(ref req)
    Swag.require(req.address != null)
    Swag.require(alloc.stats().countAlloc == beforeCount + 1)
    Swag.require(alloc.stats().sizeAlloc == beforeSize + 4096)

    let grown = cast([*] u8, req.address)
    for i in 80
    {
        Swag.require(grown[i] == cast(u8, (i + 3)))
    }

    req.size = 4096
    allocItf.free(ref req)
    Swag.require(req.address == null)
    Swag.require(alloc.stats().countAlloc == beforeCount)
    Swag.require(alloc.stats().sizeAlloc == beforeSize)
}

#test
{
    if Swag.jit()
    {
        return
    }

    let alloc       = defaultAllocator()
    let beforeCount = alloc.stats().countAlloc
    let beforeSize  = alloc.stats().sizeAlloc

    var reqs: [12] AllocatorRequest
    for i in 12_u32
    {
        reqs[i].size = 31 + cast(u64, i) * 37
        if i % 3 == 0
        {
            reqs[i].alignment = 64
        }
        let allocItf = unwrap Swag.getContext().allocator
        allocItf.alloc(ref reqs[i])
        Swag.require(reqs[i].address != null)

        let ptr = cast([*] u8, unwrap reqs[i].address)
        for j in reqs[i].size
        {
            ptr[j] = cast(u8, ((i + j) & 0xFF))
        }
    }

    Swag.require(alloc.stats().countAlloc == beforeCount + 12)

    var assertReq: AllocatorRequest
    assertReq.address = reqs[5].address
    let allocItf = unwrap Swag.getContext().allocator
    allocItf.assertAllocated(ref assertReq)

    for i in 6
    {
        allocItf.free(ref reqs[i])
        Swag.require(reqs[i].address == null)
    }

    for i in 6 until 12
    {
        reqs[i].oldSize = reqs[i].size
        reqs[i].size    += 1024
        allocItf.realloc(ref reqs[i])
        Swag.require(reqs[i].address != null)

        let ptr = cast([*] u8, unwrap reqs[i].address)
        for j in reqs[i].oldSize
        {
            Swag.require(ptr[j] == cast(u8, ((cast(u64, i) + j) & 0xFF)))
        }
    }

    for i in 6 until 12
    {
        allocItf.free(ref reqs[i])
        Swag.require(reqs[i].address == null)
    }

    Swag.require(alloc.stats().countAlloc == beforeCount)
    Swag.require(alloc.stats().sizeAlloc == beforeSize)
}

#test
{
    var alloc:   Allocator
    var scratch: ScratchAllocator
    let itf = makeAllocatorScratch(ref scratch, ref alloc)

    let backing = cast(*const Swag.Interface, ref scratch.allocator)
    Swag.require(backing.obj == ref alloc)
    Swag.require(alloc.stats().countAlloc == 0)

    var req: AllocatorRequest
    req.size = 64
    itf.alloc(ref req)
    Swag.require(req.address != null)
    Swag.require(alloc.stats().countAlloc == 1)

    scratch.release()
    Swag.require(scratch.block == null)
    Swag.require(alloc.stats().countAlloc == 0)
    alloc.releaseAll()
}

#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc:   Allocator
        var scratch: ScratchAllocator
        let backing = makeAllocator(ref alloc, detectLeaks: true, captureStack: true, trackAllocations: true, fillMemory: true)
        scratch.setCapacity(AllocatorScratchBufSize, backing)
        let itf = Swag.makeInterface(ref scratch, #typeof(scratch), IAllocator)

        Swag.require(alloc.stats().countAlloc == 0)

        var inBuffer: AllocatorRequest
        inBuffer.size = AllocatorScratchBufSize - 64
        itf.alloc(ref inBuffer)
        Swag.require(inBuffer.address != null)
        Swag.require(alloc.stats().countAlloc == 1)

        var leaked: AllocatorRequest
        leaked.size = 256
        itf.alloc(ref leaked)
        Swag.require(leaked.address != null)
        Swag.require(scratch.totalLeak >= 256)
        Swag.require(alloc.stats().countAlloc == 2)

        itf.free(ref leaked)
        Swag.require(leaked.address == null)
        Swag.require(scratch.totalLeak == 0)
        Swag.require(alloc.stats().countAlloc == 1)

        scratch.release()
        Swag.require(alloc.stats().countAlloc == 0)
        alloc.releaseAll()
    }
}

#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    var req: AllocatorRequest
    req.size = 64
    itf.alloc(ref req)
    Swag.require(req.address != null)
    Swag.require(alloc.stats().countAlloc == 1)
    Swag.require(alloc.stats().sizeAlloc == 64)

    #static if #hastag("Swag.AllocatorDiagnostics")
    {
        let ptr = cast([*] u8, req.address)
        for i in 64
        {
            Swag.require(ptr[i] == Allocator.AllocByte)
        }
    }

    req.size = 64
    itf.free(ref req)
    Swag.require(req.address == null)
    Swag.require(alloc.stats().countAlloc == 0)
    Swag.require(alloc.stats().countFree == 1)
    Swag.require(alloc.stats().sizeCached >= 64)

    alloc.releaseAll()
}

#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    var req: AllocatorRequest
    req.size = 0
    itf.alloc(ref req)
    Swag.require(req.address == null)

    req.address = null
    itf.free(ref req)
    Swag.require(req.address == null)

    req.address = null
    req.size    = 0
    itf.realloc(ref req)
    Swag.require(req.address == null)

    alloc.releaseAll()
}

#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    var req1: AllocatorRequest
    req1.size = 48
    itf.alloc(ref req1)
    let first = req1.address

    req1.size = 48
    itf.free(ref req1)

    var req2: AllocatorRequest
    req2.size = 48
    itf.alloc(ref req2)
    Swag.require(req2.address == first)

    req2.size = 48
    itf.free(ref req2)
    alloc.releaseAll()
}

#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, electricMode: true)

        var req1: AllocatorRequest
        req1.size = 48
        itf.alloc(ref req1)
        let first = req1.address

        req1.size = 48
        itf.free(ref req1)

        var req2: AllocatorRequest
        req2.size = 48
        itf.alloc(ref req2)
        Swag.require(req2.address != first)

        req2.size = 48
        itf.free(ref req2)
        alloc.releaseAll()
    }
}

#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    var req: AllocatorRequest
    req.size = 33
    itf.alloc(ref req)
    let original = req.address

    let ptr = cast([*] u8, unwrap req.address)
    for i in 33
    {
        ptr[i] = cast(u8, (i + 1))
    }

    req.oldSize = 33
    req.size    = 48
    itf.realloc(ref req)
    Swag.require(req.address == original)

    let samePtr = cast([*] u8, unwrap req.address)
    for i in 33
    {
        Swag.require(samePtr[i] == cast(u8, (i + 1)))
    }
    #static if #hastag("Swag.AllocatorDiagnostics")
    {
        for i in 33 until 48
        {
            Swag.require(samePtr[i] == Allocator.AllocByte)
        }
    }

    req.size = 48
    itf.free(ref req)
    alloc.releaseAll()
}

#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    var req: AllocatorRequest
    req.size = 96
    itf.alloc(ref req)
    let original = req.address
    Swag.require(original != null)

    let ptr = cast([*] u8, original)
    for i in 96
    {
        ptr[i] = cast(u8, (255 - i))
    }

    req.oldSize = 96
    req.size    = 24
    itf.realloc(ref req)
    Swag.require(req.address == original)

    let shrunk = cast([*] u8, unwrap req.address)
    for i in 24
    {
        Swag.require(shrunk[i] == cast(u8, (255 - i)))
    }

    req.oldSize = 24
    req.size    = 0
    itf.realloc(ref req)
    Swag.require(req.address == null)

    alloc.releaseAll()
}

#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    var req: AllocatorRequest
    req.size = 24
    itf.alloc(ref req)

    let ptr = cast([*] u8, unwrap req.address)
    for i in 24
    {
        ptr[i] = cast(u8, (i * 3 + 7))
    }

    req.oldSize = 24
    req.size    = 2048
    itf.realloc(ref req)
    Swag.require(req.address != null)

    let grown = cast([*] u8, req.address)
    for i in 24
    {
        Swag.require(grown[i] == cast(u8, (i * 3 + 7)))
    }

    req.size = 2048
    itf.free(ref req)
    alloc.releaseAll()
}

#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc, fillMemory: false)

    var req: AllocatorRequest
    req.size = AllocatorMaxClassSize + 1024
    itf.alloc(ref req)
    Swag.require(req.address != null)
    Swag.require(alloc.stats().countAlloc == 1)

    itf.free(ref req)
    Swag.require(req.address == null)
    Swag.require(alloc.stats().countAlloc == 0)
    Swag.require(alloc.stats().countFree == 0)
    Swag.require(alloc.stats().sizeCached == 0)

    alloc.releaseAll()
}

#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    var req: AllocatorRequest
    req.size      = 257
    req.alignment = 128
    itf.alloc(ref req)
    Swag.require(req.address != null)
    Swag.require(cast(u64, req.address) % 128 == 0)

    req.size = 257
    itf.free(ref req)
    alloc.releaseAll()
}

#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, captureStack: true)
        Swag.require(alloc.captureAllocStack)

        var req: AllocatorRequest
        itf.freeAll(ref req)
        Swag.require(req.address == null)

        alloc.releaseAll()
    }
}

#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, captureStack: true)

        var req: AllocatorRequest
        req.size = 0
        itf.alloc(ref req)
        Swag.require(req.address == null)

        alloc.releaseAll()
    }
}

#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, captureStack: true)

        var req: AllocatorRequest
        req.size = 1
        itf.alloc(ref req)
        Swag.require(req.address != null)

        itf.free(ref req)
        Swag.require(req.address == null)

        alloc.releaseAll()
    }
}

#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, captureStack: true)

        var req: AllocatorRequest
        req.size = 112
        itf.alloc(ref req)
        Swag.require(req.address != null)

        let header   = cast(*AllocatorHeader, (cast([*] u8, req.address) - #sizeof(AllocatorHeader)))
        let tracking = unwrap header.tracking
        Swag.require(header.magic == Allocator.MagicAlloc)
        Swag.require(tracking.stackCount <= tracking.stack.count)
        #static if #os == Swag.TargetOs.Windows
        {
            if not Swag.jit()
            {
                Swag.require(tracking.stackCount > 0)
            }
        }

        itf.free(ref req)
        alloc.releaseAll()
    }
}

#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, trackAllocations: true, fillMemory: true)

        var req: AllocatorRequest
        req.size = 128
        itf.alloc(ref req)
        Swag.require(req.address != null)

        let header   = cast(*AllocatorHeader, (cast([*] u8, req.address) - #sizeof(AllocatorHeader)))
        let tracking = unwrap header.tracking
        Swag.require(tracking.stackCount == 0)
        Swag.require(alloc.firstAlloc == header)

        var assertReq: AllocatorRequest
        assertReq.address = req.address
        itf.assertAllocated(ref assertReq)

        itf.free(ref req)
        Swag.require(req.address == null)
        Swag.require(alloc.firstQuarantine == header)

        let freed = alloc.userAddress(header)
        for i in 128
        {
            Swag.require(freed[i] == Allocator.FreeByte)
        }

        alloc.releaseAll()
    }
}

#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, captureStack: true, trackAllocations: true)

        var req: AllocatorRequest
        req.size = 128
        itf.alloc(ref req)
        Swag.require(req.address != null)
        Swag.require(alloc.firstAlloc != null)

        let header   = cast(*AllocatorHeader, (cast([*] u8, req.address) - #sizeof(AllocatorHeader)))
        let tracking = unwrap header.tracking
        Swag.require(header == alloc.firstAlloc)
        Swag.require(tracking.stackCount <= tracking.stack.count)

        itf.free(ref req)
        Swag.require(req.address == null)
        Swag.require(alloc.firstQuarantine == header)

        alloc.releaseAll()
    }
}

#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, captureStack: true, fillMemory: true)

        var req: AllocatorRequest
        req.size = 128
        itf.alloc(ref req)
        Swag.require(req.address != null)

        let ptr = cast([*] u8, req.address)
        for i in 128
        {
            Swag.require(ptr[i] == Allocator.AllocByte)
        }

        let header   = cast(*AllocatorHeader, (cast([*] u8, req.address) - #sizeof(AllocatorHeader)))
        let tracking = unwrap header.tracking
        Swag.require(tracking.stackCount <= tracking.stack.count)

        itf.free(ref req)
        alloc.releaseAll()
    }
}

#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, detectLeaks: true, captureStack: true, trackAllocations: true)

        var req: AllocatorRequest
        req.size = 128
        req.hint = "debug-track-stack-no-fill"
        itf.alloc(ref req)
        Swag.require(req.address != null)
        Swag.require(alloc.firstAlloc != null)

        let header   = cast(*AllocatorHeader, (cast([*] u8, req.address) - #sizeof(AllocatorHeader)))
        let tracking = unwrap header.tracking
        Swag.require(header == alloc.firstAlloc)
        Swag.require(tracking.stackCount <= tracking.stack.count)

        var assertReq: AllocatorRequest
        assertReq.address = req.address
        itf.assertAllocated(ref assertReq)

        itf.free(ref req)
        Swag.require(req.address == null)
        alloc.releaseAll()
    }
}

#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, detectLeaks: true, captureStack: true, trackAllocations: true, fillMemory: true)

        var req: AllocatorRequest
        req.size = 128
        req.hint = "tracked-fill-regression"
        itf.alloc(ref req)
        Swag.require(req.address != null)
        Swag.require(alloc.stats().countAlloc == 1)
        Swag.require(alloc.firstAlloc != null)

        let header   = cast(*AllocatorHeader, (cast([*] u8, req.address) - #sizeof(AllocatorHeader)))
        let tracking = unwrap header.tracking
        Swag.require(header == alloc.firstAlloc)
        Swag.require(header.magic == Allocator.MagicAlloc)
        Swag.require(alloc.footer(header).magic == Allocator.MagicAlloc)
        Swag.require(tracking.stackCount <= tracking.stack.count)
        #static if #os == Swag.TargetOs.Windows
        {
            if not Swag.jit()
            {
                Swag.require(tracking.stackCount > 0)
            }
        }

        var assertReq: AllocatorRequest
        assertReq.address = req.address
        itf.assertAllocated(ref assertReq)

        itf.free(ref req)
        Swag.require(req.address == null)
        Swag.require(alloc.stats().countAlloc == 0)
        Swag.require(alloc.firstAlloc == null)
        Swag.require(alloc.firstQuarantine == header)
        Swag.require(header.magic == Allocator.MagicFree)
        Swag.require(alloc.footer(header).magic == Allocator.MagicFree)

        let freed = alloc.userAddress(header)
        for i in 128
        {
            Swag.require(freed[i] == Allocator.FreeByte)
        }

        alloc.checkAllMemory()
        alloc.releaseAll()
        Swag.require(alloc.stats().countFree == 0)
        Swag.require(alloc.stats().sizeCached == 0)
    }
}

#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, detectLeaks: true, captureStack: true, trackAllocations: true, fillMemory: true)

        var reqs: [10] AllocatorRequest
        for i in 10
        {
            reqs[i].size = 64 + cast(u64, i) * 17
            reqs[i].hint = "debug-mixed-regression"
            if i % 2 == 0
            {
                reqs[i].alignment = 32
            }
            itf.alloc(ref reqs[i])
            Swag.require(reqs[i].address != null)
        }

        Swag.require(alloc.stats().countAlloc == 10)
        alloc.checkAllMemory()

        for i in 5
        {
            itf.free(ref reqs[i])
            Swag.require(reqs[i].address == null)
        }

        Swag.require(alloc.stats().countAlloc == 5)
        Swag.require(alloc.stats().countFree == 5)
        alloc.checkAllMemory()

        var freeAll: AllocatorRequest
        itf.freeAll(ref freeAll)
        Swag.require(alloc.stats().countAlloc == 0)
        Swag.require(alloc.stats().countFree == 0)
        Swag.require(alloc.stats().sizeAlloc == 0)
        Swag.require(alloc.stats().sizeCached == 0)
    }
}

#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, trackAllocations: true)

        var reqs: [4] AllocatorRequest
        for i in 4
        {
            reqs[i].size = (i + 1) * 96
            itf.alloc(ref reqs[i])
            Swag.require(reqs[i].address != null)
        }

        Swag.require(alloc.stats().countAlloc == 4)

        var req: AllocatorRequest
        itf.freeAll(ref req)
        Swag.require(alloc.stats().countAlloc == 0)
        Swag.require(alloc.stats().countFree == 0)
        Swag.require(alloc.stats().sizeAlloc == 0)
    }
}

#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    var reqs: [32] AllocatorRequest
    for i in 32
    {
        reqs[i].size = 32 + cast(u64, (i % 8)) * 16
        itf.alloc(ref reqs[i])
        Swag.require(reqs[i].address != null)

        itf.free(ref reqs[i])
        Swag.require(reqs[i].address == null)
    }

    Swag.require(alloc.stats().countAlloc == 0)
    Swag.require(alloc.stats().countFree > 0)
    Swag.require(alloc.stats().sizeCached > 0)

    var freeAll: AllocatorRequest
    itf.freeAll(ref freeAll)
    Swag.require(alloc.stats().countFree == 0)
    Swag.require(alloc.stats().sizeCached == 0)

    var req: AllocatorRequest
    req.size = 64
    itf.alloc(ref req)
    Swag.require(req.address != null)
    itf.free(ref req)
    alloc.releaseAll()
}

#test
{
    var alloc: Allocator
    let itf = makeAllocator(ref alloc)

    var req: AllocatorRequest
    req.size = 64
    itf.alloc(ref req)
    Swag.require(req.address != null)

    itf.free(ref req)
    Swag.require(alloc.stats().countFree == 1)

    releaseAllocatorThreadCache()
    Swag.require(alloc.stats().countFree == 0)
    Swag.require(alloc.stats().sizeCached == 0)
    alloc.releaseAll()
}

#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var alloc: Allocator
        // Note: leak detection is intentionally left off here. This case verifies that
        // 'release()' frees an allocation that is still outstanding; enabling detectLeaks
        // would make release() dump a leak report to the test log for no added coverage.
        let itf = makeAllocator(ref alloc, trackAllocations: true, fillMemory: true)

        var req: AllocatorRequest
        req.size = 77
        itf.alloc(ref req)
        Swag.require(req.address != null)

        alloc.release()
        Swag.require(not alloc.installed())

        let itf2 = makeAllocator(ref alloc, fillMemory: true)
        req.size = 33
        itf2.alloc(ref req)
        Swag.require(req.address != null)

        itf2.free(ref req)
        alloc.releaseAll()
    }
}

#static if #os == Swag.TargetOs.Windows
{
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc)

        var req: AllocatorRequest
        req.size = 64
        itf.alloc(ref req)
        let first = req.address
        Swag.require(first != null)

        var done:    s32 = 0
        var payload: AllocatorRemoteFreePayload
        payload.allocator = itf
        payload.address   = first
        payload.done      = ref done

        var threadId: AllocatorThreadTest.DWORD
        let handle = AllocatorThreadTest.CreateThread(null, 0, ref allocatorRemoteFreeThread, ref payload, 0, ref threadId)
        Swag.require(handle != null)
        discard AllocatorThreadTest.WaitForSingleObject(handle, AllocatorThreadTest.INFINITE)
        AllocatorThreadTest.CloseHandle(handle)
        Swag.require(Swag.atomicCompareExchange(ref done, 0, 0) == 1)

        // A remote free parks the block on the page's atomic list; the owner picks it up the next
        // time the page runs dry, or when the caller asks for idle memory back.
        Swag.require(alloc.stats().countAlloc == 0)
        let page = unwrap allocatorPageOf(cast(u64, first))
        Swag.require(page.remoteCount() == 1)

        alloc.trim()
        Swag.require(page.remoteCount() == 0)

        var req2: AllocatorRequest
        req2.size = 64
        itf.alloc(ref req2)
        Swag.require(req2.address == first)

        itf.free(ref req2)
        alloc.releaseAll()
    }

    #static if #hastag("Swag.AllocatorDiagnostics")
    {
        #test
        {
            var alloc: Allocator
            let itf = makeAllocator(ref alloc, detectLeaks: true, captureStack: true, trackAllocations: true, fillMemory: true)

            var req: AllocatorRequest
            req.size = 72
            itf.alloc(ref req)
            let first = req.address
            Swag.require(first != null)

            var done:    s32 = 0
            var payload: AllocatorRemoteFreePayload
            payload.allocator = itf
            payload.address   = first
            payload.done      = ref done

            var threadId: AllocatorThreadTest.DWORD
            let handle = AllocatorThreadTest.CreateThread(null, 0, ref allocatorRemoteFreeThread, ref payload, 0, ref threadId)
            Swag.require(handle != null)
            discard AllocatorThreadTest.WaitForSingleObject(handle, AllocatorThreadTest.INFINITE)
            AllocatorThreadTest.CloseHandle(handle)
            Swag.require(Swag.atomicCompareExchange(ref done, 0, 0) == 1)
            Swag.require(alloc.stats().countAlloc == 0)
            Swag.require(alloc.stats().countFree == 1)

            var freeAll: AllocatorRequest
            itf.freeAll(ref freeAll)
            Swag.require(alloc.stats().countFree == 0)
        }
    }

    // A page the slow path parked as full is no longer scanned, but a block another thread frees
    // into it queues the page, and the owner's next slow path takes it back and reuses the block.
    #test
    {
        var alloc: Allocator
        let itf = makeAllocator(ref alloc, fillMemory: false)

        const Count = 4096
        var addresses: [Count] u64
        for i in Count
        {
            var req: AllocatorRequest
            req.size = 64
            itf.alloc(ref req)
            addresses[i] = cast(u64, req.address)
        }

        let first = unwrap allocatorPageOf(addresses[0])
        Swag.require(first.inFull == 1)

        var done:    s32 = 0
        var payload: AllocatorRemoteFreePayload
        payload.allocator = itf
        payload.address   = cast(*void, addresses[0])
        payload.done      = ref done

        var threadId: AllocatorThreadTest.DWORD
        let handle = AllocatorThreadTest.CreateThread(null, 0, ref allocatorRemoteFreeThread, ref payload, 0, ref threadId)
        Swag.require(handle != null)
        discard AllocatorThreadTest.WaitForSingleObject(handle, AllocatorThreadTest.INFINITE)
        AllocatorThreadTest.CloseHandle(handle)
        Swag.require(Swag.atomicCompareExchange(ref done, 0, 0) == 1)
        Swag.require(first.revisitQueued == 1)

        var reused = false
        for _ in Count
        {
            var req: AllocatorRequest
            req.size = 64
            itf.alloc(ref req)
            if cast(u64, req.address) == addresses[0]
            {
                reused = true
                break
            }
        }

        Swag.require(reused)
        Swag.require(first.inFull == 0)
        Swag.require(first.revisitQueued == 0)

        var freeAll: AllocatorRequest
        itf.freeAll(ref freeAll)
    }

    // Waves of threads trading blocks of every path (small, medium, large, aligned, reallocated)
    // and exiting with blocks still live elsewhere: remote frees into full pages, abandoned pages,
    // the large-block cache and the double-free and write-after-free checks all run together.
    #test
    {
        var alloc: Allocator
        var exchange = AllocatorExchange{allocator: makeAllocator(ref alloc, fillMemory: false)}

        for wave in 3
        {
            var workers: [4] AllocatorExchangeWorker
            var handles: [4] maybe *void
            for i in 4
            {
                workers[i].exchange = ref exchange
                workers[i].seed     = 0x9E37_79B9_u64 * (wave * 4 + i + 1)
                var threadId: AllocatorThreadTest.DWORD
                handles[i] = AllocatorThreadTest.CreateThread(null, 0, ref allocatorExchangeThread, ref workers[i], 0, ref threadId)
            }

            for i in 4
            {
                discard AllocatorThreadTest.WaitForSingleObject(unwrap handles[i], AllocatorThreadTest.INFINITE)
                AllocatorThreadTest.CloseHandle(unwrap handles[i])
            }
        }

        Swag.require(exchange.errors == 0)
        for slot in ExchangeSlots
        {
            if exchange.slots[slot]
            {
                var req: AllocatorRequest
                req.address = cast(*void, exchange.slots[slot])
                exchange.allocator.free(ref req)
            }
        }

        Swag.require(alloc.stats().countAlloc == 0)
        var freeAll: AllocatorRequest
        exchange.allocator.freeAll(ref freeAll)
    }
}
