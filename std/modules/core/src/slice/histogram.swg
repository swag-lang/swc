#global export
#global namespace Slice
#global #[Swag.StrictSafety]

#[Swag.NoDoc]
alias HistogramProvider = func([..] const u32, [..] u32, maybe *CollectiveTrace) fail
private var g_HistogramLock: Swag.Mutex
#[Swag.GuardedBy("g_HistogramLock")]
private var g_HistogramProvider: maybe HistogramProvider

// Installs the optional synchronous hardware implementation of exact-bin histograms.
#[Swag.NoDoc]
func registerHistogramProvider(provider: maybe HistogramProvider)
{
    Sync.scopedLock(ref g_HistogramLock)
    g_HistogramProvider = provider
}

// Replaces the counts in bins. Each input value is the exact index of its bin.
//
// An invalid index leaves bins untouched. Overlapping slices read the original input.
// Input and bin counts must fit in u32, which guarantees every individual count fits.
// Empty input clears the bins without opening a device. Auto uses the native implementation.
// Gpu requires a compatible hardware provider for nonempty input.
func histogram(source: [..] const u32, bins: [..] u32, placement = Swag.ComputePlacement.Auto,
               trace: maybe *CollectiveTrace = null) fail
    where ends trace
{
    if let report = trace
    {
        deref report = {}
    }

    if source.count > Swag.U32.Max or bins.count > Swag.U32.Max
    {
        fail Swag.ParallelComputeRangeError{"Histogram input and bin counts must fit in u32"}
    }
    if source.count == 0
    {
        fill(bins, 0)
        if let report = trace
        {
            report.placement = .Cpu
        }
        return
    }
    if bins.count == 0
    {
        fail Swag.ParallelComputeRangeError{"A histogram input exceeds the bin range"}
    }

    if placement == .Gpu
    {
        var provider: maybe HistogramProvider
        scope
        {
            Sync.scopedLock(ref g_HistogramLock)
            provider = g_HistogramProvider
        }
        if not provider
        {
            fail Swag.ParallelComputeUnavailable{"The program has no hardware histogram provider"}
        }
        try provider(source, bins, trace)
        return
    }

    var counts: Array!{u32}
    counts.resize(bins.count)
    for index in source
    {
        if index >= bins.count
        {
            fail Swag.ParallelComputeRangeError{"A histogram input exceeds the bin range"}
        }
        counts[index] += 1
    }
    copy(bins, counts.toSlice())
    if let report = trace
    {
        report.placement = .Cpu
    }
}
