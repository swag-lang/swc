#global export
#global namespace Slice
#global #[Swag.StrictSafety]

#[Swag.NoDoc]
alias StableSortProvider = func([..] u32, [..] u32, maybe *CollectiveTrace) fail
private var g_StableSortLock: Swag.Mutex
#[Swag.GuardedBy("g_StableSortLock")]
private var g_StableSortProvider: maybe StableSortProvider

// Installs the optional synchronous hardware implementation of stable key sorting.
#[Swag.NoDoc]
func registerStableSortProvider(provider: maybe StableSortProvider)
{
    Sync.scopedLock(ref g_StableSortLock)
    g_StableSortProvider = provider
}

private struct StableEntry
{
    key:   u32
    value: u32
    order: u64
}

// Sorts unsigned keys in ascending order, carrying the associated values in their original tie order.
//
// The two slices have equal lengths and disjoint storage. Fewer than two pairs requires no device.
// A failure preserves both slices. Auto uses the native implementation. Gpu requires a hardware provider.
func stableSortByKey(keys, values: [..] u32, placement = Swag.ComputePlacement.Auto, trace: maybe *CollectiveTrace = null) fail
    where ends trace
{
    if let report = trace
    {
        deref report = {}
    }

    if keys.count != values.count
    {
        fail Errors.BadParameterError{"Stable sort key and value lengths differ"}
    }
    if keys.count == 0
    {
        return
    }
    if keys.buffer == values.buffer or partiallyOverlaps(keys, values)
    {
        fail Errors.BadParameterError{"Stable sort keys and values overlap"}
    }
    if keys.count == 1
    {
        return
    }

    if placement == .Gpu
    {
        var provider: maybe StableSortProvider
        scope
        {
            Sync.scopedLock(ref g_StableSortLock)
            provider = g_StableSortProvider
        }
        if not provider
        {
            fail Swag.ParallelComputeUnavailable{"The program has no hardware stable sort provider"}
        }
        try provider(keys, values, trace)
        return
    }

    var entries: Array!{StableEntry}
    entries.resize(keys.count)
    for key, index in keys
    {
        entries[index] = {key, values[index], index}
    }

    sort(entries.toSlice(), func||(left, right: StableEntry)->s32
    {
        let keyOrder = left.key <=> right.key
        return keyOrder != 0 ? keyOrder : left.order <=> right.order
    })
    for entry, index in entries
    {
        keys[index]   = entry.key
        values[index] = entry.value
    }
    if let report = trace
    {
        report.placement = .Cpu
    }
}
