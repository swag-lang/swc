#global namespace Swag

impl ScratchAllocator
{
    struct LeakHeader
    {
        prev:           maybe *LeakHeader
        next:           maybe *LeakHeader
        allocation:     *void
        allocationSize: u64
        userSize:       u64
    }

    // Adapt the value depending on the requested alignment
    func align(value: u64, alignment: u32)->u64
    {
        Swag.assert(not alignment or not (alignment & (alignment - 1)))
        let toAlign = alignment != 0 ? alignment : #sizeof(*void)
        let mask    = cast(u64, (toAlign - 1))
        var result  = value & ~mask
        if result < value
        {
            result += toAlign
        }

        return result
    }

    // Free a block, if possible.
    mtd freeMem(addr: *void, size: u64)
    {
        let allocItf = unwrap .allocator
        var req: AllocatorRequest
        req.address = addr
        req.size    = size
        allocItf.free(ref req)
    }

    // Allocate a block
    mtd alloc(size: u64, alignment: u32 = 0)->maybe *void
    {
        let allocItf = unwrap .allocator
        var req: AllocatorRequest
        req.size      = size
        req.alignment = alignment
        allocItf.alloc(ref req)
        return req.address
    }

    // Forgets storage after its ownership has transferred.
    //
    // The buffer and the blocks that did not fit are not freed.
    mtd forgetStorage()
    {
        .block     = null
        .firstLeak = null
        .used      = 0
        .totalLeak = 0
    }

    // Takes the backing allocator and the capacity of `from`, without any of its blocks.
    mtd inheritSettings(from: *const ScratchAllocator)
    {
        .allocator = from.allocator
        .capacity  = from.capacity
    }

    // Release the allocated block
    mtd release()
    {
        .releaseAll()

        if .block
        {
            .freeMem(.block, .capacity)
        }

        Swag.init(me, 1)
    }

    // Release all memory
    mtd releaseAll()
    {
        // Error records can retain message bytes after their originating thread exits. The
        // hook transfers the current blocks to that owner and leaves this allocator empty.
        if .releaseHook
        {
            .releaseHook(me)
        }

        #static if #safety(Swag.SafetyWhat.ValueBorrow)
        {
            if .block
            {
                let location = #curlocation
                __valueBorrowWrite(.block, .used, ref location)
            }

            var leak = cast(maybe *LeakHeader, .firstLeak)
            while leak
            {
                let location = #curlocation
                __valueBorrowWrite(leak.allocation, leak.allocationSize, ref location)
                leak = leak.next
            }
        }

        .used = 0
        while .firstLeak
        {
            let p = cast(*LeakHeader, .firstLeak)
            let n = p.next
            .freeMem(p.allocation, p.allocationSize)
            .firstLeak = n
        }

        .totalLeak = 0
    }

    // This will call 'release' prior to changing the capacity, so this must be called at an early stage.
    //
    // The buffer is allocated on first use.
    mtd setCapacity(newCapacity: u64, allocator: IAllocator)
    {
        .release()
        .allocator = allocator
        .capacity  = newCapacity
    }
}

impl IAllocator for ScratchAllocator
{
    mtd impl free(request: *AllocatorRequest)
    {
        if not request.address
        {
            return
        }

        let reqAddr = request.address
        #static if #safety(Swag.SafetyWhat.ValueBorrow)
        {
            __valueBorrowWrite(reqAddr, request.size, ref request.callerLoc)
        }

        if .block
        {
            // If this is the last allocated block in the buffer, we can free it
            // by changing the allocated used size. Check before subtracting so a
            // larger overflow allocation never forms a pointer before the buffer.
            if request.size <= .used
            {
                let ptr = (.block + .used) - request.size
                if ptr == request.address
                {
                    request.address = null
                    .used -= request.size
                    return
                }
            }

            // If the pointer is in the buffer, then we are done. We cannot free.
            if request.address >= .block and request.address < .block + .capacity
            {
                request.address = null
                return
            }
        }

        // Otherwise we assume it's a leak. We unlink it, and free it with
        // the allocator
        var leak = cast([*] LeakHeader, reqAddr)
        leak -= 1
        if not leak.prev
        {
            .firstLeak = leak.next
        }
        else
        {
            leak.prev.next = leak.next
        }

        if leak.next
        {
            leak.next.prev = leak.prev
        }

        .totalLeak -= leak.userSize
        .freeMem(leak.allocation, leak.allocationSize)
        request.address = null
    }

    // Shared allocation path: in the buffer when there is room, otherwise a tracked
    // leak allocation. A non-null incoming 'request.address' is a reallocation: the
    // old payload ('request.oldSize' bytes) is copied into the new block.
    mtd allocBlock(request: *AllocatorRequest)
    {
        if not .block and .capacity
        {
            .block = cast(maybe [*] u8, .alloc(.capacity))
        }

        // Allocate in the buffer if there is enough room
        if .block
        {
            let block        = .block
            let blockAddress = cast(u64, block)
            let userAddress  = ScratchAllocator.align(blockAddress + .used, request.alignment)
            let usedAlign    = userAddress - blockAddress
            if usedAlign <= .capacity and request.size <= .capacity - usedAlign
            {
                request.address = cast(*void, userAddress)
                .used           = usedAlign + request.size
                .maxUsed        = Swag.max(.maxUsed, .used)
                return
            }
        }

        // Otherwise track the allocation in the leak list. The header and payload share an
        // address aligned for the request, the default pointer alignment, and LeakHeader.
        let headerAlignment  = cast(u32, #alignof(LeakHeader))
        let requestAlignment = request.alignment != 0 ? request.alignment : cast(u32, #sizeof(*void))
        let alignment        = Swag.max(requestAlignment, headerAlignment)
        let overhead         = #sizeof(LeakHeader) + alignment - 1
        if request.size > Swag.U64.Max - cast(u64, overhead)
        {
            request.address = null
            return
        }

        let totalSize  = request.size + cast(u64, overhead)
        let allocation = cast(maybe [*] u8, .alloc(totalSize, alignment))
        if not allocation
        {
            request.address = null
            return
        }

        let headerEnd       = cast(u64, allocation) + #sizeof(LeakHeader)
        let alignedUserAddr = ScratchAllocator.align(headerEnd, alignment)
        let leakAddress     = alignedUserAddr - #sizeof(LeakHeader)
        let ptr             = cast([*] LeakHeader, leakAddress)
        let leak            = cast(maybe [*] LeakHeader, .firstLeak)
        if leak
        {
            leak.prev = ptr
        }

        ptr.prev           = null
        ptr.next           = .firstLeak
        ptr.allocation     = allocation
        ptr.allocationSize = totalSize
        ptr.userSize       = request.size
        .firstLeak         = ptr
        request.address    = ptr + 1     // user block is after the header
        .totalLeak         += request.size
        .maxLeak           = Swag.max(.maxLeak, .totalLeak)
    }

    mtd impl alloc(request: *AllocatorRequest)
    {
        if request.alignment != 0 and (request.alignment & (request.alignment - 1)) != 0
        {
            request.address = null
            return
        }

        if request.size == 0
        {
            request.address = null
            return
        }

        request.address = null
        .allocBlock(request)
    }

    mtd impl realloc(request: *AllocatorRequest)
    {
        if request.alignment != 0 and (request.alignment & (request.alignment - 1)) != 0
        {
            request.address = null
            return
        }

        if request.size == 0
        {
            var freeRequest = deref request
            freeRequest.size = request.oldSize
            .free(ref freeRequest)
            request.address = null
            return
        }

        let oldAddress = request.address
        let oldSize    = request.oldSize
        #static if #safety(Swag.SafetyWhat.ValueBorrow)
        {
            if oldAddress
            {
                __valueBorrowWrite(oldAddress, oldSize, ref request.callerLoc)
            }
        }

        request.address = null
        .allocBlock(request)

        let newAddress = request.address
        if not newAddress
        {
            request.address = oldAddress
            return
        }

        // A null old address is a plain allocation, and 'oldSize' then describes a
        // block that no longer exists: 'Array.opPostCopy' clears the buffer of a copy
        // before reallocating it, precisely so the old contents are not carried over.
        if oldAddress
        {
            Swag.memcpy(newAddress, oldAddress, Swag.min(oldSize, request.size))

            var freeRequest: AllocatorRequest
            freeRequest.address = oldAddress
            freeRequest.size    = oldSize
            .free(ref freeRequest)
        }

        request.address = newAddress
    }

    mtd impl freeAll(request: *AllocatorRequest)
    {
        .releaseAll()
        request.address = null
    }

    mtd impl assertAllocated(request: *AllocatorRequest)
    {
        // Not supported: the scratch allocator does not track individual blocks.
    }
}
