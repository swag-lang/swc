#global export
#global namespace Slice
#global #[Swag.StrictSafety]

#[Swag.NoDoc]
alias CompactProvider = func([..] const u32, [..] const u32, [..] u32, maybe *CollectiveTrace)->u64 fail
private var g_CompactLock: Swag.Mutex
#[Swag.GuardedBy("g_CompactLock")]
private var g_CompactProvider: maybe CompactProvider

// Installs the optional synchronous hardware implementation.
#[Swag.NoDoc]
func registerCompactProvider(provider: maybe CompactProvider)
{
    Sync.scopedLock(ref g_CompactLock)
    g_CompactProvider = provider
}

// Copies the elements with nonzero mask values in their source order. Returns the length written.
//
// The mask and source have equal lengths. The output suffix after that length is preserved.
// The two read views can overlap. Output can start at the same address as either read view;
// other overlaps fail. Insufficient capacity leaves the output untouched.
// Empty input returns zero. Auto uses the native implementation. Gpu requires a hardware provider.
func compact(source, keep: [..] const u32, output: [..] u32, placement = Swag.ComputePlacement.Auto,
             trace: maybe *CollectiveTrace = null)->u64 fail
    where ends trace
{
    if let report = trace
    {
        deref report = {}
    }

    if source.count != keep.count
    {
        fail Errors.BadParameterError{"Compact input and mask lengths differ"}
    }
    if source.count == 0
    {
        return 0
    }
    if partiallyOverlaps(source, output) or partiallyOverlaps(keep, output)
    {
        fail Errors.BadParameterError{"Compact output partially overlaps an input"}
    }

    if placement == .Gpu
    {
        var provider: maybe CompactProvider
        scope
        {
            Sync.scopedLock(ref g_CompactLock)
            provider = g_CompactProvider
        }
        if not provider
        {
            fail Swag.ParallelComputeUnavailable{"The program has no hardware compaction provider"}
        }
        return try provider(source, keep, output, trace)
    }

    var selected: u64
    for value in keep where value != 0
    {
        selected += 1
    }
    if selected > output.count
    {
        fail Swag.ParallelComputeRangeError{"The compact output is too small for the selected elements"}
    }

    var written: u64
    for index in keep.count
    {
        if keep[index] != 0
        {
            output[written] = source[index]
            written += 1
        }
    }
    if let report = trace
    {
        report.placement = .Cpu
    }
    return selected
}
