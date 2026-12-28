#global private

#test
{
    var source: [7] u32 = [5, 0, 5, 2, 0, 5, 3]
    var bins:   [7] u32 = [44, 44, 44, 44, 44, 44, 44]
    var report: Slice.CollectiveTrace
    expect Slice.histogram(source, bins, trace: ref report)
    Swag.require(Slice.equals(bins, [2_u32, 0, 1, 1, 0, 3, 0]))
    Swag.require(report.placement == .Cpu and report.submissions == 0)
    Swag.require(Slice.equals(source, [5_u32, 0, 5, 2, 0, 5, 3]))

    var overlap: [6] u32 = [91, 2, 1, 2, 1, 92]
    expect Slice.histogram(overlap[1 until 5], overlap[2 until 5], .Cpu)
    Swag.require(Slice.equals(overlap, [91_u32, 2, 0, 2, 2, 92]))
    var same: [4] u32 = [3, 0, 0, 1]
    expect Slice.histogram(same, same, .Cpu)
    Swag.require(Slice.equals(same, [2_u32, 1, 0, 1]))
}

#test
{
    var bins: [3] u32 = [100, 200, 300]
    let saved = bins
    let bad: [4] u32 = [0, 2, 1, Swag.U32.Max]
    requireError(try Slice.histogram(bad, bins), Swag.ParallelComputeRangeError, "A histogram input exceeds the bin range")
    requireError(try Slice.histogram(bad, bins[until 0], .Gpu), Swag.ParallelComputeRangeError, "A histogram input exceeds the bin range")
    requireError(try Slice.histogram(bad[until 3], bins, .Gpu), Swag.ParallelComputeUnavailable, "The program has no hardware histogram provider")
    Swag.require(Slice.equals(bins, saved))

    var report: Slice.CollectiveTrace
    expect Slice.histogram(bad[until 0], bins, .Gpu, ref report)
    Swag.require(Slice.equals(bins, [0_u32, 0, 0]))
    Swag.require(report.placement == .Cpu and report.submissions == 0)
    expect Slice.histogram(bad[until 0], bins[until 0], .Gpu)
}
