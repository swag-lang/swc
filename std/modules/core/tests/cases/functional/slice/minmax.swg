#global private

#test
{
    var report: Slice.CollectiveTrace
    let values = [5_s32, -40, 0, Swag.S32.Max, -40, Swag.S32.Min, 999]
    let result = expect Slice.minMax(values, trace: ref report)
    Swag.require(result.min == Swag.S32.Min and result.max == Swag.S32.Max)
    Swag.require(report.placement == .Cpu and report.uploadBytes == 0 and report.submissions == 0)

    let singleton = expect Slice.minMax(values[1 until 2], .Cpu)
    Swag.require(singleton.min == -40 and singleton.max == -40)

    let initial = Slice.S32Extrema{-70, -5}
    let merged = expect Slice.minMax(values[until 3], initial)
    Swag.require(merged.min == -70 and merged.max == 5)
    let inside = expect Slice.minMax(values, Slice.S32Extrema{0, 0})
    Swag.require(inside.min == Swag.S32.Min and inside.max == Swag.S32.Max)
}

#test
{
    let values = [-10_s32, 4]
    let empty = values[until 0]
    var report = Slice.CollectiveTrace{placement: .Gpu, dispatches: 1}
    let initial = Slice.S32Extrema{Swag.S32.Min, 8}
    let seeded = expect Slice.minMax(empty, initial, .Gpu, ref report)
    Swag.require(seeded.min == initial.min and seeded.max == initial.max and report.dispatches == 0)
    requireError(try Slice.minMax(empty, .Gpu), Errors.BadParameterError, "Cannot get extrema of an empty slice without initial bounds")
    requireError(try Slice.minMax(values, Slice.S32Extrema{8, 2}, .Gpu), Errors.BadParameterError, "Initial extrema must be in ascending order")
    requireError(try Slice.minMax(values, .Gpu), Swag.ParallelComputeUnavailable, "The program has no hardware signed-extrema provider")
}

private var g_ExtremaCalls: u32

private func minMaxProbe(source: [..] const s32, _: maybe *Slice.CollectiveTrace)->Slice.S32Extrema fail
{
    g_ExtremaCalls += 1
    Swag.require(Slice.equals(source, [-10_s32, 4]))
    return {-10, 4}
}

#test
{
    Slice.registerS32ExtremaProvider(ref minMaxProbe)
    defer Slice.registerS32ExtremaProvider(null)
    g_ExtremaCalls = 0
    let values = [-10_s32, 4]
    let seed = Slice.S32Extrema{-20, 2}
    let empty = expect Slice.minMax(values[until 0], seed, .Gpu)
    Swag.require(empty.min == -20 and empty.max == 2 and g_ExtremaCalls == 0)
    let extrema = expect Slice.minMax(values, seed, .Gpu)
    Swag.require(extrema.min == -20 and extrema.max == 4 and g_ExtremaCalls == 1)
    let cpu = expect Slice.minMax(values)
    Swag.require(cpu.min == -10 and cpu.max == 4 and g_ExtremaCalls == 1)
}
