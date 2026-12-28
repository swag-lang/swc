#global export
#global namespace Slice
#global #[Swag.StrictSafety]

struct S32Extrema
{
    public
    {
        min: s32
        max: s32
    }
}

#[Swag.NoDoc]
alias S32ExtremaProvider = func([..] const s32, maybe *CollectiveTrace)->S32Extrema fail
private var g_S32ExtremaLock: Swag.Mutex
#[Swag.GuardedBy("g_S32ExtremaLock")]
private var g_S32ExtremaProvider: maybe S32ExtremaProvider

// Installs the optional synchronous hardware implementation of signed extrema.
#[Swag.NoDoc]
func registerS32ExtremaProvider(provider: maybe S32ExtremaProvider)
{
    Sync.scopedLock(ref g_S32ExtremaLock)
    g_S32ExtremaProvider = provider
}

// Returns both signed extrema from one nonempty slice. An empty slice fails.
// Cpu and Auto use the native implementation. Gpu requires a hardware provider and a length
// within the 32-bit invocation extent and the selected device's storage and dispatch limits.
func minMax(source: [..] const s32, placement = Swag.ComputePlacement.Auto,
            trace: maybe *CollectiveTrace = null)->S32Extrema fail
    where ends trace
{
    if let report = trace
    {
        deref report = {}
    }
    if source.count == 0
    {
        fail Errors.BadParameterError{"Cannot get extrema of an empty slice without initial bounds"}
    }
    return try reduceS32Extrema(source, placement, trace)
}

// Includes the ordered initial bounds in the result. An empty slice returns them without opening a device.
// A nonempty slice uses the same placement and limits as the unseeded overload.
func minMax(source: [..] const s32, initial: S32Extrema, placement = Swag.ComputePlacement.Auto,
            trace: maybe *CollectiveTrace = null)->S32Extrema fail
    where ends trace
{
    if let report = trace
    {
        deref report = {}
    }
    if initial.min > initial.max
    {
        fail Errors.BadParameterError{"Initial extrema must be in ascending order"}
    }
    if source.count == 0
    {
        return initial
    }
    let extrema = try reduceS32Extrema(source, placement, trace)
    return {Swag.min(initial.min, extrema.min), Swag.max(initial.max, extrema.max)}
}

private func reduceS32Extrema(source: [..] const s32, placement: Swag.ComputePlacement,
                              trace: maybe *CollectiveTrace)->S32Extrema fail
{
    if placement == .Gpu
    {
        var provider: maybe S32ExtremaProvider
        scope
        {
            Sync.scopedLock(ref g_S32ExtremaLock)
            provider = g_S32ExtremaProvider
        }
        if not provider
        {
            fail Swag.ParallelComputeUnavailable{"The program has no hardware signed-extrema provider"}
        }
        return try provider(source, trace)
    }

    let result = fold(source, S32Extrema{Swag.S32.Max, Swag.S32.Min}, func||(current: S32Extrema, value: s32)->S32Extrema
    {
        return {Swag.min(current.min, value), Swag.max(current.max, value)}
    })
    if let report = trace
    {
        report.placement = .Cpu
    }
    return result
}
