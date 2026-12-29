#global #[Swag.StrictSafety]
#global public

using Core

// Descriptor counts and Vulkan limits for one [[Gpu.DescriptorKind]].
struct VulkanDescriptorTableStats
{
    public
    {
        maxPerSet:    u32     // Update-after-bind limit for this kind in the set.
        maxPerStage:  u32     // Update-after-bind limit for this kind in one shader stage.
        capacity:     u32     // Number of entries the device assigned to this kind.
        reserved:     u32     // Index zero is reserved when the table is present.
        live:         u32     // Entries that have been allocated and not yet released.
        retiring:     u32     // Released entries still held by queued work.
        free:         u32     // Entries that can be used without waiting for retirement.
        peakOccupied: u32     // Largest simultaneous live and retiring count since opening.
    }
}

// Limits and occupancy of the bindless tables, indexed by [[Gpu.DescriptorKind]].
struct VulkanDescriptorStats
{
    public
    {
        maxAllPools:      u32     // Aggregate update-after-bind limit across descriptor pools.
        maxStageResources: u32    // Aggregate update-after-bind resource limit visible to each stage.
        maxTableEntries:  u32     // Backend cap applied in addition to the hardware limits.
        tables:           [DescriptorTableCount] VulkanDescriptorTableStats
    }
}

impl VulkanDevice
{
    // Reports descriptor headroom on the device owner, without polling or waiting on queues.
    mtd const descriptorStats()->VulkanDescriptorStats
    {
        var result = .descriptorCounts
        for ref table, index in result.tables
        {
            table.capacity = .tableSizes[index]
            table.reserved = table.capacity ? 1 : 0
            let occupied   = .tableNext[index] - 1 - cast(u32, .tableFree[index].count)
            table.retiring = .tableRetiring[index]
            table.live     = occupied - table.retiring
            table.free     = .freeDescriptorCount(cast(u32, index))
        }

        return result
    }
}

internal impl VulkanDevice
{
    mtd const freeDescriptorCount(table: u32)->u32
    {
        let next = .tableNext[table]
        return Math.max(.tableSizes[table], next) - next + cast(u32, .tableFree[table].count)
    }
}

impl IDescriptorAdmission for VulkanDevice
{
    mtd impl requireFreeDescriptors(kind: DescriptorKind, count: u64) fail
    {
        let table = cast(u32, kind)
        var free = .freeDescriptorCount(table)
        if count <= free
        {
            return
        }

        // Only poll when the entries held by this table could let the batch succeed.
        if count - free <= .tableRetiring[table]
        {
            .collect(false)
            free = .freeDescriptorCount(table)
        }

        if count > free
        {
            let message = Errors.mkString(Format.toString("the bindless table % needs % free entries but has %", kind, count, free))
            fail DescriptorCapacityError{message, kind: kind, requested: count, available: free, retiring: .tableRetiring[table]}
        }
    }
}

// Share the aggregate budget evenly among tables that can still use it. A table below
// the shared limit gives up only its unused part. Search up to the backend entry cap.
internal func chooseVulkanDescriptorTableSizes(limits: [DescriptorTableCount] u32, budget: u32)->[DescriptorTableCount] u32
{
    var lower = 0_u32
    var upper = MaxTableEntries + 1
    while lower + 1 < upper
    {
        let share = lower + (upper - lower) / 2
        var used = 0_u32
        for limit in limits
        {
            used += Math.min(limit, share)
        }

        if used <= budget
        {
            lower = share
        }
        else
        {
            upper = share
        }
    }

    var result: #returntype
    var remaining = budget
    for limit, index in limits
    {
        let size = Math.min(limit, lower)
        result[index] = size
        remaining -= size
    }

    // The integer division can leave fewer than one entry per unconstrained table.
    for limit, index in limits where remaining and result[index] < Math.min(limit, MaxTableEntries)
    {
        result[index] += 1
        remaining -= 1
    }

    return result
}
