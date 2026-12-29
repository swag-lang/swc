#global #[Swag.StrictSafety]
#global internal

using Core, Vulkan

impl IComputeTimestampClock for VulkanDevice
{
    mtd impl supportsGraphicsTimestamps()->bool
    {
        return .queues[.kindQueue[cast(u32, QueueKind.Graphics)]].timestampMask != 0 and .timestampPeriod > 0
    }

    mtd impl readComputeDuration(pool: QueryPoolHandle, hostElapsedNs: u64)->ComputeTimestampDuration fail
    {
        let mask = .queues[.kindQueue[cast(u32, QueueKind.Graphics)]].timestampMask
        let owned = try .queryPool(pool)
        if owned.statistics or owned.count < 2
        {
            fail Errors.BadParameterError{"Compute timing needs two timestamp queries"}
        }

        var stamps: [2] u64
        let flags = VkQueryResultFlagBits.VK_QUERY_RESULT_64_BIT
        let result = .vkd.vkGetQueryPoolResults(.device, owned.pool, 0, 2, #sizeof(stamps), ref stamps[0], #sizeof(u64), flags)
        if result == .VK_NOT_READY
        {
            return {}
        }
        try check(result, "vkGetQueryPoolResults")
        return computeTimestampDuration(stamps[0], stamps[1], mask, .timestampPeriod, hostElapsedNs)
    }
}

// Subtract device ticks before converting to nanoseconds. Absolute timestamps can be too
// large to subtract accurately after conversion. The owning host interval begins before
// submission and ends after the wait. Allow clock-rate differences and query resolution,
// but decline a sample if that enlarged interval could contain a full clock cycle.
func computeTimestampDuration(first, last, mask: u64, period: f64, hostElapsedNs: u64)->ComputeTimestampDuration
{
    if mask == 0 or not (period > 0)
    {
        return {}
    }
    let cycle = (cast(f64, mask) + 1.0) * period
    let upperBound = cast(f64, hostElapsedNs) * 2.0 + period
    if upperBound >= cycle
    {
        return {}
    }

    let ticks = (last - #wrap first) & mask
    let elapsed = cast(f64, ticks) * period
    if elapsed > upperBound or elapsed >= cast(f64, Swag.U64.Max)
    {
        return {}
    }
    return {available: true, elapsedNs: cast(u64, elapsed)}
}
