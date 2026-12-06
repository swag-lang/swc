#global private

using Swag

// Best-fit cache lookup must keep finding the right block after arbitrary removals,
// reject blocks over twice the request, and work again after trimming the cache.
#test
{
    var allocator: Allocator
    allocator.setup()
    defer allocator.releaseAll()
    let itf: IAllocator = ref allocator
    const Sizes = [100_000_u64, 200_000, 350_000, 700_000]
    var requests:  [Sizes.count] AllocatorRequest
    var addresses: [Sizes.count] u64

    for 2
    {
        for i in Sizes.count
        {
            requests[i].size = Sizes[i]
            itf.alloc(ref requests[i])
            Swag.require(requests[i].address != null)
            addresses[i] = cast(u64, requests[i].address)
        }
        for ref request in requests
        {
            itf.free(request)
        }

        // A wrapped undersized block must not fit, even when the reuse limit saturates.
        for size in [1_u64 << 63, Swag.U64.Max - 1, Swag.U64.Max]
        {
            var reserved, committed: u64
            let block = allocator.popCachedBlock(size, ref reserved, ref committed)
            Swag.require(block == null)
        }

        for i in [1_u64, 3, 0, 2]
        {
            requests[i].size = i == 3 ? 600_000 : Sizes[i]
            itf.alloc(ref requests[i])
            Swag.require(cast(u64, requests[i].address) == addresses[i])
            cast([*] u8, unwrap requests[i].address)[requests[i].size - 1] = 29
        }
        for ref request in requests
        {
            itf.free(request)
        }
        allocator.trim()
    }

    var request: AllocatorRequest
    request.size = 2_000_000
    itf.alloc(ref request)
    Swag.require(request.address != null)
    let largeAddress = cast(u64, request.address)
    itf.free(ref request)

    request.size = 100_000
    itf.alloc(ref request)
    Swag.require(request.address != null and cast(u64, request.address) != largeAddress)
    itf.free(ref request)

    // Reservations are 256 KiB and 128 KiB: a block exactly at the reuse limit fits.
    allocator.trim()
    request.size = 200_000
    itf.alloc(ref request)
    Swag.require(request.address != null)
    let limitAddress = cast(u64, request.address)
    itf.free(ref request)

    request.size = 100_000
    itf.alloc(ref request)
    Swag.require(request.address != null and cast(u64, request.address) == limitAddress)
    itf.free(ref request)
    Swag.require(allocator.stats().countAlloc == 0)
    Swag.require(allocator.stats().sizeAlloc == 0)
}
