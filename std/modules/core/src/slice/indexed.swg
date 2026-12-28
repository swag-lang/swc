#global export
#global namespace Slice
#global #[Swag.StrictSafety]

#[Swag.NoDoc]
enum IndexedOperation
{
    Gather
    Scatter
}

#[Swag.NoDoc, Swag.EnumFlags]
enum IndexedFault: u32
{
    None      = 0
    Bounds    = 1
    Duplicate = 2
}

#[Swag.NoDoc]
alias IndexedProvider = func(IndexedOperation, [..] const u32, [..] const u32, [..] u32, maybe *CollectiveTrace) fail
private var g_IndexedLock: Swag.Mutex
#[Swag.GuardedBy("g_IndexedLock")]
private var g_IndexedProvider: maybe IndexedProvider

// Installs the optional synchronous hardware implementation of gather and scatter.
#[Swag.NoDoc]
func registerIndexedProvider(provider: maybe IndexedProvider)
{
    Sync.scopedLock(ref g_IndexedLock)
    g_IndexedProvider = provider
}

// Copies one source element per index to the corresponding output position.
//
// The output and indices have equal lengths. Input, indices and output may overlap;
// every read sees the original input. An out-of-range index leaves the output untouched.
// An empty index list performs no work. Auto uses the native implementation.
func gather(source, indices: [..] const u32, output: [..] u32,
            placement = Swag.ComputePlacement.Auto, trace: maybe *CollectiveTrace = null) fail
    where ends trace
{
    try indexed(.Gather, source, indices, output, placement, trace)
}

// Places one source element at each indexed output position and preserves the other positions.
//
// Source and indices have equal lengths. Input, indices and output may overlap; every read
// sees the original input. Out-of-range and duplicate indices leave the output untouched.
// Bounds errors take precedence over duplicate errors. An empty index list performs no work.
// Auto uses the native implementation.
func scatter(source, indices: [..] const u32, output: [..] u32,
             placement = Swag.ComputePlacement.Auto, trace: maybe *CollectiveTrace = null) fail
    where ends trace
{
    try indexed(.Scatter, source, indices, output, placement, trace)
}

#[Swag.NoDoc]
func checkIndexedFault(operation: IndexedOperation, faults: IndexedFault) fail
{
    if faults & .Bounds
    {
        let detail = operation == .Gather ? "A gather index exceeds the source length" : "A scatter index exceeds the output length"
        fail Swag.ParallelComputeRangeError{detail}
    }
    if faults & .Duplicate
    {
        fail Swag.ParallelComputeRangeError{"Scatter indices must be distinct"}
    }
}

private func indexed(operation: IndexedOperation, source, indices: [..] const u32, output: [..] u32,
                     placement: Swag.ComputePlacement, trace: maybe *CollectiveTrace) fail
    where ends trace
{
    if let report = trace
    {
        deref report = {}
    }

    let gather = operation == .Gather
    let expected = gather ? output.count : source.count
    if indices.count != expected
    {
        let detail = gather ? "Gather output and indices lengths differ" : "Scatter input and indices lengths differ"
        fail Errors.BadParameterError{detail}
    }
    if indices.count == 0
    {
        return
    }

    let bound = gather ? source.count : output.count
    if bound == 0
    {
        try checkIndexedFault(operation, .Bounds)
    }

    if placement == .Gpu
    {
        var provider: maybe IndexedProvider
        scope
        {
            Sync.scopedLock(ref g_IndexedLock)
            provider = g_IndexedProvider
        }
        if not provider
        {
            fail Swag.ParallelComputeUnavailable{"The program has no hardware indexed compute provider"}
        }
        try provider(operation, source, indices, output, trace)
        return
    }

    for index in indices where index >= bound
    {
        try checkIndexedFault(operation, .Bounds)
    }
    if not gather
    {
        var seen: BitArray
        seen.resize(bound)
        for index in indices
        {
            if seen[index]
            {
                try checkIndexedFault(operation, .Duplicate)
            }
            seen.set(index, true)
        }
    }

    if source.buffer == output.buffer or indices.buffer == output.buffer or
       partiallyOverlaps(source, output) or partiallyOverlaps(indices, output)
    {
        var pending: Array!{u32}
        pending.resize(output.count)
        if not gather
        {
            copy(pending.toSlice(), output)
        }
        applyIndices(operation, source, indices, pending.toSlice())
        copy(output, pending.toSlice())
    }
    else
    {
        applyIndices(operation, source, indices, output)
    }
    if let report = trace
    {
        report.placement = .Cpu
    }
}

private func applyIndices(operation: IndexedOperation, source, indices: [..] const u32, output: [..] u32)
{
    if operation == .Gather
    {
        for index, slot in indices
        {
            output[slot] = source[index]
        }
    }
    else
    {
        for index, slot in indices
        {
            output[index] = source[slot]
        }
    }
}
