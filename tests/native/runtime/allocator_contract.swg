#global private

using Swag

func contractAllocator(allocator: *Allocator, electric = false)->IAllocator
{
    allocator.setup()
    allocator.configure(electric, false, false, false, false)
    return Swag.makeInterface(allocator, #typeof(deref allocator), IAllocator)
}

// An eight-byte page slot can need a new address when its alignment is strengthened.
#test
{
    var allocator: Allocator
    let itf = contractAllocator(ref allocator)
    var blocks:    [2] AllocatorRequest
    for ref block in blocks
    {
        block.size      = 8
        block.alignment = 8
        itf.alloc(block)
        Swag.require(block.address != null)
    }
    defer for ref block in blocks
    {
        itf.free(block)
    }

    let index   = (cast(u64, blocks[0].address) & 15) != 0 ? 0 : 1
    let request = ref blocks[index]
    Swag.require((cast(u64, request.address) & 15) == 8)
    let bytes = cast([*] u8, unwrap request.address)
    for i in 8
    {
        bytes[i] = cast(u8, (i + 17))
    }
    request.oldSize   = 8
    request.alignment = 16
    itf.realloc(request)
    Swag.require(request.address != null)
    Swag.require((cast(u64, request.address) & 15) == 0)
    for i in 8
    {
        Swag.require(cast([*] u8, request.address)[i] == cast(u8, (i + 17)))
    }
    let aligned = request.address
    for alignment in [16_u32, 8_u32, 0_u32]
    {
        request.alignment = alignment
        itf.realloc(request)
        Swag.require(request.address == aligned)
    }
}

// Class slack is not readable storage when an electric allocation abuts its guard.
#static if #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        var allocator: Allocator
        let itf = contractAllocator(ref allocator, electric: true)
        for alignment in [16_u32, 64_u32]
        {
            var request: AllocatorRequest
            request.size      = 129
            request.alignment = alignment
            itf.alloc(ref request)
            Swag.require(request.address != null)
            defer itf.free(ref request)
            for i in 129
            {
                cast([*] u8, request.address)[i] = cast(u8, i)
            }
            request.oldSize = 129
            request.size    = 200
            itf.realloc(ref request)
            Swag.require(request.address != null)
            for i in 129
            {
                Swag.require(cast([*] u8, request.address)[i] == cast(u8, i))
            }
            request.oldSize = 200
            request.size    = 17
            itf.realloc(ref request)
            Swag.require(request.address != null)
            Swag.require((cast(u64, request.address) & (alignment - 1)) == 0)
            for i in 17
            {
                Swag.require(cast([*] u8, request.address)[i] == cast(u8, i))
            }
        }
    }
}

// Allocation arithmetic must reject impossible sizes even without overflow guards.
#test
{
    for electric in [false, true]
    {
        if electric and not #hastag("Swag.AllocatorDiagnostics")
        {
            continue
        }
        var allocator: Allocator
        let itf = contractAllocator(ref allocator, electric)
        for alignment in [0_u32, 64_u32, 0x8000_0000_u32]
        {
            for size in [Swag.U64.Max, Swag.U64.Max - 4095, Swag.U64.Max - 8191]
            {
                var request: AllocatorRequest
                request.size      = size
                request.alignment = alignment
                itf.alloc(ref request)
                defer itf.free(ref request)
                Swag.require(request.address == null)
            }
        }
        Swag.require(allocator.stats().countAlloc == 0)
    }
}

// Bulk release must return ordinary header allocations as well as tracked ones.
#test
{
    for tracked in [false, true]
    {
        if tracked and not #hastag("Swag.AllocatorDiagnostics")
        {
            continue
        }
        var allocator: Allocator
        let itf = contractAllocator(ref allocator)
        allocator.configure(false, false, false, tracked, false)
        let before = allocator.stats().sizeCommitted
        for size in [131072_u64, 1048576_u64]
        {
            var request: AllocatorRequest
            request.size = size
            itf.alloc(ref request)
            Swag.require(request.address != null)
            request.alignment = 64
            itf.alloc(ref request)
            Swag.require(request.address != null)
        }
        Swag.require(allocator.stats().sizeCommitted > before)
        var request: AllocatorRequest
        itf.freeAll(ref request)
        Swag.require(allocator.stats().countAlloc == 0)
        Swag.require(allocator.stats().sizeCommitted == before)
        itf.freeAll(ref request)
        Swag.require(allocator.stats().sizeCommitted == before)
        // Beyond a cache line, a small request still takes the header path.
        request.size      = 8
        request.alignment = 128
        itf.alloc(ref request)
        Swag.require(request.address != null)
        itf.freeAll(ref request)
        Swag.require(allocator.stats().sizeCommitted == before)

        // Switching the active thread heap may retire another allocator's pages. Check page
        // ownership separately from the process-wide commitment delta of the headers above.
        request.alignment = 0
        itf.alloc(ref request)
        Swag.require(request.address != null)
        itf.freeAll(ref request)
        Swag.require(allocator.stats().countPage == 0)
        Swag.require(allocator.stats().countAlloc == 0)
    }
}

// A rejected realloc leaves the old allocation live even though the output address is null.
#test
{
    var allocator: Allocator
    let itf = contractAllocator(ref allocator)
    var request:   AllocatorRequest
    request.size = 129
    itf.alloc(ref request)
    let original = request
    Swag.require(original.address != null)
    cast([*] u8, original.address)[0] = 73
    let before = allocator.stats().sizeCommitted
    for size in [Swag.U64.Max, 200_u64]
    {
        request           = original
        request.oldSize   = original.size
        request.size      = size
        request.alignment = size == 200 ? 3_u32 : 16_u32
        itf.realloc(ref request)
        Swag.require(request.address == null)
        Swag.require(allocator.stats().countAlloc == 1)
        Swag.require(allocator.stats().sizeCommitted == before)
        Swag.require(cast([*] u8, original.address)[0] == 73)
    }
    request = original
    itf.free(ref request)
}
