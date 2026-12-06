// System allocation used before the normal runtime allocator can reach its thread context.
// Each allocation owns a host-page reservation so this layer needs no process heap or C runtime.

internal struct BootstrapAllocationHeader
{
    base:         maybe *void
    reservedSize: u64
}

internal const BootstrapAllocationHeaderSize = #sizeof(BootstrapAllocationHeader)

internal func __bootstrapRoundedSize(size: u64, alignment: u32)->u64
{
    if alignment == 0 or (alignment & (alignment - 1)) != 0
    {
        return 0
    }

    let effectiveAlignment = Swag.max(alignment, cast(u32, #alignof(BootstrapAllocationHeader)))
    let alignment64        = cast(u64, effectiveAlignment)
    var overhead: u64      = BootstrapAllocationHeaderSize
    if cast(u64, effectiveAlignment) <= AllocatorHostCommitGranularity
    {
        // Host reservations start on a commit-granularity boundary, so alignments up to
        // that size need only the rounded header prefix, not worst-case padding.
        overhead = (overhead + alignment64 - 1) & ~(alignment64 - 1)
    }
    else
    {
        overhead += alignment64 - 1
    }

    if size > Swag.U64.Max - overhead
    {
        return 0
    }

    let total = size + overhead
    if total > Swag.U64.Max - (AllocatorHostCommitGranularity - 1_u64)
    {
        return 0
    }

    return (total + AllocatorHostCommitGranularity - 1_u64) & ~(AllocatorHostCommitGranularity - 1_u64)
}

internal func __bootstrapAllocAligned(size: u64, alignment: u32)->maybe [*] void
{
    if alignment == 0 or (alignment & (alignment - 1)) != 0
    {
        return null
    }

    let effectiveAlignment = Swag.max(alignment, cast(u32, #alignof(BootstrapAllocationHeader)))
    let reservedSize       = __bootstrapRoundedSize(size, effectiveAlignment)
    if not reservedSize
    {
        return null
    }

    let base = __hostPageReserve(reservedSize)
    if not base
    {
        return null
    }

    if not __hostPageCommit(base, reservedSize)
    {
        __hostPageRelease(base, reservedSize)
        return null
    }

    let alignment64 = cast(u64, effectiveAlignment)
    let unalignedUserAddress = cast(u64, base) + cast(u64, BootstrapAllocationHeaderSize)
    let userAddress = (unalignedUserAddress + alignment64 - 1_u64) & ~(alignment64 - 1_u64)
    let header      = cast(*BootstrapAllocationHeader, userAddress - cast(u64, BootstrapAllocationHeaderSize))
    header.base         = base
    header.reservedSize = reservedSize
    return cast([*] void, userAddress)
}

internal func __bootstrapAlloc(size: u64)->maybe [*] void => __bootstrapAllocAligned(size, cast(u32, #alignof(*void)))

internal func __bootstrapFree(ptr: maybe [*] void)
{
    if not ptr
    {
        return
    }

    let header = cast(*BootstrapAllocationHeader, (cast(u64, ptr) - cast(u64, BootstrapAllocationHeaderSize)))
    __hostPageRelease(header.base, header.reservedSize)
}
