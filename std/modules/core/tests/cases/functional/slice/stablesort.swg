#global private

#test
{
    var keys:   [8] u32 = [3, 0, 9, 3, Swag.U32.Max, 0, 3, Swag.U32.Max]
    var values: [8] u32 = [41, 31, 90, 19, 51, 11, 77, 12]
    var report: Slice.CollectiveTrace
    expect Slice.stableSortByKey(keys, values, trace: ref report)
    Swag.require(Slice.equals(keys, [0_u32, 0, 3, 3, 3, 9, Swag.U32.Max, Swag.U32.Max]))
    Swag.require(Slice.equals(values, [31_u32, 11, 41, 19, 77, 90, 51, 12]))
    Swag.require(report.placement == .Cpu and report.dispatches == 0)
}

#test
{
    var keys:   [4] u32 = [7, 4, 8, 2]
    var values: [4] u32 = [90, 91, 92, 93]
    let savedKeys = keys
    let savedValues = values
    requireError(try Slice.stableSortByKey(keys, values[until 3]), Errors.BadParameterError, "Stable sort key and value lengths differ")
    requireError(try Slice.stableSortByKey(keys, keys), Errors.BadParameterError, "Stable sort keys and values overlap")
    requireError(try Slice.stableSortByKey(keys[until 3], keys[1 to]), Errors.BadParameterError, "Stable sort keys and values overlap")
    requireError(try Slice.stableSortByKey(keys, values, .Gpu), Swag.ParallelComputeUnavailable, "The program has no hardware stable sort provider")
    expect Slice.stableSortByKey(keys[until 0], values[until 0], .Gpu)
    expect Slice.stableSortByKey(keys[until 1], values[until 1], .Gpu)
    Swag.require(Slice.equals(keys, savedKeys) and Slice.equals(values, savedValues))
}
