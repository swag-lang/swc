#global private

#test
{
    let source: [5] u32 = [8, 3, 5, 2, 4]
    let mask: [5] u32 = [0, 3, 0, Swag.U32.Max, 1]
    var output: [4] u32 = [99, 99, 99, 99]
    var report: Slice.CollectiveTrace
    Swag.require((expect Slice.compact(source, mask, output, trace: ref report)) == 3)
    Swag.require(output[0] == 3 and output[1] == 2 and output[2] == 4 and output[3] == 99)
    Swag.require(report.placement == .Cpu and report.dispatches == 0)

    var inplace = source
    Swag.require((expect Slice.compact(inplace, mask, inplace[until 3], .Cpu)) == 3)
    Swag.require(inplace[0] == 3 and inplace[1] == 2 and inplace[2] == 4 and inplace[3] == 2 and inplace[4] == 4)

    var inplaceMask = mask
    Swag.require((expect Slice.compact(source, inplaceMask, inplaceMask)) == 3)
    Swag.require(inplaceMask[0] == 3 and inplaceMask[1] == 2 and inplaceMask[2] == 4)
    Swag.require(inplaceMask[3] == Swag.U32.Max and inplaceMask[4] == 1)

    var shared: [5] u32 = [0, 6, 0, 11, 12]
    Swag.require((expect Slice.compact(shared, shared, shared)) == 3)
    Swag.require(shared[0] == 6 and shared[1] == 11 and shared[2] == 12 and shared[3] == 11 and shared[4] == 12)
}

#test
{
    let source: [5] u32 = [8, 3, 5, 2, 4]
    let all: [5] u32 = [1, 2, 3, 4, 5]
    var output: [7] u32 = [99, 99, 99, 99, 99, 99, 99]
    Swag.require((expect Slice.compact(source, all, output)) == 5)
    Swag.require(Slice.equals(output[until 5], source) and output[5] == 99 and output[6] == 99)

    var none: [5] u32
    let before = output
    Swag.require((expect Slice.compact(source, none, output)) == 0)
    Swag.require((expect Slice.compact(source, none, output[until 0])) == 0)
    Swag.require((expect Slice.compact(source[until 0], none[until 0], output, .Gpu)) == 0)
    requireError(try Slice.compact(source, all, output[until 3]), Swag.ParallelComputeRangeError,
                 "The compact output is too small for the selected elements")
    requireError(try Slice.compact(source, all[until 4], output), Errors.BadParameterError, "Compact input and mask lengths differ")
    requireError(try Slice.compact(source, all, output, .Gpu), Swag.ParallelComputeUnavailable,
                 "The program has no hardware compaction provider")
    requireError(try Slice.compact(output[until 5], all, output[1 to]), Errors.BadParameterError, "Compact output partially overlaps an input")
    requireError(try Slice.compact(source, output[until 5], output[1 to]), Errors.BadParameterError, "Compact output partially overlaps an input")
    Swag.require(Slice.equals(output, before))
}

#test
{
    var source, mask, output: [133] u32
    for i in source.count
    {
        source[i] = cast(u32, i) * 317 + 11
        mask[i] = i % 3 == 1 ? 0x8000_0000 : 0
    }

    Slice.fill(output, 99)
    let selected = expect Slice.compact(source, mask, output, .Cpu)
    Swag.require(selected == 44)
    for value, i in output[until selected]
    {
        Swag.require(value == source[3 * i + 1])
    }
    for value in output[selected to]
    {
        Swag.require(value == 99)
    }
}
