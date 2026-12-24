#global private

using Swag

// Cross an arena boundary without committing the payload of a gibibyte of blocks.
// Each held segment commits only its header; both page sizes exercise the lookup index.
#test
{
    const Count = AllocatorArenaSize / AllocatorSegmentSize + 1
    var segments: [Count] maybe *AllocatorSegment
    var owner = 0_u64
    defer
    {
        for segment in segments
        {
            if segment
            {
                allocatorReleaseSegment(segment)
            }
        }
    }

    for i in Count
    {
        let shift   = i & 1 ? AllocatorSmallUnitShift : AllocatorMediumUnitShift
        let segment = unwrap allocatorAcquireSegment(ref owner, shift)
        segments[i] = segment
        let base = cast(u64, segment)
        Swag.require(allocatorPageOf(base + AllocatorSegmentHeaderBytes) == ref segment.pages[0])
        Swag.require(allocatorPageOf(base + AllocatorSegmentSize - 1) == ref segment.pages[segment.pageCount - 1])
        for unit in AllocatorUnitsPerSegment
        {
            Swag.require(allocatorPageOf(base + cast(u64, unit) * AllocatorPageSize) == ref segment.pages[unit >> shift])
        }
    }

    Swag.require(allocatorPageOf(0) == null)
    Swag.require(allocatorPageOf(cast(u64, ref owner)) == null)

    var allocator: Allocator
    allocator.setup()
    defer allocator.releaseAll()
    let itf: IAllocator = ref allocator
    for size in [24_u64, 60000]
    {
        var request: AllocatorRequest
        request.size = size
        itf.alloc(ref request)
        Swag.require(request.address != null)
        let block = cast([*] u8, request.address)
        block[0]        = 17
        block[size - 1] = 29
        Swag.require(block[0] == 17 and block[size - 1] == 29)
        itf.free(ref request)
        Swag.require(request.address == null)
    }
}
