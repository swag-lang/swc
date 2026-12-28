#global private

#test
{
    let source: [4] u32 = [11, 21, 31, 41]
    let indices: [4] u32 = [3, 0, 3, 1]
    var output: [4] u32
    var report: Slice.CollectiveTrace
    expect Slice.gather(source, indices, output, trace: ref report)
    Swag.require(Slice.equals(output, [41_u32, 11, 41, 21]))
    Swag.require(report.placement == .Cpu and report.dispatches == 0)

    var shifted: [6] u32 = [11, 21, 31, 41, 95, 96]
    expect Slice.gather(shifted[until 4], indices, shifted[1 until 5])
    Swag.require(Slice.equals(shifted, [11_u32, 41, 11, 41, 21, 96]))

    var inIndices = indices
    expect Slice.gather(source, inIndices, inIndices)
    Swag.require(Slice.equals(inIndices, [41_u32, 11, 41, 21]))

    var shared: [3] u32 = [0, 2, 1]
    expect Slice.gather(shared, shared, shared)
    Swag.require(Slice.equals(shared, [0_u32, 1, 2]))
}

#test
{
    let source: [3] u32 = [11, 21, 31]
    let indices: [3] u32 = [4, 0, 2]
    var output: [6] u32 = [90, 91, 92, 93, 94, 95]
    expect Slice.scatter(source, indices, output, .Cpu)
    Swag.require(Slice.equals(output, [21_u32, 91, 31, 93, 11, 95]))

    let permuted: [3] u32 = [1, 4, 0]
    var inSource: [6] u32 = [10, 20, 30, 40, 50, 60]
    expect Slice.scatter(inSource[until 3], permuted, inSource)
    Swag.require(Slice.equals(inSource, [30_u32, 10, 30, 40, 20, 60]))

    var inIndices: [6] u32 = [1, 4, 0, 40, 50, 60]
    expect Slice.scatter(source, inIndices[until 3], inIndices)
    Swag.require(Slice.equals(inIndices, [31_u32, 11, 0, 40, 21, 60]))

    var shifted: [7] u32 = [10, 20, 30, 40, 50, 60, 70]
    expect Slice.scatter(shifted[until 3], permuted, shifted[1 to])
    Swag.require(Slice.equals(shifted, [10_u32, 30, 10, 40, 50, 20, 70]))
}

#test
{
    let source: [3] u32 = [11, 21, 31]
    let valid: [3] u32 = [1, 0, 2]
    let malformed: [3] u32 = [1, 1, Swag.U32.Max]
    let duplicate: [3] u32 = [1, 1, 2]
    var output: [3] u32 = [90, 91, 92]
    let before = output

    requireError(try Slice.gather(source, malformed, output), Swag.ParallelComputeRangeError, "A gather index exceeds the source length")
    requireError(try Slice.scatter(source, malformed, output), Swag.ParallelComputeRangeError, "A scatter index exceeds the output length")
    requireError(try Slice.scatter(source, duplicate, output), Swag.ParallelComputeRangeError, "Scatter indices must be distinct")
    requireError(try Slice.gather(source, valid, output[until 2]), Errors.BadParameterError, "Gather output and indices lengths differ")
    requireError(try Slice.scatter(source[until 2], valid, output), Errors.BadParameterError, "Scatter input and indices lengths differ")
    requireError(try Slice.gather(source, valid, output, .Gpu), Swag.ParallelComputeUnavailable, "The program has no hardware indexed compute provider")
    requireError(try Slice.scatter(source, valid, output, .Gpu), Swag.ParallelComputeUnavailable, "The program has no hardware indexed compute provider")
    expect Slice.gather(source, valid[until 0], output[until 0], .Gpu)
    expect Slice.scatter(source[until 0], valid[until 0], output, .Gpu)
    Swag.require(Slice.equals(output, before))
}
