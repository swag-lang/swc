#global export
#global namespace Slice
#global #[Swag.StrictSafety]

enum PrefixSumMode
{
    Inclusive    // Includes the input element at each output index.
    Exclusive    // Includes only earlier elements and starts with zero.
}

// Observed work for a completed collective.
struct CollectiveTrace
{
    public
    {
        placement:     Swag.ComputePlacement
        deviceName:    String
        uploadBytes:   u64
        readbackBytes: u64
        dispatches:    u64
        barriers:      u64
        copies:        u64
        submissions:   u64
        waits:         u64
    }
}

alias PrefixSumTrace = CollectiveTrace

#[Swag.NoDoc]
alias PrefixSumProvider = func([..] const u32, [..] u32, PrefixSumMode, maybe *PrefixSumTrace)->u32 fail
private var g_PrefixSumLock: Swag.Mutex
#[Swag.GuardedBy("g_PrefixSumLock")]
private var g_PrefixSumProvider: maybe PrefixSumProvider

// Installs the optional synchronous hardware implementation.
#[Swag.NoDoc]
func registerPrefixSumProvider(provider: maybe PrefixSumProvider)
{
    Sync.scopedLock(ref g_PrefixSumLock)
    g_PrefixSumProvider = provider
}

// Writes the ordered unsigned prefix sums and returns the total of all input elements.
//
// Input and output have the same count. Exact in-place scans are supported. Partially
// overlapping slices fail. Empty input returns zero without selecting a device. Both modes
// require the complete total to fit in u32. Failure preserves the output.
// Auto uses the native implementation. Gpu requires a compatible hardware provider.
func prefixSum(source: [..] const u32, output: [..] u32, mode = PrefixSumMode.Inclusive,
               placement = Swag.ComputePlacement.Auto, trace: maybe *PrefixSumTrace = null)->u32 fail
    where ends trace
{
    if let report = trace
    {
        deref report = {}
    }

    if source.count != output.count
    {
        fail Errors.BadParameterError{"Prefix sum input and output lengths differ"}
    }
    if source.count == 0
    {
        return 0
    }

    if partiallyOverlaps(source, output)
    {
        fail Errors.BadParameterError{"Prefix sum input and output partially overlap"}
    }

    if placement == .Gpu
    {
        var provider: maybe PrefixSumProvider
        scope
        {
            Sync.scopedLock(ref g_PrefixSumLock)
            provider = g_PrefixSumProvider
        }
        if not provider
        {
            fail Swag.ParallelComputeUnavailable{"The program has no hardware prefix sum provider"}
        }
        return try provider(source, output, mode, trace)
    }

    var total: u32
    for value in source
    {
        if value > Swag.U32.Max - total
        {
            fail Swag.ParallelComputeRangeError{"The prefix sum exceeds u32"}
        }
        total += value
    }

    var prefix: u32
    for value, index in source
    {
        let next = prefix + value
        output[index] = mode == .Inclusive ? next : prefix
        prefix = next
    }

    if let report = trace
    {
        report.placement = .Cpu
    }
    return total
}


// Checks overlap between two non-identical starts without multiplying their element counts.
internal func partiallyOverlaps(source: [..] const u32, output: [..] u32)->bool
{
    if source.count == 0 or output.count == 0 or source.buffer == output.buffer
    {
        return false
    }

    #[Swag.Trusted("The address difference tests for overlap without accessing the elements")]
    {
        let from = cast(u64, source.buffer)
        let into = cast(u64, output.buffer)
        return from < into ? (into - from) / #sizeof(u32) < source.count :
                             (from - into) / #sizeof(u32) < output.count
    }
}
